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
