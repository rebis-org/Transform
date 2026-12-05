public import Foundation
import Substrate

#if canImport(Security)
    import Security
#endif

public enum TransportError: Error, DescribedError, ErrorChain, Sendable {
    case launchURLInvalid
    case missingPayload
    case invalidPayload
    case transportUnavailable
}

public enum Transport {
    static let launchHost = "command"
    static let requestQueryItemName = "request"
    private static let defaultURLScheme = "dev.rebis.transform"
    static let applicationGroupsEntitlementKey = "com.apple.security.application-groups"
    static let appGroupIdentifierInfoKey = "ActionExtensionAppGroupIdentifier"
    private static let urlSchemeInfoKey = "ActionExtensionURLScheme"

    public static var urlScheme: String {
        cachedURLScheme
    }

    public static var sharedDefaults: UserDefaults? { unsafe cachedSharedDefaults }

    static var appGroupIdentifier: String? {
        cachedAppGroupIdentifier
    }

    static var logFields: Fields {
        ["bundle": .text(bundleIdentifier), "appGroup": .text(appGroupIdentifier ?? "<missing>")]
    }

    static func unavailable(_ reason: String) -> TransportError {
        Logs.emit(
            "ipc.unavailable",
            category: .ipc,
            level: .debug,
            fields: logFields.merging(["reason": .text(reason)]) { _, new in new },
        )
        return .transportUnavailable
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
        let launchURL = try makeLaunchURL(forRequestIdentifier: requestIdentifier)
        Logs.emit(
            "ipc.request.staged",
            category: .ipc,
            level: .debug,
            fields: logFields.merging(["action": .text(request.action.rawValue)]) { _, new in new },
        )
        return launchURL
    }

    public static func consumeRequest(from launchURL: URL) throws -> ActionExtensionRequest {
        guard let requestIdentifier = requestIdentifier(from: launchURL) else {
            throw TransportError.launchURLInvalid
        }

        let request = try Handoff.make().consume(requestIdentifier)
        Logs.emit(
            "ipc.request.consumed",
            category: .ipc,
            level: .debug,
            fields: logFields.merging(["action": .text(request.action.rawValue)]) { _, new in new },
        )
        return request
    }

    public static func discardRequest(for launchURL: URL) {
        guard let requestIdentifier = requestIdentifier(from: launchURL),
              let handoff = try? Handoff.make()
        else { return }

        handoff.discard(requestIdentifier)
    }

    public static func purgeStaleRequests(now: Date = Date()) {
        guard let handoff = try? Handoff.make() else { return }

        handoff.purge(now: now)
    }

    public static func recordHandoffFailure(_ error: any Error) {
        guard let handoff = try? Handoff.make() else { return }

        handoff.recordFailure(error)
    }

    public static func takeHandoffFailure() -> String? {
        (try? Handoff.make())?.takeFailure()
    }

    static func requestIdentifier(from launchURL: URL) -> String? {
        guard canHandle(launchURL),
              let components = URLComponents(url: launchURL, resolvingAgainstBaseURL: false)
        else {
            return nil
        }

        return components.queryItems?.first { $0.name == requestQueryItemName }?.value
    }

    private static func makeLaunchURL(forRequestIdentifier requestIdentifier: String) throws -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = launchHost
        components.queryItems = [URLQueryItem(name: requestQueryItemName, value: requestIdentifier)]

        guard let launchURL = components.url else {
            throw TransportError.launchURLInvalid
        }

        return launchURL
    }

    private static func infoString(forKey key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let cachedURLScheme = infoString(forKey: urlSchemeInfoKey) ?? defaultURLScheme
    private static let cachedAppGroupIdentifier = infoString(forKey: appGroupIdentifierInfoKey)

    private static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "<unknown>"
    }

    nonisolated(unsafe) private static let cachedSharedDefaults = appGroupIdentifier.flatMap { UserDefaults(suiteName: $0) }

    static func hasRuntimeAppGroupEntitlement(_ appGroupIdentifier: String) -> Bool {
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
            throw Transport.unavailable("missing app group identifier infoKey=\(Transport.appGroupIdentifierInfoKey)")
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

        defer { defaults.removeObject(forKey: key) }
        guard let data = defaults.data(forKey: key) else {
            throw TransportError.missingPayload
        }

        let request: ActionExtensionRequest
        do {
            request = try JSONDecoder().decode(ActionExtensionRequest.self, from: data)
        } catch {
            throw TransportError.invalidPayload
        }
        guard request.version == ActionExtensionRequest.currentVersion else {
            throw TransportError.invalidPayload
        }

        if let createdAt = request.createdAt, isExpired(createdAt, now: Date()) {
            throw TransportError.invalidPayload
        }

        return request
    }

    func discard(_ requestIdentifier: String) {
        defaults.removeObject(forKey: Self.key(for: requestIdentifier))
    }

    func purge(now: Date) {
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.requestKeyPrefix) }
        let limit = cleanupAge
        var removedCount = 0
        for key in keys {
            guard let data = defaults.data(forKey: key) else { continue }
            guard let request = try? JSONDecoder().decode(ActionExtensionRequest.self, from: data),
                  let createdAt = request.createdAt
            else {
                defaults.removeObject(forKey: key)
                removedCount += 1
                continue
            }
            guard now.timeIntervalSince(createdAt) >= limit else { continue }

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

    private var cleanupAge: TimeInterval {
        let preference = StdKitExecutionPreferences.providerRequestMaxAge
        guard preference > 0 else { return Self.staleRequestLifetime }

        return max(preference, Self.minimumCleanupAge)
    }

    private func isExpired(_ date: Date, now: Date) -> Bool {
        let preference = StdKitExecutionPreferences.providerRequestMaxAge
        guard preference > 0 else { return false }

        return now.timeIntervalSince(date) > max(preference, Self.minimumCleanupAge)
    }

    private static func key(for requestIdentifier: String) -> String {
        requestKeyPrefix + requestIdentifier.lowercased()
    }
}
