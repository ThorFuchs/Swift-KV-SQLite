// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON
import KV
import SQLiteSwift
import Testing
@testable import KVSQLite

/// A database file in a directory of its own, removed after the test.
struct Fixture {
    let path: String
    let migrations = [
        SQLiteMigration(version: 1, name: "app", sql: "CREATE TABLE app (id INTEGER PRIMARY KEY, note TEXT) STRICT"),
        KVSQLiteSchema.migration(version: 2)
    ]

    func open(limits: SQLiteLimits = .init()) async throws -> SQLiteDatabase {
        var configuration = SQLiteConfiguration(path: path)
        configuration.limits = limits
        return try await SQLiteDatabase.open(configuration, migrations: migrations)
    }

    static func run(_ body: (Fixture, SQLiteDatabase) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "kvsqlite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture(path: directory.appending(path: "store.sqlite").path)
        let database = try await fixture.open()
        do { try await body(fixture, database) } catch { await database.close(); throw error }
        await database.close()
    }
}

func parse(_ text: String) throws -> JSON { try JSONParser().parse(text) }

extension SQLiteDatabase {
    func raw(_ sql: String, _ bindings: [SQLiteRawValue] = []) async throws {
        try await write { (tx) throws(SQLiteError) in _ = try tx.executeRaw(sql, bindings) }
    }

    func rows(_ sql: String) async throws -> [[SQLiteRawValue]] {
        try await read { (tx) throws(SQLiteError) in try tx.queryRaw(sql).map(\.values) }
    }
}

/// Blocks a database thread until the test opens it.
final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    func wait() { semaphore.wait() }
}
