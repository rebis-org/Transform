public import Foundation
import Macros

@MemberwiseInit(access: "public")
public struct ModsPackageError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let message: String
    public var status: ModsStatus?

    public var description: String { message }

    public var errorDescription: String? { message }
}

public typealias ModsFingerprint = @Sendable (Data) -> String

@MemberwiseInit
public struct ModsManifestFile: Sendable, Equatable {
    public let manifest: ModsManifest
    public let data: Data
    public let directory: URL
}

@MemberwiseInit(access: "public")
public struct ModsPackage: Sendable, Equatable {
    public var manifest: ModsManifest
    public var directory: URL
    public var entry: URL
    public var entrySize: Int
    public var entryFingerprint: String
    public var manifestData: Data = .init()
    public var entryData: Data?

    public static func manifest(in directory: URL) throws(ModsPackageError) -> ModsManifestFile {
        let directory = directory.resolvingSymlinksInPath()
        guard isDirectory(directory) else {
            throw ModsPackageError(message: "\(directory.lastPathComponent) is not a directory.")
        }

        let manifestURL = directory.appending(path: "mod.json", directoryHint: .notDirectory)
        let manifestValues = try values(of: manifestURL, keys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard manifestValues.isSymbolicLink != true else {
            throw ModsPackageError(message: "The manifest is a symbolic link.")
        }
        guard manifestValues.isRegularFile == true else {
            throw ModsPackageError(message: "The mod \(directory.lastPathComponent) has no regular mod.json.")
        }

        let manifestLimit = ModsABI.limit(.manifestBytes).maximum
        let manifestSize = manifestValues.fileSize ?? 0
        guard manifestSize <= manifestLimit else {
            throw ModsPackageError(message: "The manifest is \(manifestSize) bytes; the limit is \(manifestLimit).")
        }

        let manifestData = try read(manifestURL)
        guard manifestData.count == manifestSize else {
            throw ModsPackageError(message: "The manifest changed while it was read.")
        }
        guard let tree = ModsCodec.parse(manifestData), let manifest = ModsManifest(tree) else {
            throw ModsPackageError(message: "The manifest is not a valid mod.json.")
        }

        if let status = ModsValidator.status(of: manifest) {
            throw ModsPackageError(message: "The manifest is invalid: \(status.rawValue)", status: status)
        }
        guard directory.lastPathComponent == manifest.id else {
            throw ModsPackageError(message:
                "The directory \(directory.lastPathComponent) does not match the manifest id \(manifest.id).",
            )
        }

        return ModsManifestFile(manifest: manifest, data: manifestData, directory: directory)
    }

    public static func load(
        _ directory: URL,
        reading: Bool = false,
        fingerprint: ModsFingerprint,
    ) throws(ModsPackageError) -> Self {
        let file = try manifest(in: directory)
        let directory = file.directory
        let manifest = file.manifest
        let manifestData = file.data

        let entryURL = directory.appending(path: manifest.entry, directoryHint: .notDirectory)
        guard entryURL.pathExtension == manifest.frontend.entryExtension else {
            throw ModsPackageError(message: "The entry \(manifest.entry) does not match the declared frontend.")
        }

        let entryValues = try values(of: entryURL, keys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard entryValues.isSymbolicLink != true else {
            throw ModsPackageError(message: "The entry \(manifest.entry) is a symbolic link.")
        }
        guard entryValues.isRegularFile == true else {
            throw ModsPackageError(message: "The entry \(manifest.entry) is missing or is not a regular file.")
        }

        let resolvedEntry = entryURL.resolvingSymlinksInPath()
        guard contained(resolvedEntry, in: directory) else {
            throw ModsPackageError(message: "The entry \(manifest.entry) escapes the mods root.")
        }

        let entryLimit = ModsABI.limit(manifest.frontend.entryLimit).maximum
        let entrySize = entryValues.fileSize ?? 0
        guard entrySize <= entryLimit else {
            throw ModsPackageError(message: "The entry is \(entrySize) bytes; the limit is \(entryLimit).")
        }

        let entryData = try read(resolvedEntry)
        guard entryData.count == entrySize else {
            throw ModsPackageError(message: "The entry \(manifest.entry) changed while it was being read.")
        }

        if manifest.frontend == .wasm,
           let status = ModsWasmLimits.validate(entryData, limitBytes: ModsABI.limit(.linearMemoryBytes).maximum) {
            throw ModsPackageError(message: "The WebAssembly module is invalid: \(status.rawValue)")
        }

        return Self(
            manifest: manifest,
            directory: directory,
            entry: resolvedEntry,
            entrySize: entrySize,
            entryFingerprint: fingerprint(entryData),
            manifestData: manifestData,
            entryData: reading ? entryData : nil,
        )
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func values(
        of url: URL,
        keys: Set<URLResourceKey>,
    ) throws(ModsPackageError) -> URLResourceValues {
        do {
            return try url.resourceValues(forKeys: keys)
        } catch {
            throw ModsPackageError(message: "\(url.lastPathComponent) could not be read: \(error.localizedDescription)")
        }
    }

    private static func read(_ url: URL) throws(ModsPackageError) -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ModsPackageError(message: "\(url.lastPathComponent) could not be read: \(error.localizedDescription)")
        }
    }

    private static func contained(_ url: URL, in root: URL) -> Bool {
        let path = normalized(url)
        let rootPath = normalized(root)
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private static func normalized(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
