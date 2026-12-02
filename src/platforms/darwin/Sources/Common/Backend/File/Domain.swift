public import Foundation
package import FileProvider
import Macros
import Substrate

private struct Slots {
    static let url = Self("archiveURL", "extension-file.archive-url")
    static let bookmark = Self("archiveBookmark", "extension-file.archive-bookmark")

    let userInfo: String
    let suitePrefix: String

    private init(_ userInfo: String, _ suitePrefix: String) {
        self.userInfo = userInfo
        self.suitePrefix = suitePrefix
    }

    func suiteKey(for identifier: String) -> String {
        suitePrefix + "." + identifier
    }
}

private struct ArchiveDomainStorage {
    let domain: NSFileProviderDomain
    let suite: UserDefaults?

    var identifier: String { domain.identifier.rawValue }

    private var userInfo: [AnyHashable: Any]? {
        #if os(macOS)
            if #available(macOS 15.0, *) {
                return domain.userInfo
            }
        #endif
        return nil
    }

    func read() -> ArchiveDomainRecord? {
        if let raw = userInfo?[Slots.url.userInfo] as? String, let path = Path(raw) {
            return ArchiveDomainRecord(
                path: path,
                bookmark: (userInfo?[Slots.bookmark.userInfo] as? Data)
                    ?? suite?.data(forKey: Slots.bookmark.suiteKey(for: identifier)),
            )
        }
        guard let raw = suite?.string(forKey: Slots.url.suiteKey(for: identifier)),
              let path = Path(raw)
        else { return nil }

        return ArchiveDomainRecord(
            path: path,
            bookmark: suite?.data(forKey: Slots.bookmark.suiteKey(for: identifier)),
        )
    }

    @MainActor
    func write(_ record: ArchiveDomainRecord) {
        #if os(macOS)
            if #available(macOS 15.0, *) {
                var info = domain.userInfo ?? [:]
                info[Slots.url.userInfo] = record.path.string
                if let bookmark = record.bookmark {
                    info[Slots.bookmark.userInfo] = bookmark
                }
                domain.userInfo = info
                return
            }
        #endif
        suite?.set(record.path.string, forKey: Slots.url.suiteKey(for: identifier))
        if let bookmark = record.bookmark {
            suite?.set(bookmark, forKey: Slots.bookmark.suiteKey(for: identifier))
        }
    }

    @MainActor
    func refresh(_ bookmark: Data) {
        #if os(macOS)
            if #available(macOS 15.0, *) {
                domain.userInfo?[Slots.bookmark.userInfo] = bookmark
                return
            }
        #endif
        suite?.set(bookmark, forKey: Slots.bookmark.suiteKey(for: identifier))
    }

    @MainActor
    func promote() {
        #if os(macOS)
            guard #available(macOS 15.0, *), let suite else { return }

            let storedPath = suite.string(forKey: Slots.url.suiteKey(for: identifier))
            let storedBookmark = suite.data(forKey: Slots.bookmark.suiteKey(for: identifier))
            var info = domain.userInfo ?? [:]
            var changed = false
            if info[Slots.url.userInfo] == nil, let storedPath {
                info[Slots.url.userInfo] = storedPath
                changed = true
            }
            if info[Slots.bookmark.userInfo] == nil, let storedBookmark {
                info[Slots.bookmark.userInfo] = storedBookmark
                changed = true
            }
            guard info[Slots.url.userInfo] != nil || info[Slots.bookmark.userInfo] != nil else { return }

            if changed {
                domain.userInfo = info
            }
            suite.removeObject(forKey: Slots.url.suiteKey(for: identifier))
            suite.removeObject(forKey: Slots.bookmark.suiteKey(for: identifier))
        #endif
    }
}

@MemberwiseInit(access: "package")
package struct ArchiveDomainRecord: Sendable {
    package let path: Path
    package let bookmark: Data?

    @MainActor
    package init?(domain: NSFileProviderDomain, suite: UserDefaults?) {
        let storage = ArchiveDomainStorage(domain: domain, suite: suite)
        storage.promote()
        guard let record = storage.read() else { return nil }

        self = record
    }

    @MainActor
    package func write(to domain: NSFileProviderDomain, suite: UserDefaults?) {
        ArchiveDomainStorage(domain: domain, suite: suite).write(self)
    }

    @MainActor
    package func refresh(_ bookmark: Data, for domain: NSFileProviderDomain, suite: UserDefaults?) {
        ArchiveDomainStorage(domain: domain, suite: suite).refresh(bookmark)
    }

    package static func resolve(_ data: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: URL.BookmarkResolutionOptions.securityScopedResolutionOptions,
            bookmarkDataIsStale: &isStale,
        ) else { return nil }

        return (url, isStale)
    }
}

@MainActor
public final class FileProviderDomainRegistry {
    public static let shared = FileProviderDomainRegistry()

    private init() {}

    static func identifier(for url: URL) -> String {
        "\(url.lastPathComponent)-\(UUID().uuidString)"
    }

    public func addDomain(for url: URL) async throws {
        guard url.isFileURL else {
            throw FileProviderDomainError.fileURLExpected
        }
        guard let appGroupIdentifier = Transport.appGroupIdentifier, !appGroupIdentifier.isEmpty else {
            throw FileProviderDomainError.missingAppGroup
        }
        guard FileManager.default.containerURL(
                  forSecurityApplicationGroupIdentifier: appGroupIdentifier,
              ) != nil,
              let suite = Transport.sharedDefaults
        else {
            throw FileProviderDomainError.unresolvedAppGroup
        }

        let path = Path(string: url.fileSystemPath)
        if await registeredArchivePaths(appGroupIdentifier: appGroupIdentifier).contains(path) {
            return
        }

        let bookmarkData = try url.bookmarkData(
            options: URL.BookmarkCreationOptions.securityScopedBookmarkOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil,
        )
        let record = ArchiveDomainRecord(path: path, bookmark: bookmarkData)

        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: Self.identifier(for: url)),
            displayName: url.lastPathComponent,
        )
        record.write(to: domain, suite: suite)
        try await NSFileProviderManager.add(domain)
    }

    private func registeredArchivePaths(appGroupIdentifier: String) async -> [Path] {
        await withCheckedContinuation { continuation in
            NSFileProviderManager.getDomainsWithCompletionHandler { domains, _ in
                let suite = UserDefaults(suiteName: appGroupIdentifier)
                continuation.resume(
                    returning: domains.compactMap { domain in
                        ArchiveDomainStorage(domain: domain, suite: suite).read()?.path
                    },
                )
            }
        }
    }
}

public enum FileProviderDomainError: Error, DescribedError, ErrorChain {
    case fileURLExpected
    case missingAppGroup
    case unresolvedAppGroup
}
