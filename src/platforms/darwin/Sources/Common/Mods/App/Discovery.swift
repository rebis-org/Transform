public import Foundation
public import ModsABI
import Darwin
import Macros
import Substrate

@MemberwiseInit
public struct ModsDiscoveredMod: Sendable, Equatable {
    public var manifest: ModsManifest
    public var directory: URL
    public var entry: URL
    public var entrySize: Int
    public var entryFingerprint: String
}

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

public struct ModsDiscoveryError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

@MemberwiseInit
public struct ModsDiscovery: Sendable {
    public var root: URL = ModsPaths.defaultRoot

    public func scan() throws(ModsDiscoveryError) -> ModsScanResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.fileSystemPath) else {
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
                    throw ModsDiscoveryError("The mod \(candidate.lastPathComponent) escapes the mods root.")
                }

                try mods.append(load(directory))
            } catch let error as ModsDiscoveryError {
                failures.append(ModsDiscoveryFailure(directory: candidate, message: error.message))
                Log.shared.emit(
                    "mods.discovery.failed",
                    category: .mods,
                    level: .warning,
                    message: error.message,
                    fields: ["directory": .text(candidate.lastPathComponent)],
                    error: error,
                )
            } catch {
                throw ModsDiscoveryError(String(describing: error))
            }
        }

        return ModsScanResult(
            mods: mods.sorted { $0.manifest.id < $1.manifest.id },
            failures: failures.sorted { $0.directory.lastPathComponent < $1.directory.lastPathComponent },
        )
    }

    private func loadManifest(in directory: URL) throws(ModsDiscoveryError) -> ModsManifest {
        let manifestURL = directory.appending(path: "mod.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: manifestURL.fileSystemPath) else {
            throw ModsDiscoveryError("The mod \(directory.lastPathComponent) has no mod.json.")
        }

        let manifestSize = try fileSize(manifestURL)
        let manifestCap = min(ModsABI.limit(.manifestBytes).maximum, ModsWire.maxPayloadBytes)
        guard manifestSize <= manifestCap else {
            throw ModsDiscoveryError(
                "The manifest is \(manifestSize) bytes; the limit is \(ModsABI.limit(.manifestBytes).maximum).",
            )
        }

        let data = try data(at: manifestURL)
        guard data.count <= manifestCap else {
            throw ModsDiscoveryError(
                "The manifest is \(data.count) bytes; the limit is \(ModsABI.limit(.manifestBytes).maximum).",
            )
        }
        guard let tree = ModsCodec.parse(data), let manifest = ModsManifest(tree) else {
            throw ModsDiscoveryError("The manifest is invalid: The manifest could not be parsed.")
        }

        if let status = ModsValidator.status(of: manifest) {
            throw ModsDiscoveryError("The manifest is invalid: \(status.rawValue)")
        }

        return manifest
    }

    private func load(_ directory: URL) throws(ModsDiscoveryError) -> ModsDiscoveredMod {
        let manifest = try loadManifest(in: directory)
        guard directory.lastPathComponent == manifest.id else {
            throw ModsDiscoveryError(
                "The directory \(directory.lastPathComponent) does not match the manifest id \(manifest.id).",
            )
        }

        let entryURL = directory.appending(path: manifest.entry, directoryHint: .notDirectory)
        guard entryURL.pathExtension == manifest.frontend.entryExtension else {
            throw ModsDiscoveryError("The entry \(manifest.entry) does not match the declared frontend.")
        }
        guard !isSymbolicLink(entryURL) else {
            throw ModsDiscoveryError("The entry \(manifest.entry) is a symbolic link.")
        }

        let resolvedEntry = entryURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: resolvedEntry.fileSystemPath) else {
            throw ModsDiscoveryError("The entry \(manifest.entry) is missing.")
        }
        guard contains(resolvedEntry, in: directory) else {
            throw ModsDiscoveryError("The entry \(manifest.entry) escapes the mods root.")
        }

        let entrySize = try fileSize(resolvedEntry)
        guard entrySize <= ModsABI.limit(.moduleBytes).maximum else {
            throw ModsDiscoveryError(
                "The entry is \(entrySize) bytes; the limit is \(ModsABI.limit(.moduleBytes).maximum).",
            )
        }

        let entryData = try data(at: resolvedEntry)
        guard entryData.count == entrySize else {
            throw ModsDiscoveryError("The entry \(manifest.entry) changed while it was being read.")
        }

        return ModsDiscoveredMod(
            manifest: manifest,
            directory: directory,
            entry: resolvedEntry,
            entrySize: entryData.count,
            entryFingerprint: String(Digest.hex(entryData).prefix(16)),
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
            throw ModsDiscoveryError(String(describing: error))
        }
    }

    private func isDirectory(_ url: URL) throws(ModsDiscoveryError) -> Bool {
        do {
            return try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        } catch {
            throw ModsDiscoveryError(String(describing: error))
        }
    }

    private func data(at url: URL) throws(ModsDiscoveryError) -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ModsDiscoveryError(String(describing: error))
        }
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func fileSize(_ url: URL) throws(ModsDiscoveryError) -> Int {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        } catch {
            throw ModsDiscoveryError(String(describing: error))
        }
        guard values.isRegularFile == true else {
            throw ModsDiscoveryError("\(url.lastPathComponent) is not a regular file.")
        }

        return values.fileSize ?? 0
    }

    private func contains(_ url: URL, in root: URL) -> Bool {
        guard let rootPath = canonicalPath(root), let urlPath = canonicalPath(url) else {
            return false
        }

        return urlPath == rootPath || urlPath.hasPrefix(rootPath + "/")
    }

    private func canonicalPath(_ url: URL) -> String? {
        guard let resolved = unsafe realpath(url.fileSystemPath, nil) else {
            return nil
        }

        defer { unsafe free(resolved) }
        return unsafe String(cString: resolved)
    }
}
