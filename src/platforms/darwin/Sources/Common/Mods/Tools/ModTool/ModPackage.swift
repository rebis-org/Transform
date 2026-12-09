import Foundation
import ModsABI
import Substrate

struct ModPackage: Sendable {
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

    func verified() throws(ModToolError) -> ModsPackage {
        do {
            return try ModsPackage.load(directory, reading: true) { Digest.hex($0) }
        } catch {
            throw Self.toolError(error)
        }
    }

    func install(into root: URL, verified: borrowing ModsPackage, force: Bool) throws(ModToolError) {
        let manifest = verified.manifest
        let destination = root.appending(path: manifest.id, directoryHint: .isDirectory)
        guard force || !Files.exists(destination) else {
            throw ModToolError.exists(
                "A mod named \(manifest.id) already exists at \(destination.path(percentEncoded: false)); pass --force to replace it.",
            )
        }

        try Files.create(root)
        let staging = root.appending(path: ".\(manifest.id).\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? Files.remove(staging) }
        try Files.create(staging)

        try Files.write(verified.manifestData, to: staging.appending(path: "mod.json", directoryHint: .notDirectory))
        let entryURL = staging.appending(path: manifest.entry, directoryHint: .notDirectory)
        guard let entryData = verified.entryData else {
            throw ModToolError.invalid("The entry \(manifest.entry) was not read.")
        }

        try Files.write(entryData, to: entryURL)

        if Files.exists(destination) {
            _ = try Files.replace(destination, with: staging)
        } else {
            try Files.move(staging, to: destination)
        }
    }

    private static func toolError(_ error: ModsPackageError) -> ModToolError {
        if let status = error.status {
            return .rejected(status)
        }
        return .invalid(error.message)
    }
}
