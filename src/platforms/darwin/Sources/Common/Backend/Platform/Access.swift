public import Foundation
import Macros
import Substrate
import UniformTypeIdentifiers

@MemberwiseInit(access: "internal")
public struct Grant: Identifiable, Equatable, Sendable {
    public let key: String
    public let url: URL

    public var id: String { key }

    public var isDirectory: Bool { url.hasDirectoryPath }

    public var token: String { String(key.suffix(12)) }
}

private func withSecurityScope<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
    let opened = url.startAccessingSecurityScopedResource()
    defer { if opened { url.stopAccessingSecurityScopedResource() } }
    return try body()
}

public final class Bookmarks: Sendable {
    public static let shared = Bookmarks()

    static let keyPrefix = "security.bookmark."

    private var defaults: UserDefaults {
        Transport.sharedDefaults ?? .standard
    }

    private init() {}

    public func store(_ url: URL) {
        guard url.isFileURL else { return }
        guard url.startAccessingSecurityScopedResource() else {
            Logs.emit(
                "sandbox.bookmark.scopeAbsent",
                category: .sandbox,
                level: .debug,
                message: "No security scope for \(mask(url.fileSystemPath)); keeping the stored grant",
                fields: ["target": .text(mask(url.fileSystemPath))],
            )
            return
        }

        defer { url.stopAccessingSecurityScopedResource() }

        do {
            try store(Self.bookmarkData(for: url), for: url)
        } catch {
            Logs.emit(
                "sandbox.bookmark.storeFailed",
                category: .sandbox,
                level: .error,
                message: failure("store bookmark", mask(url.fileSystemPath)),
                fields: ["target": .text(mask(url.fileSystemPath))],
                error: error,
            )
        }
    }

    public func store(_ data: Data, for url: URL) {
        guard url.isFileURL else { return }

        defaults.set(data, forKey: Self.key(for: url))
    }

    public func remove(_ url: URL) {
        guard url.isFileURL else { return }

        defaults.removeObject(forKey: Self.key(for: url))
    }

    public func remove(_ grant: Grant) {
        defaults.removeObject(forKey: grant.key)
    }

    public func grants() -> [Grant] {
        Self.grants(
            from: defaults.dictionaryRepresentation(),
            prefix: Self.keyPrefix,
            resolve: Self.resolve,
        )
    }

    package static func grants(
        from domain: [String: Any],
        prefix: String,
        resolve: (Data) -> URL?,
    ) -> [Grant] {
        var grants: [Grant] = []

        for key in domain.keys.sorted() where key.hasPrefix(prefix) {
            guard let data = domain[key] as? Data, let url = resolve(data) else { continue }

            grants.append(Grant(key: key, url: url))
        }

        return grants.sorted { $0.url.fileSystemPath.localizedStandardCompare($1.url.fileSystemPath) == .orderedAscending }
    }

    static func resolve(_ data: Data) -> URL? {
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: .securityScopedResolutionOptions,
            bookmarkDataIsStale: &isStale,
        )
    }

    public func resolve(covering url: URL) -> URL? {
        Self.resolve(
            covering: url,
            stored: { [defaults] key in defaults.data(forKey: key) },
            resolve: { [weak self] data, key in
                self?.resolveGrant(data, foundUnder: key, covering: url)
            },
        )
    }

    static func resolve(
        covering url: URL,
        stored: (String) -> Data?,
        resolve: (Data, _ key: String) -> URL?,
    ) -> URL? {
        var candidate = url
        while true {
            let key = key(for: candidate)
            if let data = stored(key), let resolved = resolve(data, key) {
                return resolved
            }

            let parent = candidate.deletingLastPathComponent()
            if candidate.path == "/" || parent.path == candidate.path { return nil }

            candidate = parent
        }
    }

    private func resolveGrant(_ data: Data, foundUnder key: String, covering url: URL) -> URL? {
        var isStale = false
        do {
            let resolved = try URL(
                resolvingBookmarkData: data,
                options: .securityScopedResolutionOptions,
                bookmarkDataIsStale: &isStale,
            )
            if isStale, let refreshed = Self.refreshedBookmarkData(for: resolved) {
                defaults.set(refreshed, forKey: key)
            }
            return resolved
        } catch {
            Logs.emit(
                "sandbox.bookmark.resolveFailed",
                category: .sandbox,
                level: .error,
                message: failure("resolve bookmark", mask(url.fileSystemPath)),
                fields: ["target": .text(mask(url.fileSystemPath))],
                error: error,
            )
            return nil
        }
    }

    public static func withScope<T>(to url: URL, perform: () throws -> T) rethrows -> T {
        try withSecurityScope(url, perform)
    }

    public func access<T>(url: URL, perform: () throws -> T) rethrows -> T {
        guard let scoped = resolve(covering: url) else { return try perform() }

        return try withSecurityScope(scoped, perform)
    }

    public func access<T>(url: URL, perform: () async throws -> T) async rethrows -> T {
        guard let scoped = resolve(covering: url) else { return try await perform() }

        let opened = scoped.startAccessingSecurityScopedResource()
        defer { if opened { scoped.stopAccessingSecurityScopedResource() } }
        return try await perform()
    }

    public func coordinatedRead<T: Sendable>(
        at url: URL,
        perform: @Sendable (URL) throws -> T,
    ) throws -> T {
        let scope = resolve(covering: url).flatMap {
            $0.startAccessingSecurityScopedResource() ? $0 : nil
        }
        defer { scope?.stopAccessingSecurityScopedResource() }

        return try Coordination.read(at: url, accessor: perform)
    }

    public func materialize(at url: URL) {
        _ = try? coordinatedRead(at: url) { url in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
            return true
        }
    }

    public func coordinatedReplace<T: Sendable>(
        at url: URL,
        perform: @Sendable (URL) throws -> T,
    ) throws -> T {
        let scope = resolve(covering: url).flatMap {
            $0.startAccessingSecurityScopedResource() ? $0 : nil
        }
        defer { scope?.stopAccessingSecurityScopedResource() }

        guard FileManager.default.fileExists(atPath: url.fileSystemPath) else {
            return try perform(url)
        }

        return try Coordination.replace(at: url, accessor: perform)
    }

    package static func refreshedBookmarkData(for url: URL) -> Data? {
        guard url.startAccessingSecurityScopedResource() else { return nil }

        defer { url.stopAccessingSecurityScopedResource() }
        return try? bookmarkData(for: url)
    }

    private static func bookmarkData(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: .securityScopedBookmarkOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil,
        )
    }

    static func key(for url: URL) -> String {
        var spelling = url.absoluteString
        if spelling.count > "file:///".count, spelling.hasSuffix("/") {
            spelling.removeLast()
        }
        return Self.keyPrefix + Digest.hex(spelling, truncatedTo: 32)
    }
}

enum Coordination {
    enum Failure: Swift.Error, LocalizedError, CustomStringConvertible {
        case accessorNotInvoked

        var description: String {
            errorDescription ?? ""
        }

        var errorDescription: String? {
            "NSFileCoordinator did not invoke the accessor and reported no error."
        }
    }

    static func read<T: Sendable>(
        at url: URL,
        accessor: @Sendable (URL) throws -> T,
    ) throws -> T {
        try coordinate(.reading, at: url, accessor: accessor)
    }

    static func replace<T: Sendable>(
        at url: URL,
        accessor: @Sendable (URL) throws -> T,
    ) throws -> T {
        try coordinate(.replacing, at: url, accessor: accessor)
    }

    private enum Intent {
        case reading
        case replacing
    }

    private static func coordinate<T: Sendable>(
        _ intent: Intent,
        at url: URL,
        accessor: @Sendable (URL) throws -> T,
    ) throws -> T {
        let coordinator = NSFileCoordinator()
        var coordinatorError: NSError?
        var accessorError: any Error?
        var result: T?

        func invoke(_ coordinatedURL: URL) {
            do {
                result = try accessor(coordinatedURL)
            } catch {
                accessorError = error
            }
        }

        switch intent {
        case .reading:
            unsafe coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError, byAccessor: invoke)

        case .replacing:
            unsafe coordinator.coordinate(
                writingItemAt: url, options: .forReplacing, error: &coordinatorError, byAccessor: invoke,
            )
        }

        if let accessorError {
            throw accessorError
        }
        if let coordinatorError {
            throw coordinatorError
        }
        guard let result else { throw Failure.accessorNotInvoked }

        return result
    }
}

extension URL.BookmarkCreationOptions {
    static let securityScopedBookmarkOptions: Self = {
        #if os(macOS)
            .withSecurityScope
        #else
            []
        #endif
    }()
}

extension URL.BookmarkResolutionOptions {
    static let securityScopedResolutionOptions: Self = {
        #if os(macOS)
            .withSecurityScope
        #else
            []
        #endif
    }()
}

package actor ChosenFileReader {
    package static let shared = ChosenFileReader()

    package func data(at url: URL) -> Data? {
        Bookmarks.withScope(to: url) { try? Data(contentsOf: url, options: .mappedIfSafe) }
    }
}

public enum ItemProviderResolver {
    public static func fileURL(from provider: NSItemProvider) async -> URL? {
        if let url = await loadURL(from: provider) {
            Logs.emit("app.resolver.objectURL", category: .app, level: .debug)
            return url
        }
        if let path = await loadPath(from: provider) {
            Logs.emit("app.resolver.objectPath", category: .app, level: .debug)
            return URL(filePath: path, directoryHint: .notDirectory)
        }
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier),
                  type.conforms(to: .item) || type.conforms(to: .content) || type.conforms(to: .data)
            else { continue }

            if let url = await loadItem(identifier, from: provider) {
                Logs.emit(
                    "app.resolver.loadItem",
                    category: .app,
                    level: .debug,
                    fields: ["type": .text(identifier)],
                )
                return url
            }
        }
        Logs.emit(
            "app.resolver.unresolvable",
            category: .app,
            level: .error,
            fields: ["types": .text(provider.registeredTypeIdentifiers.joined(separator: ","))],
        )
        return nil
    }

    private static func bridged<T: Sendable>(
        _ start: (@escaping @Sendable (T?) -> Void) -> Void,
    ) async -> T? {
        await withCheckedContinuation { continuation in
            start { value in
                continuation.resume(returning: value)
            }
        }
    }

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await bridged { (resume: @escaping @Sendable (URL?) -> Void) in
            _ = provider.loadObject(ofClass: URL.self) { object, _ in resume(object) }
        }
    }

    private static func loadPath(from provider: NSItemProvider) async -> String? {
        await bridged { (resume: @escaping @Sendable (String?) -> Void) in
            _ = provider.loadObject(ofClass: String.self) { path, _ in resume(path) }
        }
    }

    private static func loadItem(_ identifier: String, from provider: NSItemProvider) async -> URL? {
        await bridged { (resume: @escaping @Sendable (URL?) -> Void) in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
                resume(fileURL(of: item))
            }
        }
    }

    private static func fileURL(of item: Any?) -> URL? {
        switch item {
        case let url as URL:
            url

        case let path as String:
            URL(filePath: path, directoryHint: .notDirectory)

        default:
            nil
        }
    }
}
