public import Backend
public import Foundation
import Macros
import Substrate
import UniformTypeIdentifiers

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

@Client
public struct BookmarkStoreClient: Sendable {
    public var storeBookmark: @Sendable (_ url: URL) -> Void
    public var storeBookmarks: @Sendable (_ request: ActionExtensionRequest) -> Void
}

extension BookmarkStoreClient {
    public static let liveValue = Self(
        storeBookmark: { Bookmarks.shared.store($0) },
        storeBookmarks: { Bookmarks.shared.storeBookmarks(from: $0) },
    )

    public static let testValue = Self(
        storeBookmark: { _ in },
        storeBookmarks: { _ in },
    )
}

private enum PanelDirectoryStore {
    private static let openKey = "panelDirectory.open"
    private static let saveKey = "panelDirectory.save"

    static func lastDirectory(for save: Bool) -> URL? {
        let key = save ? saveKey : openKey
        guard let path = UserDefaults.standard.string(forKey: key) else { return nil }

        let url = URL(filePath: path, directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: url.fileSystemPath) else { return nil }

        return url
    }

    static func record(_ url: URL, for save: Bool) {
        let key = save ? saveKey : openKey
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: key)
    }
}

#if canImport(AppKit)
    @MainActor
    public enum OpenPanelClientLive {
        public static func chooseImportSources() -> [URL] {
            chooseURLs(
                canChooseDirectories: true,
                message: LocalizationTable.string("panel.chooseImportSourcesMessage", locale: Language.uiLocale),
                prompt: LocalizationTable.string("sheet.choose", locale: Language.uiLocale),
                save: false,
            )
        }

        public static func chooseArchive() -> [URL] {
            chooseURLs(
                contentTypes: archiveContentTypes,
                canChooseDirectories: false,
                message: LocalizationTable.string("panel.chooseArchiveMessage", locale: Language.uiLocale),
                prompt: LocalizationTable.string("sheet.choose", locale: Language.uiLocale),
                save: false,
            )
        }

        public static func chooseFile() -> URL? {
            chooseURLs(
                canChooseDirectories: false,
                allowsMultipleSelection: false,
                message: LocalizationTable.string("checksum.chooseFile", locale: Language.uiLocale),
                prompt: LocalizationTable.string("sheet.choose", locale: Language.uiLocale),
                save: false,
            ).first
        }

        public static func chooseFolder() -> URL? {
            chooseURLs(
                canChooseFiles: false,
                canChooseDirectories: true,
                allowsMultipleSelection: false,
                message: LocalizationTable.string("panel.chooseFolderMessage", locale: Language.uiLocale),
                prompt: LocalizationTable.string("sheet.choose", locale: Language.uiLocale),
                save: true,
            ).first
        }

        private static let archiveContentTypes: [UTType] =
            (Format.allCases.map(\.preferredExtension) + ["gzip"])
                .compactMap { UTType(filenameExtension: $0) }

        private static func chooseURLs(
            contentTypes: [UTType] = [],
            canChooseFiles: Bool = true,
            canChooseDirectories: Bool,
            allowsMultipleSelection: Bool = true,
            message: String,
            prompt: String,
            save: Bool,
        ) -> [URL] {
            let panel = NSOpenPanel()
            panel.canChooseFiles = canChooseFiles
            panel.canChooseDirectories = canChooseDirectories
            panel.canCreateDirectories = canChooseDirectories
            panel.allowsMultipleSelection = allowsMultipleSelection
            panel.resolvesAliases = canChooseDirectories
            panel.message = message
            panel.prompt = prompt
            panel.directoryURL = PanelDirectoryStore.lastDirectory(for: save)
            panel.allowedContentTypes = contentTypes

            guard panel.runModal() == .OK, !panel.urls.isEmpty else {
                return []
            }

            if let url = panel.urls.first {
                PanelDirectoryStore.record(url, for: save)
            }
            return panel.urls
        }
    }

    @MainActor
    public enum SavePanelClientLive {
        public static func chooseDestination(
            suggestedName: String,
            pathExtension: String,
        ) -> URL? {
            let panel = NSSavePanel()
            let nameWithExtension: String = {
                guard !pathExtension.isEmpty else { return suggestedName }

                let suffix = ".\(pathExtension)"
                if suggestedName.lowercased().hasSuffix(suffix.lowercased()) {
                    return suggestedName
                }
                return "\(suggestedName)\(suffix)"
            }()
            panel.nameFieldStringValue = nameWithExtension
            panel.allowedContentTypes = []
            panel.canCreateDirectories = true
            panel.message = LocalizationTable.string("panel.chooseDestinationMessage", locale: Language.uiLocale)
            panel.prompt = LocalizationTable.string("panel.saveDestination", locale: Language.uiLocale)
            panel.directoryURL = PanelDirectoryStore.lastDirectory(for: true)

            guard panel.runModal() == .OK, let url = panel.url else {
                return nil
            }

            PanelDirectoryStore.record(url, for: true)

            if url.pathExtension.isEmpty, !pathExtension.isEmpty {
                return url.deletingLastPathComponent()
                    .appending(path: "\(url.lastPathComponent).\(pathExtension)", directoryHint: .notDirectory)
            }
            return url
        }
    }
#else
    @MainActor
    public enum OpenPanelClientLive {
        public static func chooseImportSources() -> [URL] { [] }

        public static func chooseArchive() -> [URL] { [] }

        public static func chooseFile() -> URL? { nil }

        public static func chooseFolder() -> URL? { nil }
    }

    @MainActor
    public enum SavePanelClientLive {
        public static func chooseDestination(
            suggestedName _: String,
            pathExtension _: String,
        ) -> URL? { nil }
    }
#endif

@Client
public struct WorkspaceClient: Sendable {
    public var revealInFinder: @MainActor @Sendable (_ urls: [URL]) -> Void
    public var openURL: @MainActor @Sendable (_ url: URL) -> Void
    public var moveToTrash: @Sendable (_ url: URL) async -> URL?
}

extension WorkspaceClient {
    public static let liveValue = Self(
        revealInFinder: { urls in
            #if canImport(AppKit)

                guard !urls.isEmpty else { return }

                NSWorkspace.shared.activateFileViewerSelecting(urls)
            #endif
        },
        openURL: { url in
            #if canImport(AppKit)
                NSWorkspace.shared.open(url)
            #else
                UIApplication.shared.open(url)
            #endif
        },
        moveToTrash: { url in
            #if canImport(AppKit)
                await withCheckedContinuation { continuation in
                    NSWorkspace.shared.recycle([url]) { _, error in
                        continuation.resume(returning: error == nil ? url : nil)
                    }
                }
            #else

                _ = url
                return nil
            #endif
        },
    )
}

@Client
public struct PanelClient: Sendable {
    public var chooseSources: @Sendable () async throws -> [URL]
    public var chooseArchive: @Sendable () async throws -> [URL]
    public var chooseFile: @Sendable () async throws -> URL?
    public var chooseDestination:
        @Sendable (_ suggestedName: String, _ extension: String) async throws -> URL?

    public var chooseFolder: @Sendable () async throws -> URL?
}

extension PanelClient {
    public static let liveValue = Self(
        chooseSources: {
            await MainActor.run {
                OpenPanelClientLive.chooseImportSources()
            }
        },
        chooseArchive: {
            await MainActor.run {
                OpenPanelClientLive.chooseArchive()
            }
        },
        chooseFile: {
            await MainActor.run {
                OpenPanelClientLive.chooseFile()
            }
        },
        chooseDestination: { suggestedName, pathExtension in
            await MainActor.run {
                SavePanelClientLive.chooseDestination(
                    suggestedName: suggestedName,
                    pathExtension: pathExtension,
                )
            }
        },
        chooseFolder: {
            await MainActor.run {
                OpenPanelClientLive.chooseFolder()
            }
        },
    )
}

extension PanelClient {
    public static let testValue = Self(
        chooseSources: { [] },
        chooseArchive: { [] },
        chooseFile: { nil },
        chooseDestination: { _, _ in nil },
        chooseFolder: { nil },
    )
}

@Client
public struct BookmarkGrantsClient: Sendable {
    public var grants: @Sendable () -> [Grant]
    public var remove: @Sendable (_ grant: Grant) -> Void
}

extension BookmarkGrantsClient {
    public static let liveValue = Self(
        grants: { Bookmarks.shared.grants() },
        remove: { Bookmarks.shared.remove($0) },
    )
}

@Client
public struct UUIDClient: Sendable {
    public var generate: @Sendable () -> UUID = { UUID() }
}

extension UUIDClient {
    public static let liveValue = Self()

    public static var testValue: Self {
        let counter = Locked<UInt64>(0)
        return Self {
            let value = counter.withLock { current -> UInt64 in
                current += 1
                return current
            }
            return UUID(uuid: (
                0, 0, 0, 0, 0, 0, 0, 0,
                UInt8((value >> 40) & 0xFF),
                UInt8((value >> 32) & 0xFF),
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
                0, 0,
            ))
        }
    }
}
