public import Foundation
import Macros
import Substrate

#if canImport(Security)
    import Security
#endif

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

public enum TransportError: Error, DescribedError, ErrorChain, Sendable {
    case launchURLInvalid
    case missingPayload
    case invalidPayload
    case transportUnavailable
}

public enum Transport {
    private static let defaultURLScheme = "dev.rebis.transform"
    private static let urlSchemeInfoKey = "ActionExtensionURLScheme"
    fileprivate static let appGroupIdentifierInfoKey = "ActionExtensionAppGroupIdentifier"
    private static let applicationGroupsEntitlementKey = "com.apple.security.application-groups"
    fileprivate static let launchHost = "command"
    fileprivate static let requestQueryItemName = "request"

    public static var urlScheme: String {
        cachedURLScheme
    }

    public static var sharedDefaults: UserDefaults? { unsafe cachedSharedDefaults }

    static var appGroupIdentifier: String? {
        cachedAppGroupIdentifier
    }

    fileprivate static var logFields: Fields {
        ["bundle": .text(bundleIdentifier), "appGroup": .text(appGroupIdentifier ?? "<missing>")]
    }

    public static func canHandle(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased()
        else {
            return false
        }

        return scheme == urlScheme && host == launchHost
    }

    public static func launchURL(for request: ActionExtensionRequest) throws -> URL {
        let handoff = try Handoff.make()
        handoff.purge(now: Date())
        let requestIdentifier = try handoff.stage(request)
        guard let launchURL = LaunchURL.make(requestIdentifier: requestIdentifier) else {
            throw TransportError.launchURLInvalid
        }

        log("ipc.request.staged", action: request.action)
        return launchURL
    }

    public static func consumeRequest(from launchURL: URL) throws -> ActionExtensionRequest {
        guard let requestIdentifier = LaunchURL.identifier(from: launchURL) else {
            throw TransportError.launchURLInvalid
        }

        let request = try Handoff.make().consume(requestIdentifier)
        log("ipc.request.consumed", action: request.action)
        return request
    }

    public static func discardRequest(for launchURL: URL) {
        guard let requestIdentifier = LaunchURL.identifier(from: launchURL) else { return }

        channel?.discard(requestIdentifier)
    }

    public static func purgeStaleRequests(now: Date = Date()) {
        channel?.purge(now: now)
    }

    public static func recordHandoffFailure(_ error: any Error) {
        channel?.recordFailure(error)
    }

    public static func takeHandoffFailure() -> String? {
        channel?.takeFailure()
    }

    fileprivate static func unavailable(_ reason: String) -> TransportError {
        Logs.emit(
            "ipc.unavailable",
            category: .ipc,
            level: .debug,
            fields: logFields.merging(["reason": .text(reason)]) { _, new in new },
        )
        return .transportUnavailable
    }

    fileprivate static func hasRuntimeAppGroupEntitlement(_ appGroupIdentifier: String) -> Bool {
        #if os(macOS)
            guard let task = SecTaskCreateFromSelf(nil),
                  let entitlementsValue = SecTaskCopyValueForEntitlement(
                      task,
                      applicationGroupsEntitlementKey as CFString,
                      nil,
                  ) as? [Any]
            else {
                return false
            }

            return entitlementsValue
                .compactMap { $0 as? String }
                .contains(appGroupIdentifier)
        #else

            return true
        #endif
    }

    private static var channel: Handoff? { try? Handoff.make() }

    private static func log(_ event: String, action: ActionRequest) {
        Logs.emit(
            event,
            category: .ipc,
            level: .debug,
            fields: logFields.merging(["action": .text(action.rawValue)]) { _, new in new },
        )
    }

    private static func infoString(forKey key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "<unknown>"
    }

    fileprivate static let cachedURLScheme = infoString(forKey: urlSchemeInfoKey) ?? defaultURLScheme
    fileprivate static let cachedAppGroupIdentifier = infoString(forKey: appGroupIdentifierInfoKey)

    nonisolated(unsafe) fileprivate static let cachedSharedDefaults = appGroupIdentifier.flatMap { UserDefaults(suiteName: $0) }
}

private enum LaunchURL {
    static func make(requestIdentifier: String) -> URL? {
        var components = URLComponents()
        components.scheme = Transport.urlScheme
        components.host = Transport.launchHost
        components.queryItems = [URLQueryItem(name: Transport.requestQueryItemName, value: requestIdentifier)]

        return components.url
    }

    static func identifier(from url: URL) -> String? {
        guard Transport.canHandle(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            return nil
        }

        return components.queryItems?.first { $0.name == Transport.requestQueryItemName }?.value
    }
}

private struct Handoff {
    static let requestKeyPrefix = "ipc.request."
    private static let failureKey = "ipc.handoff.failure"
    private static let staleRequestLifetime: TimeInterval = 24 * 60 * 60
    private static let minimumCleanupAge: TimeInterval = 60

    let defaults: UserDefaults

    static func make() throws -> Self {
        #if DEBUG

            if let suite = ProcessInfo.processInfo.environment["TRANSFORM_QUICK_ACTION_REQUEST_SUITE"],
               let defaults = UserDefaults(suiteName: suite) {
                return Self(defaults: defaults)
            }
        #endif

        guard let appGroupIdentifier = Transport.appGroupIdentifier else {
            throw Transport.unavailable(
                "missing app group identifier infoKey=\(Transport.appGroupIdentifierInfoKey)",
            )
        }
        guard Transport.hasRuntimeAppGroupEntitlement(appGroupIdentifier) else {
            throw Transport.unavailable("missing runtime app group entitlement appGroup=\(appGroupIdentifier)")
        }
        guard let defaults = Transport.sharedDefaults else {
            throw Transport.unavailable("unresolved app group suite appGroup=\(appGroupIdentifier)")
        }

        return Self(defaults: defaults)
    }

    func stage(_ request: ActionExtensionRequest) throws -> String {
        let requestIdentifier = UUID().uuidString.lowercased()
        let key = Self.key(for: requestIdentifier)
        let data: Data
        do {
            data = try JSONEncoder().encode(request)
        } catch {
            throw TransportError.transportUnavailable
        }

        defaults.set(data, forKey: key)

        guard defaults.data(forKey: key) != nil else {
            defaults.removeObject(forKey: key)
            Logs.emit(
                "ipc.request.stageFailed",
                category: .ipc,
                level: .error,
                message: failure("stage request"),
                fields: Transport.logFields,
            )
            throw TransportError.transportUnavailable
        }

        return requestIdentifier
    }

    func consume(_ requestIdentifier: String) throws -> ActionExtensionRequest {
        let key = Self.key(for: requestIdentifier)
        guard let data = defaults.data(forKey: key) else {
            throw TransportError.missingPayload
        }

        let request = try Self.verified(data)
        guard !Self.isExpired(request, now: Date()) else {
            throw TransportError.invalidPayload
        }

        defaults.removeObject(forKey: key)
        return request
    }

    func discard(_ requestIdentifier: String) {
        defaults.removeObject(forKey: Self.key(for: requestIdentifier))
    }

    func purge(now: Date) {
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.requestKeyPrefix) }
        let limit = Self.cleanupAge
        var removedCount = 0
        for key in keys {
            guard let data = defaults.data(forKey: key) else { continue }

            let isStale = Self.payload(data)
                .flatMap { request in
                    request.createdAt.map { now.timeIntervalSince($0) >= limit }
                }
                ?? true
            guard isStale else { continue }

            defaults.removeObject(forKey: key)
            removedCount += 1
        }
        Logs.emit(
            "ipc.cleanup.stale",
            category: .ipc,
            level: .debug,
            fields: Transport.logFields.merging([
                "scanned": .integer(Int64(keys.count)),
                "removed": .integer(Int64(removedCount)),
            ]) { _, new in new },
        )
    }

    func recordFailure(_ error: any Error) {
        defaults.set(error.localizedDescription, forKey: Self.failureKey)
    }

    func takeFailure() -> String? {
        guard let reason = defaults.string(forKey: Self.failureKey) else { return nil }

        defaults.removeObject(forKey: Self.failureKey)
        return reason
    }

    private static func verified(_ data: Data) throws -> ActionExtensionRequest {
        guard let request = payload(data),
              request.version == ActionExtensionRequest.currentVersion
        else {
            throw TransportError.invalidPayload
        }

        return request
    }

    private static func payload(_ data: Data) -> ActionExtensionRequest? {
        try? JSONDecoder().decode(ActionExtensionRequest.self, from: data)
    }

    private static var cleanupAge: TimeInterval {
        let preference = StdKitExecutionPreferences.providerRequestMaxAge
        guard preference > 0 else { return staleRequestLifetime }

        return max(preference, minimumCleanupAge)
    }

    private static func isExpired(_ request: ActionExtensionRequest, now: Date) -> Bool {
        guard StdKitExecutionPreferences.providerRequestMaxAge > 0,
              let createdAt = request.createdAt
        else { return false }

        return now.timeIntervalSince(createdAt) >= cleanupAge
    }

    private static func key(for requestIdentifier: String) -> String {
        requestKeyPrefix + requestIdentifier.lowercased()
    }
}
