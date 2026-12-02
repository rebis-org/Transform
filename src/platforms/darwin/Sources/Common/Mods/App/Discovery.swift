public import Foundation
public import ModsABI
import Macros
import Substrate

public typealias ModsDiscoveredMod = ModsPackage

@MemberwiseInit
public struct ModsDiscoveryFailure: Sendable, Equatable {
    public var directory: URL
    public var message: String
}

@MemberwiseInit
public struct ModsScanResult: Sendable, Equatable {
    public var mods: [ModsDiscoveredMod]
    public var failures: [ModsDiscoveryFailure]
}

public typealias ModsDiscoveryError = ModsPackageError

@MemberwiseInit
public struct ModsDiscovery: Sendable {
    public var root: URL = ModsRoot.defaultRoot

    public func scan() throws(ModsDiscoveryError) -> ModsScanResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path(percentEncoded: false)) else {
            return ModsScanResult(mods: [], failures: [])
        }

        let root = root.resolvingSymlinksInPath()
        let candidates = try children(of: root)

        var mods: [ModsDiscoveredMod] = []
        var failures: [ModsDiscoveryFailure] = []

        for candidate in candidates {
            do {
                guard try isDirectory(candidate) else { continue }

                let directory = candidate.resolvingSymlinksInPath()
                guard contains(directory, in: root) else {
                    throw ModsDiscoveryError(message: "The mod \(candidate.lastPathComponent) escapes the mods root.")
                }

                try mods.append(ModsPackage.load(directory, fingerprint: Self.fingerprint))
            } catch {
                let failure = error as? ModsPackageError
                    ?? ModsPackageError(message: String(describing: error))
                failures.append(ModsDiscoveryFailure(directory: candidate, message: failure.message))
                Log.shared.emit(
                    "mods.discovery.failed",
                    category: .mods,
                    level: .warning,
                    message: failure.message,
                    fields: ["directory": .text(candidate.lastPathComponent)],
                    error: failure,
                )
            }
        }

        return ModsScanResult(
            mods: mods.sorted { $0.manifest.id < $1.manifest.id },
            failures: failures.sorted { $0.directory.lastPathComponent < $1.directory.lastPathComponent },
        )
    }

    private func children(of directory: URL) throws(ModsDiscoveryError) -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles],
            )
        } catch {
            throw ModsDiscoveryError(message: String(describing: error))
        }
    }

    private func isDirectory(_ url: URL) throws(ModsDiscoveryError) -> Bool {
        do {
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        } catch {
            throw ModsDiscoveryError(message: String(describing: error))
        }
    }

    private static func fingerprint(_ bytes: Data) -> String {
        Digest.hex(bytes)
    }

    private func contains(_ url: URL, in root: URL) -> Bool {
        let path = normalized(url)
        let rootPath = normalized(root)
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private func normalized(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}

public enum ModsSamples {
    public static let identifiers = samples.map(\.id)

    private struct Sample: Sendable {
        let id: String
        let entry: String

        var files: [String] { ["mod.json", entry] }
    }

    private static let samples = [
        Sample(id: "dev.rebis.sample.js", entry: "main.js"),
        Sample(id: "dev.rebis.sample.wasm", entry: "main.wasm"),
    ]

    public static func hasInstalled(in root: URL = ModsPaths.defaultRoot, source: URL? = nil) -> Bool {
        !installedIdentifiers(in: root, source: source).isEmpty
    }

    public static func installedIdentifiers(in root: URL = ModsPaths.defaultRoot, source: URL? = nil) -> [String] {
        guard let source = source ?? bundledSource() else { return [] }

        return samples.filter { matches($0, root: root, source: source) }.map(\.id)
    }

    @discardableResult
    public static func install(into root: URL = ModsPaths.defaultRoot, source: URL? = nil) throws -> [URL] {
        let fileManager = FileManager.default
        guard let source = source ?? bundledSource(),
              fileManager.fileExists(atPath: source.fileSystemPath) else { return [] }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var installed: [URL] = []
        for sample in samples {
            let (from, to) = directories(of: sample, root: root, source: source)
            guard isComplete(sample, in: from),
                  !fileManager.fileExists(atPath: to.fileSystemPath) else { continue }

            try fileManager.copyItem(at: from, to: to)
            installed.append(to)
        }
        return installed
    }

    @discardableResult
    public static func uninstall(from root: URL = ModsPaths.defaultRoot, source: URL? = nil) throws -> [URL] {
        guard let source = source ?? bundledSource() else { return [] }

        let fileManager = FileManager.default
        var removed: [URL] = []
        for sample in samples where matches(sample, root: root, source: source) {
            let installed = directories(of: sample, root: root, source: source).installed
            try fileManager.removeItem(at: installed)
            removed.append(installed)
        }
        return removed
    }

    private static func directories(of sample: Sample, root: URL, source: URL) -> (shipped: URL, installed: URL) {
        (
            source.appending(path: sample.id, directoryHint: .isDirectory),
            root.appending(path: sample.id, directoryHint: .isDirectory),
        )
    }

    private static func matches(_ sample: Sample, root: URL, source: URL) -> Bool {
        let (shipped, installed) = directories(of: sample, root: root, source: source)
        for name in sample.files {
            let shippedFile = shipped.appending(path: name)
            let installedFile = installed.appending(path: name)

            guard let shippedValues = try? shippedFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  let installedValues = try? installedFile.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  shippedValues.isRegularFile == true,
                  installedValues.isRegularFile == true,
                  shippedValues.fileSize == installedValues.fileSize,
                  let shippedData = try? Data(contentsOf: shippedFile),
                  let installedData = try? Data(contentsOf: installedFile),
                  shippedData == installedData else {
                return false
            }
        }
        return true
    }

    private static func isComplete(_ sample: Sample, in directory: URL) -> Bool {
        sample.files.allSatisfy {
            FileManager.default.fileExists(atPath: directory.appending(path: $0).fileSystemPath)
        }
    }

    private static func bundledSource() -> URL? {
        Bundle.main.resourceURL?.appending(path: "Mods", directoryHint: .isDirectory)
    }
}
