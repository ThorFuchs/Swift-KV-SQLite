// SPDX-License-Identifier: Apache-2.0
public import SQLiteSwift

/// The adapter's tables, version 1.
///
/// The application owns its migration history, so it decides when these objects are
/// created: put ``migration(version:)`` at the next free position of its
/// migrations, or call ``install(in:)`` inside a migration of its own. One set of tables
/// holds any number of maps.
public enum KVSQLiteSchema {
    /// The table that holds one row per association.
    public static let entriesTable = "swift_kv_entries"
    /// The table that holds the entry count of each nonempty map.
    public static let mapsTable = "swift_kv_maps"

    static let objects: [(name: String, sql: String)] = [
        (mapsTable, """
        CREATE TABLE swift_kv_maps (
            map BLOB NOT NULL PRIMARY KEY CHECK (length(map) BETWEEN 1 AND 4096),
            entries INTEGER NOT NULL CHECK (entries >= 0)
        ) STRICT, WITHOUT ROWID
        """),
        (entriesTable, """
        CREATE TABLE swift_kv_entries (
            map BLOB NOT NULL CHECK (length(map) BETWEEN 1 AND 4096),
            key BLOB NOT NULL CHECK (length(key) BETWEEN 1 AND 4096),
            codec INTEGER NOT NULL,
            payload TEXT NOT NULL,
            PRIMARY KEY (map, key)
        ) STRICT, WITHOUT ROWID
        """),
        ("swift_kv_entries_inserted", """
        CREATE TRIGGER swift_kv_entries_inserted AFTER INSERT ON swift_kv_entries BEGIN
            INSERT INTO swift_kv_maps (map, entries) VALUES (NEW.map, 1)
                ON CONFLICT (map) DO UPDATE SET entries = entries + 1;
        END
        """),
        ("swift_kv_entries_deleted", """
        CREATE TRIGGER swift_kv_entries_deleted AFTER DELETE ON swift_kv_entries BEGIN
            UPDATE swift_kv_maps SET entries = entries - 1 WHERE map = OLD.map;
            DELETE FROM swift_kv_maps WHERE map = OLD.map AND entries = 0;
        END
        """)
    ]

    /// The migration that creates the adapter's tables, at a position the
    /// application chooses.
    public static func migration(version: Int) -> SQLiteMigration {
        SQLiteMigration(version: version, name: "swift-kv-sqlite/1",
                        sql: objects.map { $0.sql + ";" }.joined(separator: "\n"))
    }

    /// Creates the adapter's tables in a write transaction. Fails if one exists.
    public static func install(in transaction: SQLiteTransaction) throws(SQLiteError) {
        for object in objects { try transaction.execute(object.sql) }
    }

    /// Checks that every table and trigger has exactly this version's definition.
    ///
    /// Call it once after opening a database the application didn't just migrate.
    /// Map operations don't repeat the check.
    public static func verify(in transaction: SQLiteTransaction) throws(KVSQLiteError) {
        for object in objects {
            let rows = try sqlite { () throws(SQLiteError) in
                try transaction.queryRaw("SELECT sql FROM main.sqlite_schema WHERE name = ?",
                                         [.text(Array(object.name.utf8))])
            }
            guard let row = rows.first else { throw .schemaMissing(object: object.name) }
            guard rows.count == 1, row.values == [.text(Array(object.sql.utf8))] else {
                throw .schemaMismatch(object: object.name)
            }
        }
    }
}
