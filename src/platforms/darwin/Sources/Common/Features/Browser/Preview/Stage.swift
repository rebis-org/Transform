package import Foundation
import Backend
import Substrate

package enum EntryPreviewStage {
    private static var directory: URL {
        FileManager.default.temporaryDirectory
            .appending(path: "TransformPreview", directoryHint: .isDirectory)
    }

    package static func write(_ data: borrowing Data, fileExtension: String) throws -> URL {
        let directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        let url = directory.appending(path: "preview-\(UUID().uuidString)\(suffix)", directoryHint: .notDirectory)
        try data.write(to: url, options: .atomic)
        return url
    }

    package static func remove(_ url: URL?) {
        guard let url, contains(url) else { return }

        try? FileManager.default.removeItem(at: url)
    }

    private static func contains(_ url: URL) -> Bool {
        let root = directory.standardizedFileURL.fileSystemPath
        let target = url.standardizedFileURL.fileSystemPath
        return target.hasPrefix(root + "/")
    }
}

extension BrowserModel {
    public static var supportsEntryPreview: Bool {
        #if canImport(AppKit)
            true
        #else
            false
        #endif
    }

    public var canPreviewSelection: Bool {
        planForSelection() != nil
    }

    public func refreshPreview() {
        guard Self.supportsEntryPreview, state.isPreviewVisible else {
            discardPreview()
            return
        }

        registry.cancel(.preview)
        guard let plan = planForSelection() else {
            discardPreview()
            return
        }

        if let staged = stagedPreview {
            if staged.id == plan.entryID {
                BrowserTransition.setPreview(.ready(id: staged.id, url: staged.url), &state)
                return
            }
            EntryPreviewStage.remove(staged.url)
            stagedPreview = nil
        }

        guard let format = state.format else {
            discardPreview()
            return
        }

        BrowserTransition.setPreview(.loading, &state)
        registry.spawn(.preview, priority: .userInitiated) { [weak self] in
            await self?.stage(plan, format: format)
        }
    }

    func discardPreview(reason: EntryPreviewUnavailable? = nil) {
        registry.cancel(.preview)
        if let staged = stagedPreview {
            EntryPreviewStage.remove(staged.url)
            stagedPreview = nil
        }
        state.previewSurfaces.remove(.panel)
        BrowserTransition.setPreview(reason.map(EntryPreviewState.unavailable) ?? .hidden, &state)
    }

    func resetPreview() {
        discardPreview()
        previewArchiveImage = nil
    }

    private func planForSelection() -> EntryPreviewPlan? {
        guard let entry = state.selectedEntry,
              let index = state.allEntries.firstIndex(where: { $0.name == entry.path }),
              case let .success(plan) = EntryPreviewPlan.resolve(
                  entry: entry,
                  ordinal: UInt64(index),
                  isLink: state.allEntries[index].linkName != nil,
                  isEncrypted: state.allEntries[index].isEncrypted,
                  hasPassword: state.password != nil,
              )
        else { return nil }

        return plan
    }

    private func stage(_ plan: EntryPreviewPlan, format: Format) async {
        guard !Task.isCancelled, let archiveURL = state.archiveURL else { return }

        let password = state.password
        let execution = StdKitExecutionPreferences.shared
        let cachedImage = previewArchiveImage
        let outcome = await OwnedTask.value(priority: .userInitiated) {
            () -> Result<(url: URL, image: Data?), EntryPreviewUnavailable> in
            do {
                let source = try cachedImage ?? archiveURL.archiveInputData(execution: execution)
                let data = try StdKitClient().readEntry(
                    format,
                    source: source,
                    ordinal: plan.ordinal,
                    expectedSize: plan.expectedSize,
                    context: "preview entry",
                    encryption: password.map { StdKitEncryptionOptions(password: $0) },
                    execution: execution,
                )
                guard UInt64(data.count) <= EntryPreviewPlan.entryByteLimit else {
                    return .failure(.tooLarge)
                }

                return try .success((EntryPreviewStage.write(data, fileExtension: plan.pathExtension), cachedImage == nil ? source : nil))
            } catch {
                return .failure(.unreadable)
            }
        }

        if Task.isCancelled {
            if case let .success(finished) = outcome {
                EntryPreviewStage.remove(finished.url)
            }
            return
        }

        switch outcome {
        case let .success(finished):
            if let loaded = finished.image, UInt64(loaded.count) <= Self.previewImageCacheLimit {
                previewArchiveImage = loaded
            }
            stagedPreview = (plan.entryID, finished.url)
            BrowserTransition.setPreview(.ready(id: plan.entryID, url: finished.url), &state)

        case let .failure(reason):
            BrowserTransition.setPreview(.unavailable(reason), &state)
        }
    }

    private static let previewImageCacheLimit: UInt64 = 128 << 20
}
