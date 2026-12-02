public import Backend
public import Foundation
public import Shared
import Macros

#if canImport(AppKit)
    import AppKit
#endif

@MemberwiseInit
@MemberwiseEquatable
public struct VolumeCapacity: Equatable, Sendable {
    public var total: Measurement<UnitInformationStorage>?
    public var available: Measurement<UnitInformationStorage>?
}

@Client
public struct FolderAccessClient: Sendable {
    public var ensureAccess: @Sendable (_ directory: URL) async -> Bool = { _ in true }
    public var isWritable: @Sendable (_ directory: URL) -> Bool = WriteScope.isWritable
}

extension FolderAccessClient {
    public static let liveValue = Self(
        ensureAccess: { directory in
            if Bookmarks.shared.resolve(covering: directory) != nil {
                return true
            }
            #if canImport(AppKit)
                return await promptForFolderAccess(seed: directory)
            #else
                return promptForFolderAccess(seed: directory)
            #endif
        },
        isWritable: WriteScope.isWritable,
    )
}

extension FolderAccessClient {
    public static let testValue = Self(
        ensureAccess: { _ in true },
        isWritable: { _ in true },
    )
}

extension FolderAccessClient {
    public static let failingValue = Self(
        ensureAccess: { _ in false },
        isWritable: { _ in false },
    )
}

#if canImport(AppKit)
    @MainActor
    private func promptForFolderAccess(seed: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = false
            panel.directoryURL = seed
            panel.prompt = #localized("operations.grantAccess")
            panel.message = #localized("operations.grantAccessMessage", seed.lastPathComponent)
            panel.begin { response in
                if response == .OK, let url = panel.url {
                    Bookmarks.shared.store(url)
                    continuation.resume(returning: true)
                } else {
                    continuation.resume(returning: false)
                }
            }
        }
    }
#else
    private func promptForFolderAccess(seed: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: seed.path)
    }
#endif

@Client
public struct VolumeCapacityClient: Sendable {
    public var capacity: @Sendable (_ url: URL) -> VolumeCapacity = { _ in VolumeCapacity() }
}

extension VolumeCapacityClient {
    public static let liveValue = Self { url in
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return VolumeCapacity()
        }

        return VolumeCapacity(
            total: values.volumeTotalCapacity.map { Measurement(value: Double($0), unit: .bytes) },
            available: values.volumeAvailableCapacity.map { Measurement(value: Double($0), unit: .bytes) },
        )
    }
}

extension VolumeCapacityClient {
    public static let failingValue = Self { _ in VolumeCapacity() }
}

@Client
public struct ArchiveProbe: Sendable {
    public var probe: @Sendable (_ format: Format, _ url: URL, _ rules: [Exclusions.Rule]) -> ArchiveEncryption?
}

extension ArchiveProbe {
    public static let unknown = Self { _, _, _ in nil }

    public static func live(_ backend: ArchiveBackendClient) -> Self {
        Self { format, url, rules in
            classify(format: format, rules: rules) { password in
                try backend.listArchive(format, url, password)
            }
        }
    }

    static func classify(
        format: Format,
        rules: [Exclusions.Rule],
        list: (_ password: String?) throws -> [StdKitListedEntry],
    ) -> ArchiveEncryption? {
        do {
            return try answer(for: format, entries: list(nil), rules: rules)
        } catch let error as StdKitError {
            guard error.code == .unsupportedOperation,
                  headerHidesEntries(format: format, list: list)
            else { return nil }

            return .encrypted(readableEntries: false)
        } catch {
            return nil
        }
    }

    private static func answer(
        for format: Format,
        entries: [StdKitListedEntry],
        rules: [Exclusions.Rule],
    ) -> ArchiveEncryption? {
        let evaluator = Exclusions.evaluator(for: rules)
        let considered = entries.filter {
            $0.kind != .directory && !evaluator.isExcluded(path: $0.name)
        }
        if considered.contains(where: \.isEncrypted) {
            return .encrypted(readableEntries: considered.contains { !$0.isEncrypted })
        }
        return format.listingReportsEntryEncryption ? .clear : nil
    }

    private static func headerHidesEntries(
        format: Format,
        list: (_ password: String?) throws -> [StdKitListedEntry],
    ) -> Bool {
        guard format == .sevenZip else { return false }

        do {
            _ = try list(unacceptableCredential)
            return false
        } catch let error as StdKitError {
            return error.code == .wrongPassword
        } catch {
            return false
        }
    }

    private static let unacceptableCredential = "__transform-probe__"
}
