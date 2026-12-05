public import Foundation
import Macros
import Substrate

public enum ActionRequest: String, Codable, Sendable {
    case open = "open"
    case decompress = "decompress"
    case unarchive = "unarchive"
    case compress = "compress"
    case archive = "archive"
}

@MemberwiseEquatable
public struct ActionExtensionRequest: Codable, Equatable, Sendable {
    public static let currentVersion = 2

    public let version: Int
    public let action: ActionRequest

    public let paths: [Path]

    public let destinationPath: Path?
    public let sourceBookmarks: [Data]
    public let destinationBookmark: Data?

    @EqualityExcluded public let createdAt: Date?

    public init(
        action: ActionRequest,
        fileURLs: [URL],
        destination: URL? = nil,
        createBookmarks: Bool = true,
    ) {
        version = Self.currentVersion
        self.action = action
        paths = fileURLs.map { Path(string: $0.path) }
        destinationPath = destination.map { Path(string: $0.path) }
        createdAt = Date()
        if createBookmarks {
            let bookmarks = fileURLs.map { Self.makeBookmark(for: $0) }.compactMap(\.self)

            sourceBookmarks = bookmarks.count == fileURLs.count ? bookmarks : []
            destinationBookmark = destination.flatMap { Self.makeBookmark(for: $0) }
        } else {
            sourceBookmarks = []
            destinationBookmark = nil
        }
    }

    private static func makeBookmark(for url: URL) -> Data? {
        do {
            return try url.bookmarkData(options: URL.BookmarkCreationOptions.securityScopedBookmarkOptions)
        } catch {
            Logs.emit(
                "sandbox.bookmark.storeFailed",
                category: .sandbox,
                level: .error,
                message: failure("store bookmark", mask(url.fileSystemPath)),
                fields: ["target": .text(mask(url.fileSystemPath))],
                error: error,
            )
            return nil
        }
    }

    public var resolvedSourceURLs: [URL] {
        guard !sourceBookmarks.isEmpty, sourceBookmarks.count == paths.count else {
            return paths.map(\.url)
        }

        return zip(paths, sourceBookmarks).map { path, bookmark in
            Self.resolveBookmark(bookmark)?.url ?? path.url
        }
    }

    public var resolvedDestinationURL: URL? {
        if let destinationBookmark, let resolved = Self.resolveBookmark(destinationBookmark) {
            return resolved.url
        }
        return destinationPath?.url
    }

    fileprivate static func resolveBookmark(_ data: Data) -> (url: URL, data: Data)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: URL.BookmarkResolutionOptions.securityScopedResolutionOptions,
            bookmarkDataIsStale: &isStale,
        ) else { return nil }
        guard isStale, let refreshed = Bookmarks.refreshedBookmarkData(for: url) else { return (url, data) }

        Bookmarks.shared.store(refreshed, for: url)
        return (url, refreshed)
    }
}

extension Bookmarks {
    public func storeBookmarks(from request: ActionExtensionRequest) {
        for bookmark in request.sourceBookmarks {
            guard let resolved = ActionExtensionRequest.resolveBookmark(bookmark) else { continue }

            store(resolved.data, for: resolved.url)
        }
        if let bookmark = request.destinationBookmark,
           let resolved = ActionExtensionRequest.resolveBookmark(bookmark) {
            store(resolved.data, for: resolved.url)
        }
    }
}
