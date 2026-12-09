public import Foundation
public import ModsABI
import Substrate

public enum ModToolError: Error, CustomStringConvertible, Sendable, LocalizedError {
    case invalid(String)
    case missing(String)
    case exists(String)
    case rejected(ModsStatus)

    public var description: String {
        switch self {
        case let .invalid(text):
            text

        case let .missing(path):
            "\(path) does not exist."

        case let .exists(text):
            text

        case let .rejected(status):
            "The mod was rejected: \(status.rawValue)."
        }
    }

    public var errorDescription: String? {
        description
    }
}

public enum ModTool {
    public static func initialize(directory: String, frontend: ModsFrontend) throws(ModToolError) {
        let url = URL(filePath: directory, directoryHint: .isDirectory)
        let name = url.lastPathComponent
        guard ModsValidator.validIdentifier(name) else {
            throw ModToolError.invalid(
                "The folder name \(name) is not a valid mod id. Rename it to lower-case ASCII letters, digits, dots, or hyphens.",
            )
        }

        let path = url.fileSystemPath
        guard !Files.exists(url) else {
            throw ModToolError.exists("\(path) already exists.")
        }

        let parent = url.deletingLastPathComponent()
        try Files.create(parent)
        let staging = parent.appending(path: ".\(name).\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? Files.remove(staging) }

        try ModScaffold(frontend: frontend, id: name, name: name).write(to: staging)
        try Files.move(staging, to: url)
        print("created \(path)")
    }

    public static func build(directory: String) throws(ModToolError) {
        let package = try ModPackage(directory: URL(filePath: directory, directoryHint: .isDirectory))
        if package.manifest.frontend == .wasm {
            let product = try SwiftToolchain.build(package)
            print("built \(product.fileSystemPath)")
        }

        let verified = try package.verified()
        guard let entry = verified.entryData else {
            throw ModToolError.invalid("The entry \(verified.manifest.entry) was not read.")
        }

        print("valid: \(verified.manifest.id) \(verified.manifest.version) (\(verified.manifest.frontend.rawValue), \(entry.count) bytes)")
    }

    public static func verify(directory: String) throws(ModToolError) {
        let package = try ModPackage(directory: URL(filePath: directory, directoryHint: .isDirectory))
        let verified = try package.verified()
        guard let entry = verified.entryData else {
            throw ModToolError.invalid("The entry \(verified.manifest.entry) was not read.")
        }

        let identity = Digest.hex(entry)
        print("verified: \(verified.manifest.id) \(verified.manifest.version)")
        print("  frontend: \(verified.manifest.frontend.rawValue)")
        print("  entry: \(verified.manifest.entry) (\(entry.count) bytes)")
        print("  sha256: \(identity)")
    }

    public static func install(directory: String, root: String? = nil, force: Bool = false) throws(ModToolError) {
        let package = try ModPackage(directory: URL(filePath: directory, directoryHint: .isDirectory))
        let verified = try package.verified()
        let modsRoot = root.map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? ModsRoot.url(in: defaultApplicationSupport)
        try package.install(into: modsRoot, verified: verified, force: force)
        print("installed \(verified.manifest.id) into \(modsRoot.fileSystemPath)")
    }

    public static func doctor() {
        print("mod")
        print("  ABI: \(ModsABI.version)")
        print("  Manifest schema: \(ModsABI.manifestSchema)")
        print("  Active capabilities: \(ModsABI.active.map(\.name).joined(separator: ", "))")
        print("  Reserved capabilities: \(ModsABI.reserved.map(\.name).joined(separator: ", "))")
        let limits = ModsLimits.defaults
        print("  Heap: \(limits[.heapBytes]) bytes")
        print("  Linear memory: \(limits[.linearMemoryBytes]) bytes")
        print("  Single call: \(limits[.callCpuMilliseconds]) ms CPU, \(limits[.callWallMilliseconds]) ms wall")
        print("  Wasm SDK: \((try? SwiftToolchain.wasmSDK()) ?? "not installed")")
        print()
        print("The Swift to WebAssembly build needs the swift.org toolchain and a WebAssembly SDK.")
        print("The Apple/Xcode toolchain cannot target WebAssembly. Run: swift sdk list")
    }

    public static func wasmSDK() throws(ModToolError) -> String {
        try SwiftToolchain.wasmSDK()
    }

    public static func guestSources() throws(ModToolError) -> [URL] {
        try ModSDK.sources()
    }

    private static var defaultApplicationSupport: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? FileManager.default.temporaryDirectory
    }
}
