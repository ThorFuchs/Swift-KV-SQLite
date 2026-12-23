// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

// These apply to the adapter alone. A command-line flag would reach the dependencies too.
let strict: [SwiftSetting] = [.strictMemorySafety(), .treatWarning("StrictMemorySafety", as: .error)]

let package = Package(
    name: "Swift-KV-SQLite",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "KVSQLite", targets: ["KVSQLite"])],
    dependencies: [
        // The same revision as Swift-KV-JSON, so that one graph can hold both.
        .package(url: "https://github.com/ThorFuchs/Swift-KV.git",
                 revision: "468458449d6f92bfd7fec24d10967b7883878571"),
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", exact: "1.13.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", exact: "1.7.0")
    ],
    targets: [
        .target(name: "KVSQLite", dependencies: [
            .product(name: "KV", package: "Swift-KV"),
            .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite")
        ], swiftSettings: strict),
        .testTarget(name: "KVSQLiteTests", dependencies: [
            "KVSQLite",
            .product(name: "KV", package: "Swift-KV"),
            .product(name: "JSON", package: "Swift-JSON"),
            .product(name: "SQLiteSwift", package: "Swift-SQLite")
        ], swiftSettings: strict)
    ],
    swiftLanguageModes: [.v6]
)
