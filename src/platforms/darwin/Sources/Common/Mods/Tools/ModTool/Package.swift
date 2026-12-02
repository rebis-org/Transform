import Foundation
import ModsABI
import ModsSDK
import Substrate

enum Files {
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.fileSystemPath)
    }

    static func read(_ url: URL) throws(ModToolError) -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be read: \(error.localizedDescription)")
        }
    }

    static func write(_ data: borrowing Data, to url: URL) throws(ModToolError) {
        try create(url.deletingLastPathComponent())
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be written: \(error.localizedDescription)")
        }
    }

    static func create(_ url: URL) throws(ModToolError) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be created: \(error.localizedDescription)")
        }
    }

    static func move(_ url: URL, to destination: URL) throws(ModToolError) {
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be moved: \(error.localizedDescription)")
        }
    }

    static func copy(_ url: URL, to destination: URL) throws(ModToolError) {
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be copied: \(error.localizedDescription)")
        }
    }

    static func replace(_ url: URL, with replacement: URL) throws(ModToolError) -> URL {
        let result: URL?
        do {
            result = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be replaced: \(error.localizedDescription)")
        }
        guard let result else {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be replaced.")
        }

        return result
    }

    static func remove(_ url: URL) throws(ModToolError) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be removed: \(error.localizedDescription)")
        }
    }

    static func children(of url: URL) throws(ModToolError) -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        } catch {
            throw ModToolError.invalid("\(url.fileSystemPath) could not be read: \(error.localizedDescription)")
        }
    }

    static func staged(
        in parent: URL,
        named name: String,
        _ body: (URL) throws(ModToolError) -> Void,
    ) throws(ModToolError) {
        try create(parent)
        let staging = parent.appending(path: ".\(name).\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? remove(staging) }
        try create(staging)
        try body(staging)
    }
}

struct ModPackage: Sendable {
    struct Verified: Sendable {
        let package: ModsPackage
        let entry: Data

        var fingerprint: String { package.entryFingerprint }
    }

    let directory: URL
    let manifest: ModsManifest

    init(directory: URL) throws(ModToolError) {
        do {
            let file = try ModsPackage.manifest(in: directory)
            self.directory = file.directory
            manifest = file.manifest
        } catch {
            throw Self.toolError(error)
        }
    }

    static func create(at directory: URL, frontend: ModsFrontend) throws(ModToolError) {
        let name = directory.lastPathComponent
        guard ModsValidator.validIdentifier(name) else {
            throw ModToolError.invalid(
                "The folder name \(name) is not a valid mod id. Rename it to lower-case ASCII letters, digits, dots, or hyphens.",
            )
        }
        guard !Files.exists(directory) else {
            throw ModToolError.exists("\(directory.fileSystemPath) already exists.")
        }

        let scaffold = Scaffold(frontend: frontend, id: name, name: name)
        try Files.staged(in: directory.deletingLastPathComponent(), named: name) { (staging: URL) throws(ModToolError) in
            try scaffold.write(to: staging)
            try Files.move(staging, to: directory)
        }
    }

    func verified() throws(ModToolError) -> Verified {
        let package: ModsPackage
        do {
            package = try ModsPackage.load(directory, reading: true) { Digest.hex($0) }
        } catch {
            throw Self.toolError(error)
        }
        guard let entry = package.entryData else {
            throw ModToolError.invalid("The entry \(package.manifest.entry) was not read.")
        }

        return Verified(package: package, entry: entry)
    }

    func build() throws(ModToolError) -> URL {
        let packageURL = directory.appending(path: "Package.swift", directoryHint: .notDirectory)
        guard Files.exists(packageURL) else {
            throw ModToolError.missing(packageURL.fileSystemPath)
        }

        let sdk = try SwiftToolchain.wasmSDK()
        let arguments = [
            "swift", "build",
            "--package-path", directory.fileSystemPath,
            "--swift-sdk", sdk,
            "-c", "release",
        ]
        let build = try SwiftToolchain.launch(arguments)
        guard build.code == 0 else {
            throw ModToolError.invalid("The Swift WebAssembly build failed.\n\(build.error)")
        }

        let product = try SwiftToolchain.launch(arguments + ["--show-bin-path"])
        guard product.code == 0 else {
            throw ModToolError.invalid("The WebAssembly product path could not be read.\n\(product.error)")
        }

        let binPath = product.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !binPath.isEmpty else {
            throw ModToolError.invalid("The WebAssembly product path is empty.")
        }

        let binary = URL(filePath: binPath, directoryHint: .isDirectory)
            .appending(path: "Mod.wasm", directoryHint: .notDirectory)
        guard Files.exists(binary) else {
            throw ModToolError.invalid("The WebAssembly product was not produced at \(binary.fileSystemPath).")
        }

        let destination = directory.appending(path: manifest.entry, directoryHint: .notDirectory)
        try Files.create(destination.deletingLastPathComponent())
        if Files.exists(destination) {
            try Files.remove(destination)
        }
        try Files.copy(binary, to: destination)
        return destination
    }

    func install(into root: URL, verified: Verified, force: Bool) throws(ModToolError) {
        let package = verified.package
        let entry = verified.entry
        let manifest = package.manifest
        let destination = root.appending(path: manifest.id, directoryHint: .isDirectory)
        guard force || !Files.exists(destination) else {
            throw ModToolError.exists(
                "A mod named \(manifest.id) already exists at \(destination.path(percentEncoded: false)); pass --force to replace it.",
            )
        }

        try Files.staged(in: root, named: manifest.id) { (staging: URL) throws(ModToolError) in
            let manifestURL = staging.appending(path: "mod.json", directoryHint: .notDirectory)
            try Files.write(package.manifestData, to: manifestURL)
            try Files.write(entry, to: staging.appending(path: manifest.entry, directoryHint: .notDirectory))
            if Files.exists(destination) {
                _ = try Files.replace(destination, with: staging)
            } else {
                try Files.move(staging, to: destination)
            }
        }
    }

    private static func toolError(_ error: ModsPackageError) -> ModToolError {
        if let status = error.status {
            return .rejected(status)
        }
        return .invalid(error.message)
    }
}

private struct Scaffold: Sendable {
    let frontend: ModsFrontend
    let id: String
    let name: String

    func write(to directory: URL) throws(ModToolError) {
        try Files.create(directory)
        for file in try files() {
            try Files.write(file.data, to: directory.appending(path: file.path, directoryHint: .notDirectory))
        }
    }

    private var manifest: ModsManifest {
        ModsManifest(
            abi: .init(minimum: ModsABI.version, maximum: ModsABI.version),
            id: id,
            name: name,
            version: "0.1.0",
            frontend: frontend,
            entry: "main." + frontend.entryExtension,
            capabilities: [
                .init(capability: "rules", version: 1),
                .init(capability: "archive", version: 1),
            ],
            limits: [:],
        )
    }

    private func files() throws(ModToolError) -> [(path: String, data: Data)] {
        var files: [(path: String, data: Data)] = [("mod.json", Data(ModsCodec.emit(manifest.tree)))]
        switch frontend {
        case .javaScript:
            files.append(("main.js", Data(javaScript.utf8)))

        case .wasm:
            try files.append(contentsOf: wasm())
        }
        return files
    }

    private var javaScript: String {
        """
        Transform.provide("rules", 1, {
          list() {
            return [
              { name: "Build junk", pattern: "(^|/)build/", kind: "glob" },
            ];
          },
        });
        """
    }

    private func wasm() throws(ModToolError) -> [(path: String, data: Data)] {
        let packageText = try package()
        var files: [(path: String, data: Data)] = [
            ("Package.swift", Data(packageText.utf8)),
            ("Sources/Mod/main.swift", Data(source.utf8)),
        ]
        for guest in try GuestSDK.sources() {
            try files.append(("Sources/Mod/GuestKit/\(guest.lastPathComponent)", Files.read(guest)))
        }
        return files
    }

    private func package() throws(ModToolError) -> String {
        let root = try GuestSDK.root()
        return """
        // swift-tools-version: 6.4
        import PackageDescription

        let package = Package(
            name: "Mod",
            platforms: [.macOS(.v14)],
            products: [.executable(name: "Mod", targets: ["Mod"])],
            dependencies: [
                .package(name: "Transform", path: \(String(reflecting: root.fileSystemPath))),
            ],
            targets: [
                .executableTarget(
                    name: "Mod",
                    dependencies: [.product(name: "Macros", package: "Transform")],
                    swiftSettings: [.enableExperimentalFeature("Extern")],
                    linkerSettings: [
                        .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"]),
                        .unsafeFlags(["-Xlinker", "--export-memory"]),
                        .unsafeFlags(["-Xlinker", "--export=transform_abi_version"]),
                        .unsafeFlags(["-Xlinker", "--export=transform_alloc"]),
                        .unsafeFlags(["-Xlinker", "--export=transform_dispatch"]),
                        .unsafeFlags(["-Xlinker", "--max-memory=67108864"]),
                    ],
                ),
            ],
            swiftLanguageModes: [.v6],
        )
        """
    }

    private var source: String {
        let declared = HostcallSignature.declaredParameters
        let names = (0 ..< declared).map { "parameter\($0)" }
        let parameterList = names.lazy.map { "_ \($0): Int32" }.joined(separator: ", ")
        return """
        import Foundation
        enum SampleMod: RulesProvider {
            static func rules() -> [Rule] {
                #if os(WASI)
                _ = Host(transport: WasmHostTransport()).call("log.write", Data(#"{"line":"listing rules"}"#.utf8))
                #endif
                return [Rule(name: "example", pattern: "^example$", kind: .regex)]
            }
        }

        @_cdecl("transform_abi_version")
        func transformABIVersion() -> Int32 { GuestRuntime.abiVersion }

        @_cdecl("transform_alloc")
        func transformAlloc(_ size: Int32) -> Int32 { GuestRuntime.allocate(size) }

        @_cdecl("transform_dispatch")
        func transformDispatch(
            \(parameterList)
        ) -> Int64 {
            GuestRuntime.dispatchPacked(
                SampleMod.self,
                capability: string(\(names[0]), \(names[1])),
                method: string(\(names[2]), \(names[3])),
                payload: data(\(names[4]), \(names[5])),
            )
        }

        private func string(_ pointer: Int32, _ length: Int32) -> String {
            guard let base = UnsafeRawPointer(bitPattern: Int(pointer)), length > 0 else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: base, count: Int(length)), as: UTF8.self)
        }

        private func data(_ pointer: Int32, _ length: Int32) -> Data {
            guard let base = UnsafeRawPointer(bitPattern: Int(pointer)), length > 0 else { return Data() }
            return Data(bytes: base, count: Int(length))
        }
        """
    }
}

enum GuestSDK {
    static func sources() throws(ModToolError) -> [URL] {
        let root = try root()
        let sdk = root.appending(path: "Sources/Common/Mods/SDK", directoryHint: .isDirectory)
        let files = try Files.children(of: sdk)
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else {
            throw ModToolError.invalid("The guest SDK directory has no Swift sources.")
        }
        guard files.contains(where: { $0.lastPathComponent == "Generated.swift" }) else {
            throw ModToolError.invalid("The guest SDK is missing Generated.swift.")
        }

        return files
    }

    static func root() throws(ModToolError) -> URL {
        var url = URL(filePath: #filePath).deletingLastPathComponent()
        while url.path != "/" {
            let candidate = url.appending(
                path: "Sources/Common/Mods/SDK/Generated.swift",
                directoryHint: .notDirectory,
            )
            if Files.exists(candidate) {
                return url
            }
            url.deleteLastPathComponent()
        }
        throw ModToolError.invalid("The guest SDK is not beside the tool sources.")
    }
}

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
                "No Swift WebAssembly SDK is installed. Install one from swift.org, verify with swift sdk list, or set MODS_WASM_SDK.",
            )
        }

        return newest
    }

    static func launch(_ arguments: [String]) throws(ModToolError) -> ProcessResult {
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
