// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "KVSQLiteConsumerWitness",
    platforms: [.macOS(.v15), .iOS(.v18)],
    dependencies: [
        .package(path: "../.."),
        .package(url: "https://github.com/ThorFuchs/Swift-KV.git",
                 revision: "468458449d6f92bfd7fec24d10967b7883878571"),
        .package(url: "https://github.com/ThorFuchs/Swift-KV-JSON.git",
                 revision: "1f7e8c641e86fcdefbbd0ca80fa0763d1e3e0fa3"),
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", exact: "1.13.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", exact: "1.7.0")
    ],
    targets: [.executableTarget(name: "KVSQLiteConsumerWitness", dependencies: [
        .product(name: "KVSQLite", package: "Swift-KV-SQLite"),
        .product(name: "KV", package: "Swift-KV"),
        .product(name: "KVJSON", package: "Swift-KV-JSON"),
        .product(name: "JSON", package: "Swift-JSON"),
        .product(name: "SQLiteSwift", package: "Swift-SQLite")
    ])],
    swiftLanguageModes: [.v6]
)
