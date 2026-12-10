public import Foundation
public import Shared
import Backend
import Macros

#if canImport(AppKit)
    import AppKit
#endif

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
