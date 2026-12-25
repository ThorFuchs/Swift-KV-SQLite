// SPDX-License-Identifier: Apache-2.0
public import JSON
public import KV
public import SQLiteSwift

/// One persistent mapping from exact keys to Swift-JSON values.
///
/// The value describes a map; it holds no connection. Every operation runs in a
/// transaction the caller owns, so several operations, several maps and the
/// application's own tables commit or roll back together. Operations follow the same
/// presence and mutation contract as `KVMap`.
///
/// Mutations need a write transaction. A failed operation leaves the map unchanged.
/// An earlier successful operation in the same transaction is only undone if the
/// transaction rolls back, which ``SQLiteSwift/SQLiteDatabase/kvWrite(limits:_:)``
/// does for every thrown error.
public struct KVSQLiteMap: Sendable {
    /// The number stored with each row for the payload profile this version writes.
    public static let codec: Int64 = 1

    /// The exact identity of this map within the database.
    public let identity: KVKey
    /// The entry and key limits. The entry limit counts this map only.
    public let limits: KVLimits
    /// The largest payload, in UTF-8 bytes, that is written or read.
    public let maximumPayloadBytes: Int
    /// The limits of each Swift-JSON operation.
    public let jsonLimits: JSONLimits

    private let scope: SQLiteRawValue

    /// Describes a map. This neither reads nor creates anything.
    ///
    /// - Parameters:
    ///   - identity: Names the map. Two identities are equal only if their bytes are.
    ///   - limits: The entry and key limits of this map.
    ///   - maximumPayloadBytes: The payload limit, 1 MiB by default. A row must also
    ///     fit into the database's `hardMaxResultBytes`.
    ///   - jsonLimits: The limits of each Swift-JSON operation.
    public init(identity: KVKey, limits: KVLimits = .default, maximumPayloadBytes: Int = 1 << 20,
                jsonLimits: JSONLimits = .balanced) throws(KVSQLiteError) {
        guard maximumPayloadBytes > 0 else { throw .invalidPayloadLimit }
        try Self.json(.configuration) { try jsonLimits.validate() }
        self.identity = identity
        self.limits = limits
        self.maximumPayloadBytes = maximumPayloadBytes
        self.jsonLimits = jsonLimits
        scope = .blob(identity.utf8)
    }

    // MARK: Reading

    /// The number of associations, including those whose value is JSON null.
    public func count(in transaction: SQLiteTransaction) throws(KVSQLiteError) -> Int {
        let rows = try query("SELECT entries FROM main.swift_kv_maps WHERE map = ?", [scope], transaction)
        guard let row = rows.first else { return 0 }
        guard case .integer(let entries) = row.values[0], let count = Int(exactly: entries), count > 0
        else { throw .malformedStorage }
        return count
    }

    /// Tests presence without reading the payload.
    public func contains(_ key: KVKey, in transaction: SQLiteTransaction) throws(KVSQLiteError) -> Bool {
        guard admits(key) else { return false }
        return try !query("SELECT 1 FROM main.swift_kv_entries WHERE map = ? AND key = ?",
                          [scope, .blob(key.utf8)], transaction).isEmpty
    }

    /// Reads one value. A present JSON null is `.present(.null)`, never `.missing`.
    public func lookup(_ key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) -> KVLookup<JSON> {
        guard admits(key) else { return .missing }
        let rows = try query("""
            SELECT codec, octet_length(payload), CASE WHEN octet_length(payload) <= ?3 THEN payload END
            FROM main.swift_kv_entries WHERE map = ?1 AND key = ?2
            """, [scope, .blob(key.utf8), .integer(Int64(maximumPayloadBytes))], transaction)
        guard let row = rows.first else { return .missing }
        return .present(try decode(row.values[...]))
    }

    /// Reads the whole map from the transaction's snapshot.
    ///
    /// - Parameters:
    ///   - transaction: The transaction to read in.
    ///   - maximumTotalPayloadBytes: The payload bytes this call may read, 64 MiB
    ///     by default.
    /// - Throws: ``KVSQLiteError/mapping(_:)`` with the entry limit if the stored map
    ///   has more entries than ``limits`` allows,
    ///   ``KVSQLiteError/loadTooLarge(maximum:)`` above the byte limit, and the
    ///   errors of ``lookup(_:in:)``. A partial map is never returned.
    public func load(in transaction: SQLiteTransaction, maximumTotalPayloadBytes: Int = 64 << 20)
        throws(KVSQLiteError) -> KVMap<JSON> {
        guard maximumTotalPayloadBytes > 0 else { throw .invalidPayloadLimit }
        let expected = try count(in: transaction)
        guard expected <= limits.maximumEntries else {
            throw .mapping(.entryLimitExceeded(maximum: limits.maximumEntries))
        }
        // A page of the largest admitted rows still fits into one query's byte cap.
        let (rowBytes, overflow) = maximumPayloadBytes.addingReportingOverflow(KVKey.maximumUTF8Bytes + 16)
        let page = overflow ? 1 : max(1, min(256, transaction.limits.hardMaxResultBytes / rowBytes))
        var map = KVMap<JSON>(limits: limits)
        var last: [UInt8] = []
        var total = 0
        while true {
            let rows = try query("""
                SELECT codec, octet_length(payload), CASE WHEN octet_length(payload) <= ?3 THEN payload END, key
                FROM main.swift_kv_entries WHERE map = ?1 AND key > ?2 ORDER BY key LIMIT ?4
                """, [scope, .blob(last), .integer(Int64(maximumPayloadBytes)), .integer(Int64(page))],
                transaction)
            for row in rows {
                guard !Task.isCancelled else { throw .cancelled }
                guard case .blob(let bytes) = row.values[3] else { throw .malformedStorage }
                let value = try decode(row.values[..<3])
                if case .text(let payload) = row.values[2] { total += payload.count }
                guard total <= maximumTotalPayloadBytes else {
                    throw .loadTooLarge(maximum: maximumTotalPayloadBytes)
                }
                let key: KVKey
                do throws(KVError) { key = try KVKey(utf8: bytes) } catch { throw .invalidStoredKey(error) }
                do throws(KVError) { try map.insert(value, for: key) } catch { throw .mapping(error) }
                last = bytes
            }
            if rows.count < page { break }
        }
        guard map.count == expected else { throw .malformedStorage }
        return map
    }

    // MARK: Mutations

    /// Adds an association. A present key throws `duplicateKey`, even in a full map.
    public func insert(_ value: JSON, for key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) {
        try checkKey(key)
        let payload = try encode(value)
        guard try !contains(key, in: transaction) else { throw .mapping(.duplicateKey) }
        try insertAbsent(payload, for: key, in: transaction)
    }

    /// Replaces a present value and returns the previous one. A missing key throws
    /// `missingKey`.
    ///
    /// The previous value must be readable. Use ``discard(_:in:)`` to drop one that isn't.
    @discardableResult
    public func replace(_ value: JSON, for key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) -> JSON {
        try checkKey(key)
        let payload = try encode(value)
        guard case .present(let previous) = try lookup(key, in: transaction) else {
            throw .mapping(.missingKey)
        }
        try update(payload, for: key, in: transaction)
        return previous
    }

    /// Inserts or replaces a value and returns the previous presence and value.
    ///
    /// A present row is updated in place, not deleted and inserted again. The previous
    /// value must be readable, as for ``replace(_:for:in:)``.
    @discardableResult
    public func put(_ value: JSON, for key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) -> KVLookup<JSON> {
        try checkKey(key)
        let payload = try encode(value)
        let previous = try lookup(key, in: transaction)
        switch previous {
        case .missing: try insertAbsent(payload, for: key, in: transaction)
        case .present: try update(payload, for: key, in: transaction)
        }
        return previous
    }

    /// Removes an association and returns what it held. A missing key is a no-op.
    ///
    /// The previous value must be readable, as for ``replace(_:for:in:)``.
    @discardableResult
    public func remove(_ key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) -> KVLookup<JSON> {
        let previous = try lookup(key, in: transaction)
        if case .present = previous { try discard(key, in: transaction) }
        return previous
    }

    /// Removes an association without reading its value, and returns whether it was
    /// present.
    ///
    /// Use it for a row whose payload is damaged, too large or from a newer version.
    /// The value is lost.
    @discardableResult
    public func discard(_ key: KVKey, in transaction: SQLiteTransaction) throws(KVSQLiteError) -> Bool {
        guard admits(key) else { return false }
        return try execute("DELETE FROM main.swift_kv_entries WHERE map = ? AND key = ?",
                           [scope, .blob(key.utf8)], transaction) > 0
    }

    // MARK: Implementation

    private func admits(_ key: KVKey) -> Bool { key.utf8.count <= limits.maximumKeyBytes }

    private func checkKey(_ key: KVKey) throws(KVSQLiteError) {
        guard admits(key) else { throw .mapping(.keyTooLong(maximum: limits.maximumKeyBytes)) }
    }

    private func insertAbsent(_ payload: [UInt8], for key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) {
        guard try count(in: transaction) < limits.maximumEntries else {
            throw .mapping(.entryLimitExceeded(maximum: limits.maximumEntries))
        }
        try execute("INSERT INTO main.swift_kv_entries (map, key, codec, payload) VALUES (?, ?, ?, ?)",
                    [scope, .blob(key.utf8), .integer(Self.codec), .text(payload)], transaction)
    }

    private func update(_ payload: [UInt8], for key: KVKey, in transaction: SQLiteTransaction)
        throws(KVSQLiteError) {
        try execute("UPDATE main.swift_kv_entries SET codec = ?3, payload = ?4 WHERE map = ?1 AND key = ?2",
                    [scope, .blob(key.utf8), .integer(Self.codec), .text(payload)], transaction)
    }

    private func query(_ sql: String, _ bindings: [SQLiteRawValue], _ transaction: SQLiteTransaction)
        throws(KVSQLiteError) -> [SQLiteRawRow] {
        try sqlite { () throws(SQLiteError) in
            try transaction.queryRaw(sql, bindings, limits: SQLiteQueryLimits(
                maxRows: 256, maxBytes: transaction.limits.hardMaxResultBytes))
        }
    }

    @discardableResult
    private func execute(_ sql: String, _ bindings: [SQLiteRawValue], _ transaction: SQLiteTransaction)
        throws(KVSQLiteError) -> Int {
        try sqlite { () throws(SQLiteError) in try transaction.executeRaw(sql, bindings).changedRows }
    }

    /// Decodes the columns codec, payload size, and payload if it is within the limit.
    private func decode(_ columns: ArraySlice<SQLiteRawValue>) throws(KVSQLiteError) -> JSON {
        guard columns.count == 3, case .integer(let codec) = columns[0], case .integer(let size) = columns[1]
        else { throw .malformedStorage }
        guard codec == Self.codec else { throw .unsupportedCodec(codec) }
        guard size <= Int64(maximumPayloadBytes) else { throw .payloadTooLarge(maximum: maximumPayloadBytes) }
        guard case .text(let payload) = columns[2] else { throw .malformedStorage }
        return try Self.json(.reading) { try JSONParser(options: .init(limits: jsonLimits)).parse(payload) }
    }

    /// Keeps the spelling of parsed numbers. SQLite's JSON functions read `1e3` as REAL and
    /// `1000` as INTEGER, so another spelling could change the type.
    private func encode(_ value: JSON) throws(KVSQLiteError) -> [UInt8] {
        let payload = try Self.json(.writing) {
            Array(try JSONWriter(options: .init(limits: jsonLimits, indentation: nil, keyOrder: .scalar,
                                                numberStyle: .preserved)).write(value))
        }
        guard payload.count <= maximumPayloadBytes else {
            throw .payloadTooLarge(maximum: maximumPayloadBytes)
        }
        return payload
    }

    private static func json<T>(_ stage: KVSQLitePayloadStage, _ operation: () throws -> T)
        throws(KVSQLiteError) -> T {
        do { return try operation() }
        catch let failure as JSONFailure { throw .json(stage: stage, failure: failure) }
        catch is CancellationError { throw .cancelled }
        catch { throw .unexpectedJSONFailure(stage: stage) }
    }
}
