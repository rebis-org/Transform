// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "Dependencies",
    dependencies: [
        .package(url: "https://github.com/ordo-one/FuzzyMatch.git", from: "1.4.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(path: "../Vendor/KSCrash"),
        .package(url: "https://github.com/swiftwasm/WasmKit.git", exact: "0.5.0"),
    ],
    targets: [],
)
