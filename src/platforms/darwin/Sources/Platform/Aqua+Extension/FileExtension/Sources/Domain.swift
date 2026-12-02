import Backend
import FileProvider
import Foundation

extension NSError {
    static func fileProvider(_ code: NSFileProviderError.Code) -> NSError {
        NSError(domain: NSFileProviderErrorDomain, code: code.rawValue)
    }
}

@MainActor
final class DomainLocation {
    private let domain: NSFileProviderDomain
    private let suite: UserDefaults?
    private var url: URL?
    private var scopedURL: URL?

    init(domain: NSFileProviderDomain) {
        self.domain = domain
        suite = (Bundle.main.object(forInfoDictionaryKey: "ActionExtensionAppGroupIdentifier") as? String)
            .flatMap { $0.isEmpty ? nil : UserDefaults(suiteName: $0) }
    }

    var source: URL? {
        scopedURL ?? url
    }

    func reset() {
        url = nil
        scopedURL = nil
    }

    func discover() -> URL? {
        guard let record = ArchiveDomainRecord(domain: domain, suite: suite) else { return nil }

        url = record.path.url
        if let bookmark = record.bookmark,
           let resolved = ArchiveDomainRecord.resolve(bookmark) {
            if resolved.isStale, let refreshed = Bookmarks.refreshedBookmarkData(for: resolved.url) {
                record.refresh(refreshed, for: domain, suite: suite)
            }
            scopedURL = resolved.url
        }
        return source
    }
}
