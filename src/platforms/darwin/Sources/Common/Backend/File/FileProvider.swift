public import Foundation
package import FileProvider
import Macros
import Substrate

@MemberwiseInit(access: "package")
package struct ArchiveDomainRecord: Sendable {
    package let path: Path
    package let bookmark: Data?

    private static let urlKeyPrefix = "extension-file.archive-url."
    private static let bookmarkKeyPrefix = "extension-file.archive-bookmark."
    private static let userInfoURLKey = "archiveURL"
    private static let userInfoBookmarkKey = "archiveBookmark"

    package init?(identifier: String, userInfo: [AnyHashable: Any]?, suite: UserDefaults?) {
        let storedURL = suite?.string(forKey: Self.urlKeyPrefix + identifier)
        let storedBookmark = suite?.data(forKey: Self.bookmarkKeyPrefix + identifier)

        #if os(macOS)

            if #available(macOS 15.0, *),
               let userInfo,
               let raw = userInfo[Self.userInfoURLKey] as? String,
               let path = Path(raw) {
                self.path = path
                bookmark = (userInfo[Self.userInfoBookmarkKey] as? Data) ?? storedBookmark
                return
            }
        #endif
        guard let storedURL, let path = Path(storedURL) else { return nil }

        self.path = path
        bookmark = storedBookmark
    }

    @MainActor
    package init?(domain: NSFileProviderDomain, suite: UserDefaults?) {
        Self.promoteDefaults(to: domain, suite: suite)
        self.init(
            identifier: domain.identifier.rawValue,
            userInfo: Self.userInfo(of: domain),
            suite: suite,
        )
    }

    @MainActor
    package static func promoteDefaults(to domain: NSFileProviderDomain, suite: UserDefaults?) {
        #if os(macOS)
            guard #available(macOS 15.0, *), let suite else { return }

            let identifier = domain.identifier.rawValue
            var info = domain.userInfo ?? [:]
            var changed = false
            if info[Self.userInfoURLKey] == nil,
               let storedURL = suite.string(forKey: Self.urlKeyPrefix + identifier) {
                info[Self.userInfoURLKey] = storedURL
                changed = true
            }
            if info[Self.userInfoBookmarkKey] == nil,
               let storedBookmark = suite.data(forKey: Self.bookmarkKeyPrefix + identifier) {
                info[Self.userInfoBookmarkKey] = storedBookmark
                changed = true
            }
            guard info[Self.userInfoURLKey] != nil || info[Self.userInfoBookmarkKey] != nil else { return }

            if changed {
                domain.userInfo = info
            }
            suite.removeObject(forKey: Self.urlKeyPrefix + identifier)
            suite.removeObject(forKey: Self.bookmarkKeyPrefix + identifier)
        #endif
    }

    package static func userInfo(of domain: NSFileProviderDomain) -> [AnyHashable: Any]? {
        #if os(macOS)
            if #available(macOS 15.0, *) {
                return domain.userInfo
            }
        #endif
        return nil
    }

    @MainActor
    package func write(to domain: NSFileProviderDomain, suite: UserDefaults?) {
        #if os(macOS)

            if #available(macOS 15.0, *) {
                var info = domain.userInfo ?? [:]
                info[Self.userInfoURLKey] = path.string
                if let bookmark {
                    info[Self.userInfoBookmarkKey] = bookmark
                }
                domain.userInfo = info
                return
            }
        #endif
        let identifier = domain.identifier.rawValue
        suite?.set(path.string, forKey: Self.urlKeyPrefix + identifier)
        if let bookmark {
            suite?.set(bookmark, forKey: Self.bookmarkKeyPrefix + identifier)
        }
    }

    @MainActor
    package func refresh(_ bookmark: Data, for domain: NSFileProviderDomain, suite: UserDefaults?) {
        #if os(macOS)

            if #available(macOS 15.0, *) {
                domain.userInfo?[Self.userInfoBookmarkKey] = bookmark
                return
            }
        #endif
        suite?.set(bookmark, forKey: Self.bookmarkKeyPrefix + domain.identifier.rawValue)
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

    private let appGroupIdentifier: String?

    private init() {
        appGroupIdentifier = Bundle.main.object(
            forInfoDictionaryKey: "ActionExtensionAppGroupIdentifier",
        ) as? String
    }

    static func identifier(for url: URL) -> String {
        "\(url.lastPathComponent)-\(UUID().uuidString)"
    }

    public func addDomain(for url: URL) async throws {
        guard url.isFileURL else {
            throw FileProviderDomainError.fileURLExpected
        }
        guard let appGroupIdentifier, !appGroupIdentifier.isEmpty else {
            throw FileProviderDomainError.missingAppGroup
        }
        guard FileManager.default.containerURL(
                  forSecurityApplicationGroupIdentifier: appGroupIdentifier,
              ) != nil,
              let suite = UserDefaults(suiteName: appGroupIdentifier)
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
                        ArchiveDomainRecord(
                            identifier: domain.identifier.rawValue,
                            userInfo: ArchiveDomainRecord.userInfo(of: domain),
                            suite: suite,
                        )?.path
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
