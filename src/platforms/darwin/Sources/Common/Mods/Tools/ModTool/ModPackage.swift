import Foundation
import ModsABI
import Substrate

struct ModPackage: Sendable {
    let directory: URL
    let manifest: ModsManifest
    let manifestData: Data

    init(directory: URL) throws(ModToolError) {
        let directory = directory.resolvingSymlinksInPath()
        let directoryValues = try Files.values(of: directory, keys: [.isDirectoryKey])
        guard directoryValues.isDirectory == true else {
            throw ModToolError.invalid("\(directory.fileSystemPath) is not a directory.")
        }

        let manifestURL = directory.appending(path: "mod.json", directoryHint: .notDirectory)
        let manifestValues = try Files.values(of: manifestURL, keys: [.fileSizeKey, .isRegularFileKey])
        guard manifestValues.isRegularFile == true else {
            throw ModToolError.invalid("\(manifestURL.fileSystemPath) is not a regular file.")
        }

        let manifestSize = manifestValues.fileSize ?? 0
        let manifestLimit = ModsABI.limit(.manifestBytes).maximum
        guard manifestSize <= manifestLimit else {
            throw ModToolError.invalid("The manifest is \(manifestSize) bytes; the limit is \(manifestLimit).")
        }

        let manifestData = try Files.read(manifestURL)
        guard manifestData.count == manifestSize else {
            throw ModToolError.invalid("The manifest changed while it was read.")
        }
        guard let tree = ModsCodec.parse(manifestData), let manifest = ModsManifest(tree) else {
            throw ModToolError.invalid("The manifest is not a valid mod.json.")
        }

        if let status = ModsValidator.status(of: manifest) {
            throw ModToolError.rejected(status)
        }

        guard directory.lastPathComponent == manifest.id else {
            throw ModToolError.invalid(
                "The directory \(directory.lastPathComponent) does not match the manifest id \(manifest.id).",
            )
        }

        let entryExtension = URL(filePath: manifest.entry, directoryHint: .notDirectory).pathExtension
        guard entryExtension == manifest.frontend.entryExtension else {
            throw ModToolError.invalid(
                "The entry \(manifest.entry) does not match the \(manifest.frontend.rawValue) frontend.",
            )
        }

        self.directory = directory
        self.manifest = manifest
        self.manifestData = manifestData
    }

    func entryData() throws(ModToolError) -> Data {
        let entryURL = directory.appending(path: manifest.entry, directoryHint: .notDirectory)
        let values = try Files.values(
            of: entryURL,
            keys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey],
        )
        guard values.isSymbolicLink != true else {
            throw ModToolError.invalid("The entry \(manifest.entry) is a symbolic link.")
        }
        guard values.isRegularFile == true else {
            throw ModToolError.invalid("The entry \(manifest.entry) is not a regular file.")
        }

        let resolved = entryURL.resolvingSymlinksInPath()
        let base = directory.resolvingSymlinksInPath()
        let resolvedPath = resolved.fileSystemPath
        let basePath = base.fileSystemPath
        guard resolvedPath == basePath || resolvedPath.hasPrefix(basePath + "/") else {
            throw ModToolError.invalid("The entry \(manifest.entry) escapes the mod directory.")
        }

        let entrySize = values.fileSize ?? 0
        let entryLimit = ModsABI.limit(.moduleBytes).maximum
        guard entrySize <= entryLimit else {
            throw ModToolError.invalid("The entry is \(entrySize) bytes; the limit is \(entryLimit).")
        }

        let data = try Files.read(resolved)
        guard data.count == entrySize else {
            throw ModToolError.invalid("The entry changed while it was read.")
        }

        if manifest.frontend == .wasm,
           let status = ModsWasmLimits.validate(data, limitBytes: ModsABI.limit(.linearMemoryBytes).maximum) {
            throw ModToolError.rejected(status)
        }
        return data
    }

    func install(into root: URL, entryData: consuming Data, force: Bool) throws(ModToolError) {
        let destination = root.appending(path: manifest.id, directoryHint: .isDirectory)
        guard force || !Files.exists(destination) else {
            throw ModToolError.exists(
                "A mod named \(manifest.id) already exists at \(destination.fileSystemPath); pass --force to replace it.",
            )
        }

        try Files.create(root)
        let staging = root.appending(path: ".\(manifest.id).\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? Files.remove(staging) }
        try Files.create(staging)

        try Files.write(manifestData, to: staging.appending(path: "mod.json", directoryHint: .notDirectory))
        let entryURL = staging.appending(path: manifest.entry, directoryHint: .notDirectory)
        try Files.write(entryData, to: entryURL)

        if Files.exists(destination) {
            _ = try Files.replace(destination, with: staging)
        } else {
            try Files.move(staging, to: destination)
        }
    }
}
