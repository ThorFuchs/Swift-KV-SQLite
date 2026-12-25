// SPDX-License-Identifier: Apache-2.0
import JSON
import KV
import SQLiteSwift
import Testing
@testable import KVSQLite

@Suite struct ContractTests {
    @Test func mutationsFollowThePresenceContract() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("settings"))
            let key = try KVKey("a")
            try await database.kvWrite { tx throws in
                #expect(try map.lookup(key, in: tx) == .missing)
                #expect(try !map.contains(key, in: tx))
                #expect(throws: KVSQLiteError.mapping(.missingKey)) { try map.replace(.null, for: key, in: tx) }
                #expect(try map.remove(key, in: tx) == .missing)
                #expect(try map.count(in: tx) == 0)

                try map.insert(.null, for: key, in: tx)
                #expect(throws: KVSQLiteError.mapping(.duplicateKey)) { try map.insert(.string("x"), for: key, in: tx) }
                #expect(try map.lookup(key, in: tx) == .present(.null))
                #expect(try map.replace(.string("b"), for: key, in: tx) == .null)
                #expect(try map.put(.boolean(true), for: key, in: tx) == .present(.string("b")))
                #expect(try map.count(in: tx) == 1)
                #expect(try map.remove(key, in: tx) == .present(.boolean(true)))
                #expect(try map.put(.null, for: key, in: tx) == .missing)
                #expect(try map.discard(key, in: tx))
                #expect(try !map.discard(key, in: tx))
                #expect(try map.count(in: tx) == 0)
            }
            #expect(try await database.rows("SELECT * FROM swift_kv_maps").isEmpty)
        }
    }

    @Test func nullEmptyStringAndAbsenceAreDistinctAfterReopen() async throws {
        try await Fixture.run { fixture, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            try await database.kvWrite { tx throws in
                try map.insert(.null, for: KVKey("null"), in: tx)
                try map.insert(.string(""), for: KVKey("empty"), in: tx)
            }
            await database.close()
            let reopened = try await fixture.open()
            try await reopened.kvRead { tx throws in
                try KVSQLiteSchema.verify(in: tx)
                #expect(try map.lookup(KVKey("null"), in: tx) == .present(.null))
                #expect(try map.lookup(KVKey("empty"), in: tx) == .present(.string("")))
                #expect(try map.lookup(KVKey("absent"), in: tx) == .missing)
            }
            #expect(try await reopened.rows("SELECT payload FROM swift_kv_entries ORDER BY key")
                == [[.text(Array("\"\"".utf8))], [.text(Array("null".utf8))]])
            await reopened.close()
        }
    }

    @Test func keysAreExactBytesInByteOrder() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            let names = ["\u{e9}", "e\u{301}", "E", "e", "01", "1", " e", "/a", "\u{1F98A}", "\u{FFFF}", "ea"]
            try await database.kvWrite { tx throws in
                for (index, name) in names.enumerated() {
                    try map.insert(parse("\(index)"), for: KVKey(name), in: tx)
                }
            }
            let stored = try await database.rows("SELECT key FROM swift_kv_entries ORDER BY key")
            #expect(stored == (try names.map { try KVKey($0) }.sorted().map { [.blob($0.utf8)] }))
            let loaded = try await database.kvRead { tx throws in try map.load(in: tx) }
            #expect(loaded.count == names.count)
            for (index, name) in names.enumerated() {
                #expect(try loaded.lookup(KVKey(name)) == .present(try parse("\(index)")))
            }
        }
    }

    @Test func mapsAreIsolatedByExactIdentity() async throws {
        try await Fixture.run { _, database in
            let first = try KVSQLiteMap(identity: KVKey("\u{e9}"))
            let second = try KVSQLiteMap(identity: KVKey("e\u{301}"))
            let key = try KVKey("k")
            try await database.kvWrite { tx throws in
                try first.insert(.boolean(true), for: key, in: tx)
                try second.insert(.boolean(false), for: key, in: tx)
                try first.remove(key, in: tx)
                #expect(try second.lookup(key, in: tx) == .present(.boolean(false)))
                #expect(try first.count(in: tx) == 0)
                #expect(try second.count(in: tx) == 1)
            }
        }
    }

    @Test func payloadsKeepExactNumbersAndTheirSpelling() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            let key = try KVKey("k")
            let value = try parse(#"{ "b": 9007199254740993123456789, "a": [1.00, 0.1, "\u00e9", "e\u0301"] }"#)
            try await database.kvWrite { tx throws in try map.insert(value, for: key, in: tx) }
            let rows = try await database.rows("SELECT codec, payload FROM swift_kv_entries")
            guard rows.count == 1, rows[0][0] == .integer(1), case .text(let payload) = rows[0][1] else {
                Issue.record("unexpected row \(rows)"); return
            }
            #expect(String(decoding: payload, as: UTF8.self).utf8.elementsEqual(
                "{\"a\":[1.00,0.1,\"\u{e9}\",\"e\u{301}\"],\"b\":9007199254740993123456789}".utf8), "\(String(decoding: payload, as: UTF8.self))")
            let read = try await database.kvRead { tx throws in try map.lookup(key, in: tx) }
            #expect(read == .present(value))
        }
    }

    /// SQLite's JSON functions read `1000` as INTEGER and `1e3` as REAL. A number built in
    /// code is stored as `1000`. A parsed number keeps its spelling, also `1e3`, which is how
    /// Swift-JSON 1 wrote it. The values are equal.
    @Test func numberSpellingDecidesTheSQLiteType() async throws {
        try await Fixture.run { _, database in
            let map = try KVSQLiteMap(identity: KVKey("m"))
            let parsed = try parse("[1e3, 9007199254740993]")
            let built = JSON.array([.number(1000), .number(9_007_199_254_740_993)])
            #expect(parsed == built)
            try await database.kvWrite { tx throws in
                try map.insert(built, for: KVKey("built"), in: tx)
                try map.insert(parsed, for: KVKey("parsed"), in: tx)
                #expect(try map.lookup(KVKey("built"), in: tx) == map.lookup(KVKey("parsed"), in: tx))
            }
            let rows = try await database.rows("SELECT payload ->> 0, payload ->> 1 FROM swift_kv_entries ORDER BY key")
            #expect(rows == [[.integer(1000), .integer(9_007_199_254_740_993)],
                             [.real(1000), .integer(9_007_199_254_740_993)]])
        }
    }

    /// The same random operations against `KVMap` and the store must give the same
    /// results, errors and contents.
    @Test(arguments: [UInt64(1), 2, 3, 4]) func behavesLikeKVMap(seed: UInt64) async throws {
        try await Fixture.run { _, database in
            let limits = try KVLimits(maximumEntries: 5, maximumKeyBytes: 3)
            let store = try KVSQLiteMap(identity: KVKey("m"), limits: limits)
            try await database.kvWrite { tx throws in
                var random = SplitMix(state: seed)
                var model = KVMap<JSON>(limits: limits)
                let keys = try ["a", "b", "\u{e9}", "e\u{301}", "ab", "abc", "c", "abcd"].map { try KVKey($0) }
                let values: [JSON] = [.null, .boolean(true), .string(""), .array([.null])]
                for step in 0..<400 {
                    let key = keys[Int(random.next() % 8)], value = values[Int(random.next() % 4)]
                    let expected: Outcome, actual: Outcome
                    switch random.next() % 5 {
                    case 0:
                        expected = outcome { try model.insert(value, for: key); return .missing }
                        actual = outcome { try store.insert(value, for: key, in: tx); return .missing }
                    case 1:
                        expected = outcome { .present(try model.replace(value, for: key)) }
                        actual = outcome { .present(try store.replace(value, for: key, in: tx)) }
                    case 2:
                        expected = outcome { try model.put(value, for: key) }
                        actual = outcome { try store.put(value, for: key, in: tx) }
                    case 3:
                        expected = outcome { model.remove(key) }
                        actual = outcome { try store.remove(key, in: tx) }
                    default:
                        expected = outcome { model.lookup(key) }
                        actual = outcome { try store.lookup(key, in: tx) }
                    }
                    #expect(actual == expected, "step \(step)")
                    #expect(try store.contains(key, in: tx) == model.contains(key))
                    #expect(try store.count(in: tx) == model.count)
                }
                #expect(try store.load(in: tx).entriesInUTF8Order() == model.entriesInUTF8Order())
            }
        }
    }
}

enum Outcome: Equatable {
    case value(KVLookup<JSON>)
    case failure(KVError)
    case other
}

func outcome(_ body: () throws -> KVLookup<JSON>) -> Outcome {
    do { return .value(try body()) }
    catch let error as KVError { return .failure(error) }
    catch KVSQLiteError.mapping(let error) { return .failure(error) }
    catch { return .other }
}

struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
