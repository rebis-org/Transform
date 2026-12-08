import Foundation
import ModsABI
import ModsSDK
import Substrate

struct ModScaffold: Sendable {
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
        for guest in try ModSDK.sources() {
            try files.append(("Sources/Mod/GuestKit/\(guest.lastPathComponent)", Files.read(guest)))
        }
        return files
    }

    private func package() throws(ModToolError) -> String {
        let root = try ModSDK.packageRoot()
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

enum ModSDK {
    static func sources() throws(ModToolError) -> [URL] {
        let root = try packageRoot()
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

    static func packageRoot() throws(ModToolError) -> URL {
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
