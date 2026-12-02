import Backend
import FileProvider
import Foundation

private struct DomainHandle: @unchecked Sendable {
    let value: NSFileProviderDomain
}

@MainActor
final class Repository {
    private static let handouts = Handouts(
        directory: FileManager.default.temporaryDirectory
            .appending(path: "dev.rebis.transform.file-provider", directoryHint: .isDirectory),
        prefix: "fetch-",
        directoriesOnly: false,
    ) { TunablePreferences.shared.fileProviderTemporaryRetentionSeconds }

    nonisolated private let domain: DomainHandle
    private lazy var location = DomainLocation(domain: domain.value)
    private let reader = EntryReader()
    private var listing = Index()
    private var format: Format?
    private var cache = PayloadCache()
    private var firstLoadSettled = false
    private var firstLoadWaiters: [CheckedContinuation<Void, Never>] = []

    nonisolated init(domain: NSFileProviderDomain) {
        self.domain = DomainHandle(value: domain)
    }

    func invalidate() {
        listing = Index()
        format = nil
        cache.clear()
        location.reset()
        Self.handouts.sweep()
    }

    func applyPreferences() {
        cache.apply(limit: StdKitExecutionPreferences.providerMaxCachedArchiveSize)
    }

    func item(for identifier: NSFileProviderItemIdentifier) throws -> Item {
        guard let item = listing.item(for: identifier) else {
            throw NSError.fileProvider(.noSuchItem)
        }

        return item
    }

    func items(in containerIdentifier: NSFileProviderItemIdentifier) -> [NSFileProviderItem] {
        listing.items(in: containerIdentifier)
    }

    func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        progress: Progress,
    ) async throws -> (URL, NSFileProviderItem) {
        let item = try item(for: itemIdentifier)
        let temporaryURL = try await stagedHandout(for: item)
        progress.completedUnitCount = 1
        return (temporaryURL, item)
    }

    func entryData(for itemIdentifier: NSFileProviderItemIdentifier) async throws -> Data {
        guard format != nil else {
            throw NSError.fileProvider(.notAuthenticated)
        }

        return try await payload(for: item(for: itemIdentifier))
    }

    func thumbnailData(
        for identifier: NSFileProviderItemIdentifier,
        requestedSize _: CGSize,
    ) async throws -> Data? {
        let item = try item(for: identifier)
        guard Thumbnail.wants(item.contentType) else { return nil }

        return try await payload(for: item)
    }

    private func payload(for item: Item) async throws -> Data {
        let source = try await source(for: item)
        let reader = reader
        return try await Tasks.detached("fileExtension.fetch") { [reader, source] in
            try Logs.withSpan("fileExtension.fetch", category: .extensions) { _ in
                try reader(source, context: "extension-file-fetch")
            }
        }.value
    }

    private func stagedHandout(for item: Item) async throws -> URL {
        let source = try await source(for: item)
        let reader = reader
        let handouts = Self.handouts
        return try await Tasks.detached("fileExtension.fetch") { [reader, source, handouts] in
            let data = try Logs.withSpan("fileExtension.fetch", category: .extensions) { _ in
                try reader(source, context: "extension-file-fetch")
            }
            return try handouts.stage(data)
        }.value
    }

    private func source(for item: Item) async throws -> EntrySource {
        guard let format else {
            throw NSError.fileProvider(.notAuthenticated)
        }

        return try await EntrySource(
            format: format,
            data: archiveData(),
            ordinal: item.ordinal,
            expectedSize: item.documentSize?.uint64Value,
        )
    }

    private func archiveData() async throws -> Data {
        if let resident = cache.take() { return resident }
        guard let url = location.source else {
            throw NSError.fileProvider(.notAuthenticated)
        }

        let data = try await Tasks.detached("fileExtension.read") { [url] in
            try Logs.withSpan("fileExtension.read", category: .extensions) { _ in
                try Bookmarks.withScope(to: url) {
                    try ArchiveLoader.read(at: url, execution: StdKitExecutionPreferences.shared)
                }
            }
        }.value
        cache.store(data)
        return data
    }

    func loadArchive() async {
        defer { settleFirstLoad() }
        Self.handouts.sweep()
        guard let url = location.discover() else { return }

        do {
            let contents: ArchiveLoader.Contents? = try await Tasks.detached("fileExtension.load") { [url] in
                try Logs.withSpan("fileExtension.load", category: .extensions) { _ in
                    try Bookmarks.withScope(to: url) { try ArchiveLoader.load(at: url, execution: .shared) }
                }
            }.value
            guard let contents else { return }

            install(contents)
        } catch {
            Logs.emit(
                "fileExtension.list.failed",
                category: .extensions,
                level: .error,
                message: failure("list archive for File Provider"),
                error: error,
            )
        }
    }

    func waitForFirstLoad() async {
        if firstLoadSettled { return }

        await withCheckedContinuation { continuation in
            firstLoadWaiters.append(continuation)
        }
    }

    private func settleFirstLoad() {
        firstLoadSettled = true
        let waiters = firstLoadWaiters
        firstLoadWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func install(_ contents: ArchiveLoader.Contents) {
        format = contents.format
        cache.apply(limit: StdKitExecutionPreferences.providerMaxCachedArchiveSize)
        if let image = contents.image {
            cache.store(image)
        }
        listing = Index(entries: contents.entries)

        if listing.duplicateCount > 0 {
            Logs.emit(
                "fileExtension.duplicatesCollapsed",
                category: .extensions,
                level: .info,
                fields: ["duplicates": .integer(Int64(listing.duplicateCount))],
            )
        }
    }
}
