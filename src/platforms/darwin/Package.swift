// swift-tools-version: 6.4

import CompilerPluginSupport
import Foundation
import PackageDescription

private struct SwiftFlags: Decodable {
    let upcoming: [String]
    let experimental: [String]
}

private let swiftFlags: SwiftFlags = {
    let url = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "flags.json", directoryHint: .notDirectory)
    do {
        return try JSONDecoder().decode(SwiftFlags.self, from: Data(contentsOf: url))
    } catch {
        fatalError("flags.json is unreadable or malformed: \(error)")
    }
}()

private let upcoming = swiftFlags.upcoming
private let experimental = swiftFlags.experimental

private let swiftSettings: [SwiftSetting] =
    [.treatAllWarnings(as: .error), .strictMemorySafety()]
        + upcoming.map { .enableUpcomingFeature($0) }
        + experimental.map { .enableExperimentalFeature($0) }

let package = Package(
    name: "Transform",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "Macros", targets: ["Macros"]),
        .library(name: "Markup", targets: ["Markup"]),
        .library(name: "StdK", targets: ["StdK"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", .upToNextMinor(from: "1.0.2")),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.8.1"),
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
        .package(url: "https://github.com/p-x9/MachOKit.git", from: "0.56.2"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.7.4"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
    ],
    targets: [
        .binaryTarget(
            name: "StdK",
            url: "https://github.com/rebis-org/libstd/releases/download/0.17.1-45958256867-1/stdk-mergeable-darwin-universal-0.17.1-065db69c.zip",
            checksum: "0fcaad3172c6c361ef4c0a6c8e9d383fb7007e4ea5d2e204a894bbe2aa2bb5ea",
        ),
        .target(
            name: "Macros",
            dependencies: ["Macro"],
            path: "Sources/Common/Macros",
            exclude: ["Macro"],
            swiftSettings: swiftSettings,
        ),
        .macro(
            name: "Macro",
            dependencies: [
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
            ],
            path: "Sources/Common/Macros/Macro",
            swiftSettings: swiftSettings,
        ),
        .target(
            name: "Markup",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
                "Macros",
            ],
            path: "Sources/Common/Markup",
            swiftSettings: swiftSettings,
        ),
        .executableTarget(
            name: "Scripts",
            dependencies: [
                "Markup",
                "Macros",
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system"),
                .product(name: "MachOKit", package: "MachOKit"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/Scripts",
            swiftSettings: swiftSettings,
        ),
        .testTarget(
            name: "MacrosTests",
            dependencies: [
                "Macro",
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
            ],
            path: "Tests/Macros",
            swiftSettings: swiftSettings,
        ),
        .testTarget(
            name: "ScriptsTests",
            dependencies: ["Scripts", "Markup"],
            path: "Tests/Scripts",
            swiftSettings: swiftSettings,
        ),
    ],
    swiftLanguageModes: [.v6],
)
