# Swift-KV-SQLite

Stores [Swift-KV](https://github.com/ThorFuchs/Swift-KV) maps with
[Swift-JSON](https://github.com/ThorFuchs/Swift-JSON) values in a SQLite database that the
application owns. Map changes and the application's own rows commit or roll back together.

**Experimental.** Neither the API nor the stored format is stable. Until 1.0, a new minor version can change both.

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

## Use

Add the package to your dependencies:

```
.package(url: "https://github.com/ThorFuchs/Swift-KV-SQLite.git", .upToNextMinor(from: "0.1.0"))
```

The package accepts Swift-KV from 0.1.0, Swift-JSON from 2.0.0 and Swift-SQLite from 1.9.1,
each up to the next major version. [Swift-KV-JSON](https://github.com/ThorFuchs/Swift-KV-JSON)
accepts the same versions, so one application can use both adapters. It needs Swift 6.4 and declares macOS 15 and iOS 18.

## Check

```sh
swift test
swift run --package-path Examples/KVSQLiteConsumerWitness
python3 -B Tools/qualify.py --lane linux --output-dir .qualification/linux
```

- [Storage profile](Specification/KV-K2-SQLite.md)
- [DocC](Sources/KVSQLite/KVSQLite.docc/KVSQLite.md)
- [Example application](Examples/KVSQLiteConsumerWitness/Sources/KVSQLiteConsumerWitness/main.swift)

The adapter was developed in Swift-KV ([pull request 6](https://github.com/ThorFuchs/Swift-KV/pull/6))
and is maintained here.
