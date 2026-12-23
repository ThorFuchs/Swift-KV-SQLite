# ``KVSQLite``

Store exact key-value maps in a SQLite database that your application owns.

## Overview

``KVSQLiteMap`` applies the contract of `KVMap` to rows in SQLite. Every operation runs
in a transaction you open, so map changes and changes to your own tables commit or roll
back together.

Add the adapter's tables at the next free position of your migrations, then use
``SQLiteSwift/SQLiteDatabase/kvWrite(limits:_:)`` and
``SQLiteSwift/SQLiteDatabase/kvRead(limits:_:)``:

```swift
let database = try await SQLiteDatabase.open(
    SQLiteConfiguration(path: path), migrations: [KVSQLiteSchema.migration(version: 1)])
let settings = try KVSQLiteMap(identity: KVKey("settings"))
let theme = try KVKey("theme")

try await database.kvWrite { tx in
    try settings.put(.string("dark"), for: theme, in: tx)
}
let value = try await database.kvRead { tx in try settings.lookup(theme, in: tx) }
```

A present JSON null is `.present(.null)`. An absent key is `.missing`.

### Errors and rollback

A failed operation leaves the map unchanged. If you catch its error inside the closure,
earlier changes of the same transaction still commit. If the error leaves the closure,
everything rolls back. A commit whose outcome is unknown is reported as Swift-SQLite's
`commitOutcomeUnknown` and never retried.

### Damaged and newer rows

A stored payload is parsed strictly. Rows that are malformed, too large or written with
an unknown ``KVSQLiteMap/codec`` fail with a typed error and are never overwritten by
``KVSQLiteMap/put(_:for:in:)``. ``KVSQLiteMap/discard(_:in:)`` removes such a row on
purpose.

This is an experimental API. It has no observation, paging, revisions or sync.

## Topics

### Maps

- ``KVSQLiteMap``

### Schema

- ``KVSQLiteSchema``

### Transactions

- ``SQLiteSwift/SQLiteDatabase/kvWrite(limits:_:)``
- ``SQLiteSwift/SQLiteDatabase/kvRead(limits:_:)``

### Errors

- ``KVSQLiteError``
- ``KVSQLitePayloadStage``
