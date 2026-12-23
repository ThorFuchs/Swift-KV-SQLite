// SPDX-License-Identifier: Apache-2.0
public import JSON
public import KV
public import SQLiteSwift

/// The payload operation in which Swift-JSON failed.
public enum KVSQLitePayloadStage: Sendable, Equatable {
    /// Validation of the configured JSON limits.
    case configuration
    /// Serializing a value before it is stored.
    case writing
    /// Parsing a stored payload.
    case reading
}

/// A failure of the SQLite adapter. No case carries a key or a payload.
public enum KVSQLiteError: Error, Sendable, Equatable {
    /// The KV contract refused the operation: a duplicate or missing key, a key over
    /// the map's limit, or a full map. The store is unchanged.
    case mapping(KVError)
    /// Swift-JSON refused a value or a stored payload.
    case json(stage: KVSQLitePayloadStage, failure: JSONFailure)
    /// Swift-JSON failed with an error outside its documented type.
    case unexpectedJSONFailure(stage: KVSQLitePayloadStage)
    /// A payload limit isn't positive.
    case invalidPayloadLimit
    /// A new or stored payload is larger than the map's payload limit.
    case payloadTooLarge(maximum: Int)
    /// Loading the map would read more payload bytes than the call allows.
    case loadTooLarge(maximum: Int)
    /// A stored key violates the KV key contract.
    case invalidStoredKey(KVError)
    /// A stored row was written with a payload profile this version doesn't know.
    case unsupportedCodec(Int64)
    /// A stored row or entry count doesn't have the adapter's shape.
    case malformedStorage
    /// A table or trigger of the adapter is absent.
    case schemaMissing(object: String)
    /// A table or trigger of the adapter differs from this version's definition.
    case schemaMismatch(object: String)
    /// The task was cancelled.
    case cancelled
    /// SQLite or Swift-SQLite failed. This includes an unknown commit outcome.
    case sqlite(SQLiteError)
}

func sqlite<T>(_ operation: () throws(SQLiteError) -> T) throws(KVSQLiteError) -> T {
    do throws(SQLiteError) { return try operation() } catch { throw .sqlite(error) }
}
