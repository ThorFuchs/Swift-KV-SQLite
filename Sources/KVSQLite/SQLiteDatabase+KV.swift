// SPDX-License-Identifier: Apache-2.0
public import SQLiteSwift

extension SQLiteDatabase {
    /// Runs `body` in one write transaction and commits it if `body` returns.
    ///
    /// SQLiteSwift's own `write` accepts only closures that throw `SQLiteError`. This
    /// one accepts any error, so map operations and the application's own statements
    /// can share a transaction. Every thrown error rolls the transaction back.
    ///
    /// A failed commit throws `SQLiteError`. With the code `commitOutcomeUnknown` the
    /// write may or may not be durable; it is never retried.
    ///
    /// - Parameters:
    ///   - limits: Time and instruction bounds, as for `write`.
    ///   - body: The transaction's work.
    /// - Returns: What `body` returned, after the commit.
    /// - Throws: What `body` threw, or `SQLiteError` from the transaction itself.
    @discardableResult
    public func kvWrite<T: Sendable>(
        limits: SQLiteOperationLimits? = nil,
        _ body: @escaping @Sendable (SQLiteTransaction) throws -> T
    ) async throws -> T {
        let result = try await writeOrRollback(limits: limits) {
            (transaction) throws(SQLiteError) -> SQLiteTransactionOutcome<Result<T, any Error>> in
            do { return .commit(.success(try body(transaction))) }
            catch let error as SQLiteError { throw error }
            catch { return .rollback(.failure(error)) }
        }
        return try result.get()
    }

    /// Runs `body` in one read transaction, which sees a single snapshot.
    ///
    /// - Parameters:
    ///   - limits: Time and instruction bounds, as for `read`.
    ///   - body: The transaction's work.
    /// - Returns: What `body` returned.
    /// - Throws: What `body` threw, or `SQLiteError` from the transaction itself.
    public func kvRead<T: Sendable>(
        limits: SQLiteOperationLimits? = nil,
        _ body: @escaping @Sendable (SQLiteTransaction) throws -> T
    ) async throws -> T {
        let result = try await read(limits: limits) { (transaction) throws(SQLiteError) -> Result<T, any Error> in
            do { return .success(try body(transaction)) }
            catch let error as SQLiteError { throw error }
            catch { return .failure(error) }
        }
        return try result.get()
    }
}
