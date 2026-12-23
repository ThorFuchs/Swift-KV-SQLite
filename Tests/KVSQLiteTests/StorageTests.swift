// SPDX-License-Identifier: Apache-2.0
import JSON
import KV
import SQLiteSwift
import Testing
@testable import KVSQLite

struct Refused: Error, Equatable {}

@Suite struct StorageTests {
    static let insertRow = "INSERT INTO swift_kv_entries (map, key, codec, payload) VALUES (?, ?, ?, ?)"

    @Test func aFailedTransactionRollsBackMapsAndApplicationRows() async throws {
        try await Fixture.run { fixture, database in
            let map = try KVSQLiteMap(identity: KVKey("m")), other = try KVSQLiteMap(identity: KVKey("o"))
            let key = try KVKey("k")
            try await database.kvWrite { tx throws in try map.insert(.string("old"), for: key, in: tx) }

            await #expect(throws: Refused.self) {
                try await database.kvWrite { tx throws in
                    try tx.execute("INSERT INTO app VALUES (1, 'x')")
                    try map.replace(.string("new"), for: key, in: tx)
                    try other.insert(.null, for: key, in: tx)
                    throw Refused()
                }
            }
            await #expect(throws: KVSQLiteError.mapping(.duplicateKey)) {
                try await database.kvWrite { tx throws in
                    try map.insert(.null, for: KVKey("second"), in: tx)
                    try map.insert(.null, for: key, in: tx)
                }
            }
            await #expect(throws: SQLiteError.self) {
                try await database.kvWrite { tx throws in
                    try map.discard(key, in: tx)
                    try tx.execute("INSERT INTO nowhere VALUES (1)")
                }
            }
            await database.close()
            let reopened = try await fixture.open()
            try await reopened.kvRead { tx throws in
                #expect(try map.load(in: tx).entriesInUTF8Order() == [KVEntry(key: key, value: .string("old"))])
                #expect(try other.count(in: tx) == 0)
                #expect(try tx.query("SELECT * FROM app").isEmpty)
            }
            await reopened.close()
        }
    }

    @Test func aFailedOperationThatTheCallerCatchesChangesNothing() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"), limits: KVLimits(maximumEntries: 1), maximumPayloadBytes: 6)
            let key = try KVKey("k")
            try await database.kvWrite { tx throws in
                try map.insert(.string("old"), for: key, in: tx)
                #expect(throws: KVSQLiteError.mapping(.duplicateKey)) { try map.insert(.null, for: key, in: tx) }
                #expect(throws: KVSQLiteError.mapping(.entryLimitExceeded(maximum: 1))) {
                    try map.put(.null, for: KVKey("l"), in: tx)
                }
                #expect(throws: KVSQLiteError.payloadTooLarge(maximum: 6)) {
                    try map.put(.string("12345"), for: key, in: tx)
                }
            }
            #expect(try await database.rows("SELECT key, payload FROM swift_kv_entries")
                == [[.blob([107]), .text(Array("\"old\"".utf8))]])
            #expect(try await database.rows("SELECT entries FROM swift_kv_maps") == [[.integer(1)]])
        }
    }

    @Test func readTransactionsRefuseWrites() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            try await database.kvRead { tx throws in
                do {
                    try map.insert(.null, for: KVKey("k"), in: tx)
                    Issue.record("a read transaction accepted a write")
                } catch KVSQLiteError.sqlite(let error) { #expect(error.code == .readOnly) }
            }
        }
    }

    @Test func damagedPayloadsFailWithTypedErrorsAndCanBeDiscarded() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"), maximumPayloadBytes: 32)
            let bad: [(name: String, codec: Int64, payload: [UInt8])] = [
                ("empty", 1, []), ("syntax", 1, Array("{".utf8)), ("trailing", 1, Array("1 2".utf8)),
                ("duplicate", 1, Array(#"{"a":1,"a":2}"#.utf8)), ("utf8", 1, [34, 0xFF, 34]), ("nul", 1, [49, 0]),
                ("large", 1, Array(repeating: 49, count: 33)), ("future", 2, Array("1".utf8))
            ]
            for row in bad {
                try await database.raw(Self.insertRow, [
                    .blob([109]), .blob(Array(row.name.utf8)), .integer(row.codec), .text(row.payload)])
            }
            await #expect(throws: KVSQLiteError.self) {
                try await database.kvRead { tx throws in _ = try map.load(in: tx) }
            }
            try await database.kvWrite { tx throws in
                for row in bad {
                    let key = try KVKey(row.name)
                    func check(_ body: () throws -> Void) {
                        do { try body(); Issue.record("\(row.name) was accepted") }
                        catch KVSQLiteError.json(stage: .reading, _) { #expect(!["large", "future"].contains(row.name)) }
                        catch KVSQLiteError.payloadTooLarge(maximum: 32) { #expect(row.name == "large") }
                        catch KVSQLiteError.unsupportedCodec(2) { #expect(row.name == "future") }
                        catch { Issue.record("\(row.name): \(error)") }
                    }
                    check { _ = try map.lookup(key, in: tx) }
                    check { _ = try map.put(.null, for: key, in: tx) }
                    check { _ = try map.replace(.null, for: key, in: tx) }
                    check { _ = try map.remove(key, in: tx) }
                    #expect(try map.contains(key, in: tx))
                    #expect(throws: KVSQLiteError.mapping(.duplicateKey)) { try map.insert(.null, for: key, in: tx) }
                }
                #expect(try tx.queryRaw("SELECT key, codec, payload FROM swift_kv_entries ORDER BY key").map(\.values)
                    == bad.sorted { $0.name < $1.name }.map {
                        [.blob(Array($0.name.utf8)), .integer($0.codec), .text($0.payload)] })
                for row in bad { #expect(try map.discard(KVKey(row.name), in: tx)) }
                #expect(try map.count(in: tx) == 0)
            }
        }
    }

    @Test func foreignKeyBytesAndCountsAreRefused() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            let one: SQLiteRawValue = .text([49])
            try await database.raw(Self.insertRow, [.blob([109]), .blob([0xFF]), .integer(1), one])
            await #expect(throws: KVSQLiteError.invalidStoredKey(.invalidUTF8)) {
                try await database.kvRead { tx throws in _ = try map.load(in: tx) }
            }
            try await database.raw("UPDATE swift_kv_entries SET key = x'61'")
            try await database.raw("UPDATE swift_kv_maps SET entries = 7")
            await #expect(throws: KVSQLiteError.malformedStorage) {
                try await database.kvRead { tx throws in _ = try map.load(in: tx) }
            }
            for values: [SQLiteRawValue] in [
                [.blob([109]), .blob([]), .integer(1), one],
                [.blob([109]), .text([98]), .integer(1), one],
                [.blob([109]), .blob([98]), .integer(1), .null],
                [.blob([109]), .blob([98]), .integer(1), .blob([49])]
            ] {
                await #expect(throws: SQLiteError.self) { try await database.raw(Self.insertRow, values) }
            }
        }
    }

    @Test func limitsAreInclusiveAndNarrowKeyLimitsReadAsMissing() async throws {
        try await Fixture.run { _, database in
            let wide = try KVSQLiteMap(identity: KVKey("m"))
            let narrow = try KVSQLiteMap(identity: KVKey("m"), limits: KVLimits(maximumEntries: 2, maximumKeyBytes: 2),
                                         maximumPayloadBytes: 5)
            let long = try KVKey("abc"), largest = try KVKey(String(repeating: "k", count: KVKey.maximumUTF8Bytes))
            try await database.kvWrite { tx throws in
                try wide.insert(.null, for: long, in: tx)
                #expect(try narrow.lookup(long, in: tx) == .missing)
                #expect(try !narrow.contains(long, in: tx))
                #expect(try !narrow.discard(long, in: tx))
                #expect(throws: KVSQLiteError.mapping(.keyTooLong(maximum: 2))) { try narrow.put(.null, for: long, in: tx) }
                #expect(throws: KVSQLiteError.mapping(.keyTooLong(maximum: 2))) { _ = try narrow.load(in: tx) }
                try narrow.insert(.string("123"), for: KVKey("ab"), in: tx)
                #expect(throws: KVSQLiteError.payloadTooLarge(maximum: 5)) {
                    try narrow.put(.string("1234"), for: KVKey("ab"), in: tx)
                }
                try wide.insert(.null, for: largest, in: tx)
                #expect(throws: KVSQLiteError.mapping(.entryLimitExceeded(maximum: 2))) { _ = try narrow.load(in: tx) }
                // Payloads: 4 + 4 + 5 bytes.
                #expect(try wide.load(in: tx, maximumTotalPayloadBytes: 13).count == 3)
                #expect(throws: KVSQLiteError.loadTooLarge(maximum: 12)) {
                    _ = try wide.load(in: tx, maximumTotalPayloadBytes: 12)
                }
                #expect(throws: KVSQLiteError.invalidPayloadLimit) {
                    _ = try wide.load(in: tx, maximumTotalPayloadBytes: 0)
                }
            }
            #expect(throws: KVSQLiteError.invalidPayloadLimit) {
                _ = try KVSQLiteMap(identity: KVKey("m"), maximumPayloadBytes: 0)
            }
        }
    }

    @Test func loadCrossesPageBoundariesAndIgnoresNeighbours() async throws {
        try await Fixture.run { _, database in
            // 512-byte payload limit gives pages of 256 rows; .max gives single rows.
            let maps = try ["a", "b", "c"].map { try KVSQLiteMap(identity: KVKey($0), maximumPayloadBytes: 512) }
            for count in [255, 256, 257, 600] {
                try await database.kvWrite { tx throws in
                    for map in maps {
                        for index in try map.count(in: tx)..<count {
                            try map.insert(parse("\(index)"), for: KVKey("\(index)"), in: tx)
                        }
                    }
                    let entries = try maps[1].load(in: tx).entriesInUTF8Order()
                    #expect(entries.count == count)
                    #expect(try entries.allSatisfy { $0.value == (try parse($0.key.string)) })
                }
            }
            let unlimited = try KVSQLiteMap(identity: KVKey("b"), maximumPayloadBytes: .max)
            #expect(try await database.kvRead { tx throws in try unlimited.load(in: tx).count } == 600)
        }
    }

    @Test func rowsOverTheDatabaseLimitAreRefusedBySQLite() async throws {
        try await Fixture.run { fixture, database in
            await database.close()
            let small = try await fixture.open(limits: .init(defaultMaxResultBytes: 2048, hardMaxResultBytes: 4096))
            let map = try KVSQLiteMap(identity: KVKey("m"))
            try await small.kvWrite { tx throws in
                try map.insert(.string(String(repeating: "x", count: 3000)), for: KVKey("fits"), in: tx)
                do {
                    try map.insert(.string(String(repeating: "x", count: 5000)), for: KVKey("k"), in: tx)
                    Issue.record("a row over hardMaxResultBytes was stored")
                } catch KVSQLiteError.sqlite(let error) { #expect(error.code == .resultTooLarge) }
                #expect(try map.load(in: tx).count == 1)
            }
            await small.close()
        }
    }

    @Test func schemaVerificationFindsMissingAndChangedObjects() async throws {
        try await Fixture.run { _, database in
            try await database.kvRead { tx throws in try KVSQLiteSchema.verify(in: tx) }
            await #expect(throws: SQLiteError.self) {
                try await database.kvWrite { tx throws in try KVSQLiteSchema.install(in: tx) }
            }
            try await database.raw("DROP TRIGGER swift_kv_entries_deleted")
            await #expect(throws: KVSQLiteError.schemaMissing(object: "swift_kv_entries_deleted")) {
                try await database.kvRead { tx throws in try KVSQLiteSchema.verify(in: tx) }
            }
            try await database.raw("ALTER TABLE swift_kv_entries ADD COLUMN extra TEXT")
            await #expect(throws: KVSQLiteError.schemaMismatch(object: "swift_kv_entries")) {
                try await database.kvRead { tx throws in try KVSQLiteSchema.verify(in: tx) }
            }
            try await database.kvWrite { tx throws in
                try tx.execute("DROP TABLE swift_kv_entries")
                try tx.execute("DROP TABLE swift_kv_maps")
                try KVSQLiteSchema.install(in: tx)
                try KVSQLiteSchema.verify(in: tx)
            }
        }
    }

    @Test func aFailedCommitKeepsItsSQLiteError() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            try await database.raw("""
                CREATE TABLE child (id INTEGER PRIMARY KEY, app REFERENCES app (id) DEFERRABLE INITIALLY DEFERRED)
                """)
            do {
                try await database.kvWrite { tx throws in
                    try map.insert(.null, for: KVKey("k"), in: tx)
                    try tx.execute("INSERT INTO child VALUES (1, 99)")
                }
                Issue.record("the commit succeeded")
            } catch let error as SQLiteError { #expect(error.code == .constraint) }
            #expect(try await database.kvRead { tx throws in try map.count(in: tx) } == 0)
        }
    }

    @Test func aReaderKeepsItsSnapshot() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            try await database.kvWrite { tx throws in try map.insert(.boolean(false), for: KVKey("k"), in: tx) }
            let (started, startedSignal) = AsyncStream<Void>.makeStream()
            let gate = Gate()
            async let read = database.kvRead { tx throws in
                let before = try map.lookup(KVKey("k"), in: tx)
                startedSignal.finish()
                gate.wait()
                return (before, try map.lookup(KVKey("k"), in: tx), try map.count(in: tx))
            }
            for await _ in started {}
            try await database.kvWrite { tx throws in
                try map.put(.boolean(true), for: KVKey("k"), in: tx)
                try map.insert(.null, for: KVKey("l"), in: tx)
            }
            gate.open()
            let (before, after, count) = try await read
            #expect(before == .present(.boolean(false)) && after == before && count == 1)
        }
    }
}
