// SPDX-License-Identifier: Apache-2.0
// An application of its own: imports a KVJSON document into SQLite next to its own
// table, fails one transaction, reopens the file and exports the same bytes.
import Foundation
import JSON
import KV
import KVJSON
import KVSQLite
import SQLiteSwift

struct Abort: Error {}

func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL KVSQLiteConsumerWitness: \(message)"); exit(1) }
}

let directory = FileManager.default.temporaryDirectory.appending(path: "kvsqlite-witness-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }

let configuration = SQLiteConfiguration(path: directory.appending(path: "app.sqlite").path)
let migrations = [
    SQLiteMigration(version: 1, name: "imports", sql: "CREATE TABLE imports (id INTEGER PRIMARY KEY, name TEXT NOT NULL) STRICT"),
    KVSQLiteSchema.migration(version: 2)
]
let codec = try KVJSONCodec()
let document = Array(#"{"entries":[["A",""],["a",false],["e\u0301",null],["é",{"a":[0,1],"b":9007199254740993123456789}]],"format":"swift-kv/1"}"#.utf8)
let imported = try codec.decode(document)
let settings = try KVSQLiteMap(identity: KVKey("settings"))

let database = try await SQLiteDatabase.open(configuration, migrations: migrations)
try await database.kvWrite { tx in
    try tx.execute("INSERT INTO imports VALUES (1, 'first')")
    for entry in imported.entriesInUTF8Order() { try settings.insert(entry.value, for: entry.key, in: tx) }
}
do {
    try await database.kvWrite { tx in
        try tx.execute("INSERT INTO imports VALUES (2, 'second')")
        try settings.put(.string("lost"), for: KVKey("A"), in: tx)
        throw Abort()
    }
    check(false, "the transaction committed")
} catch is Abort {}
await database.close()

let reopened = try await SQLiteDatabase.open(configuration, migrations: migrations)
let (map, rows) = try await reopened.kvRead { tx in
    try KVSQLiteSchema.verify(in: tx)
    return (try settings.load(in: tx), try tx.query("SELECT id FROM imports").count)
}
let missing = try await reopened.kvRead { tx in try settings.lookup(KVKey("missing"), in: tx) }
await reopened.close()
let exported = try codec.encode(map)
check(rows == 1, "the application's row wasn't rolled back")
check(missing == .missing, "an absent key was found")
check(exported == (try codec.encode(imported)), "the exported document differs")
print("PASS KVSQLiteConsumerWitness: import, shared transaction, rollback, reopen and identical export")
