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
        try ModPackage.create(at: url, frontend: frontend)
        print("created \(url.fileSystemPath)")
    }

    public static func build(directory: String) throws(ModToolError) {
        let package = try ModPackage(directory: URL(filePath: directory, directoryHint: .isDirectory))
        if package.manifest.frontend == .wasm {
            try print("built \(package.build().fileSystemPath)")
        }

        let verified = try package.verified()
        let manifest = verified.package.manifest
        print("valid: \(manifest.id) \(manifest.version) (\(manifest.frontend.rawValue), \(verified.entry.count) bytes)")
    }

    public static func verify(directory: String) throws(ModToolError) {
        let package = try ModPackage(directory: URL(filePath: directory, directoryHint: .isDirectory))
        let verified = try package.verified()
        let manifest = verified.package.manifest
        print("verified: \(manifest.id) \(manifest.version)")
        print("  frontend: \(manifest.frontend.rawValue)")
        print("  entry: \(manifest.entry) (\(verified.entry.count) bytes)")
        print("  sha256: \(verified.fingerprint)")
    }

    public static func install(directory: String, root: String? = nil, force: Bool = false) throws(ModToolError) {
        let package = try ModPackage(directory: URL(filePath: directory, directoryHint: .isDirectory))
        let verified = try package.verified()
        let modsRoot = root.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? ModsRoot.defaultRoot
        try package.install(into: modsRoot, verified: verified, force: force)
        print("installed \(verified.package.manifest.id) into \(modsRoot.fileSystemPath)")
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
        try GuestSDK.sources()
    }
}
