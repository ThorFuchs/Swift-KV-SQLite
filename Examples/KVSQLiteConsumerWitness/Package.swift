// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "KVSQLiteConsumerWitness",
    platforms: [.macOS(.v15), .iOS(.v18)],
    dependencies: [
        .package(path: "../.."),
        .package(url: "https://github.com/ThorFuchs/Swift-KV.git", from: "0.1.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-KV-JSON.git",
                 revision: "1f7e8c641e86fcdefbbd0ca80fa0763d1e3e0fa3"),
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", from: "1.8.0")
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
