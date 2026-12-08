import Foundation
import ModsABI
import Substrate

enum SwiftToolchain {
    struct ProcessResult: Sendable {
        let code: Int32
        let output: String
        let error: String
    }

    static func wasmSDK() throws(ModToolError) -> String {
        if let override = ProcessInfo.processInfo.environment["MODS_WASM_SDK"], !override.isEmpty {
            return override
        }

        let list = try launch(["swift", "sdk", "list"])
        guard list.code == 0 else {
            throw ModToolError.invalid("The Swift toolchain cannot list SDKs.\n\(list.error)")
        }

        let installed = list.output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasSuffix("_wasm") }
        guard let newest = installed.max(by: isNewerVersion) else {
            throw ModToolError.invalid(
                "No Swift WebAssembly SDK is installed. Install one from swift.org, verify with `swift sdk list`, or set MODS_WASM_SDK.",
            )
        }

        return newest
    }

    static func build(_ package: borrowing ModPackage) throws(ModToolError) -> URL {
        let packageURL = package.directory.appending(path: "Package.swift", directoryHint: .notDirectory)
        guard Files.exists(packageURL) else {
            throw ModToolError.missing(packageURL.fileSystemPath)
        }

        let sdk = try wasmSDK()
        let path = package.directory.fileSystemPath
        let build = try launch([
            "swift", "build",
            "--package-path", path,
            "--swift-sdk", sdk,
            "-c", "release",
        ])
        guard build.code == 0 else {
            throw ModToolError.invalid("The Swift WebAssembly build failed.\n\(build.error)")
        }

        let bin = try launch([
            "swift", "build",
            "--package-path", path,
            "--swift-sdk", sdk,
            "-c", "release",
            "--show-bin-path",
        ])
        guard bin.code == 0 else {
            throw ModToolError.invalid("The WebAssembly product path could not be read.\n\(bin.error)")
        }

        let directory = bin.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !directory.isEmpty else {
            throw ModToolError.invalid("The WebAssembly product path is empty.")
        }

        let binary = URL(filePath: directory, directoryHint: .isDirectory)
            .appending(path: "Mod.wasm", directoryHint: .notDirectory)
        guard Files.exists(binary) else {
            throw ModToolError.invalid("The WebAssembly product was not produced at \(binary.fileSystemPath).")
        }

        let destination = package.directory.appending(path: package.manifest.entry, directoryHint: .notDirectory)
        try Files.create(destination.deletingLastPathComponent())
        if Files.exists(destination) {
            try Files.remove(destination)
        }
        try Files.copy(binary, to: destination)
        return destination
    }

    private static func isNewerVersion(_ lhs: String, _ rhs: String) -> Bool {
        let left = versionNumbers(lhs)
        let right = versionNumbers(rhs)
        for (lhs, rhs) in zip(left, right) where lhs != rhs {
            return lhs < rhs
        }
        return left.count < right.count
    }

    private static func versionNumbers(_ name: String) -> [Int] {
        name.split { !$0.isNumber }.compactMap { Int($0) }
    }

    private static func launch(_ arguments: [String]) throws(ModToolError) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = arguments
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        do {
            try process.run()
        } catch {
            throw ModToolError.invalid("The Swift toolchain cannot run: \(error.localizedDescription)")
        }

        let data = drain([output.fileHandleForReading, error.fileHandleForReading])
        process.waitUntilExit()
        return ProcessResult(
            code: process.terminationStatus,
            output: text(data[0]),
            error: text(data[1]),
        )
    }

    private static func text(_ data: Data) -> String {
        if #available(macOS 26.0, *), let span = try? UTF8Span(validating: data.span) {
            return String(copying: span)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func drain(_ handles: [FileHandle]) -> [Data] {
        let buffers = Locked([Data](repeating: Data(), count: handles.count))
        DispatchQueue.concurrentPerform(iterations: handles.count) { index in
            let data = handles[index].readDataToEndOfFile()
            buffers.withLock { $0[index] = data }
        }
        return buffers.withLock { $0 }
    }
}
