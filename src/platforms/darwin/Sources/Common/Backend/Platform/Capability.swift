public import Foundation
internal import kernel
import Darwin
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

    private func withResolvedScope<T: Sendable>(covering url: URL, _ body: () throws -> T) rethrows -> T {
        let scope = resolve(covering: url).flatMap {
            $0.startAccessingSecurityScopedResource() ? $0 : nil
        }
        defer { scope?.stopAccessingSecurityScopedResource() }
        return try body()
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
        try withResolvedScope(covering: url) {
            try Coordination.read(at: url, accessor: perform)
        }
    }

    public func materialize(at url: URL) {
        _ = try? coordinatedRead(at: url) { url in
            FileHandleLifetime.read(at: url, upTo: 1) != nil
        }
    }

    public func coordinatedReplace<T: Sendable>(
        at url: URL,
        perform: @Sendable (URL) throws -> T,
    ) throws -> T {
        try withResolvedScope(covering: url) {
            guard FileManager.default.fileExists(atPath: url.fileSystemPath) else {
                return try perform(url)
            }

            return try Coordination.replace(at: url, accessor: perform)
        }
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

private enum Coordination {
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

public enum FileTimestamp {
    private static let separatedTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)",
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian),
    )
    private static let compactTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian),
    )
    private static let uniqueTime = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits).\(secondFraction: .fractional(6))",
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian),
    )

    public static func make(_ date: Date = .now, compactTime compact: Bool = false) -> String {
        date.formatted(compact ? compactTime : separatedTime)
    }

    public static func makeUnique(_ date: Date = .now) -> String {
        date.formatted(uniqueTime)
    }
}

public enum Emission {
    static let stagingPrefix = ".transform-emission-"

    public static let residueTolerance: TimeInterval = 24 * 60 * 60

    public static func sweep(near destination: URL, now: Date = .now) -> Int {
        let removed = StaleFiles.remove(
            in: destination.deletingLastPathComponent(),
            matchingPrefix: stagingPrefix,
            olderThan: now.addingTimeInterval(-residueTolerance),
            includingHidden: true,
        )
        if removed > 0 {
            Logs.emit(
                "engine.emission.residueReclaimed",
                category: .engine,
                level: .debug,
                fields: ["count": .integer(Int64(removed))],
            )
        }
        return removed
    }

    public static func write(_ data: Data, to destination: URL) throws {
        let staging = try stage(data, near: destination)
        try discardingStaging(staging) {
            try commit(staging, to: destination)
        }
    }

    public static func stage(_ data: Data, near destination: URL) throws -> URL {
        let staging = try stage(near: destination)
        return try discardingStaging(staging) {
            try FileHandleLifetime.write(data, to: staging)
            return staging
        }
    }

    public static func stage(near destination: URL) throws -> URL {
        let staging = stagingURL(near: destination)
        try Data().write(to: staging)
        return staging
    }

    public static func stagingURL(near destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appending(path: "\(stagingPrefix)\(UUID().uuidString).tmp", directoryHint: .notDirectory)
    }

    @discardableResult
    public static func recover(at target: URL) throws(StdKitError) -> Bool {
        var recovered = false
        try checkedKernelStatus(
            target.fileSystemPath.withCString { unsafe kernel_fs_recover($0, &recovered) },
            "recover the staged file",
        )
        return recovered
    }

    public static func commit(_ staging: URL, to destination: URL) throws {
        var rollbackFailed = false
        let status = staging.fileSystemPath.withCString { stagingPath in
            destination.fileSystemPath.withCString { destinationPath in
                unsafe kernel_fs_commit(stagingPath, destinationPath, &rollbackFailed)
            }
        }
        if status != KERNEL_STATUS_OK, rollbackFailed {
            throw StdKitError.rollbackFailure()
        }
        try checkedKernelStatus(status, "commit the staged file")
    }

    public static func publish(_ staging: URL, over target: URL) throws {
        let status = staging.fileSystemPath.withCString { stagingPath in
            target.fileSystemPath.withCString { targetPath in
                unsafe Darwin.rename(stagingPath, targetPath)
            }
        }
        let failureCode = status == 0 ? 0 : errno
        guard failureCode == 0 else {
            throw FileSystemError(
                "publish",
                target.fileSystemPath,
                cause: "rename failed with errno \(failureCode)",
            )
        }
    }

    public static func discard(_ staging: URL) throws {
        try checkedKernelStatus(
            staging.fileSystemPath.withCString { unsafe kernel_fs_discard($0) },
            "discard the staged file",
        )
    }

    private static func discardingStaging<T>(_ staging: URL, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch {
            try? discard(staging)
            throw error
        }
    }
}

public enum Quarantine {
    private static let attributeName = "com.apple.quarantine"

    @MemberwiseInit
    public struct Mark: Sendable {
        public let properties: [String: any Sendable]
        public let raw: Data

        init(decoding decoded: [String: Any], raw: Data) {
            self.init(properties: decoded.compactMapValues(Self.sendable), raw: raw)
        }

        private static func sendable(_ value: Any) -> any Sendable? {
            switch value {
            case let value as String:
                value

            case let value as Date:
                value

            case let value as UUID:
                value

            case let value as URL:
                value

            case let value as NSNumber:
                value

            default:
                nil
            }
        }
    }

    public static func mark(at url: URL) -> Mark? {
        #if canImport(Darwin)
            let size = unsafe getxattr(url.fileSystemPath, attributeName, nil, 0, 0, 0)
            guard size > 0 else { return nil }

            var buffer = [UInt8](repeating: 0, count: size)
            let read = unsafe getxattr(url.fileSystemPath, attributeName, &buffer, size, 0, 0)
            guard read == size else { return nil }

            return Mark(
                decoding: Self.decodedProperties(of: url),
                raw: Data(buffer),
            )
        #else
            return nil
        #endif
    }

    private static func decodedProperties(of url: URL) -> [String: Any] {
        #if os(macOS)
            (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties ?? [:]
        #else
            [:]
        #endif
    }

    public static func apply(_ mark: Mark, at url: URL) {
        #if canImport(Darwin)
            #if os(macOS)
                if !mark.properties.isEmpty {
                    var values = URLResourceValues()
                    values.quarantineProperties = Dictionary(uniqueKeysWithValues: mark.properties.map { ($0.key, $0.value as Any) })
                    var target = url
                    if (try? target.setResourceValues(values)) != nil { return }
                }
            #endif
            setRawAttribute(mark.raw, at: url)
        #endif
    }

    public static func applyToLink(_ mark: Mark, at url: URL) {
        #if canImport(Darwin)
            setRawAttribute(mark.raw, at: url, options: XATTR_NOFOLLOW)
        #endif
    }

    #if canImport(Darwin)
        private static func setRawAttribute(_ data: Data, at url: URL, options: Int32 = 0) {
            guard !data.isEmpty else { return }

            let status = unsafe data.withUnsafeBytes { buffer in
                unsafe setxattr(url.fileSystemPath, attributeName, buffer.baseAddress, buffer.count, 0, options)
            }
            guard status != 0 else { return }

            let failureCode = errno
            Logs.emit(
                "sandbox.quarantine.inheritFailed",
                category: .sandbox,
                level: .warning,
                message: "Cannot inherit quarantine for \(mask(url.fileSystemPath)): errno \(failureCode)",
                fields: ["target": .text(mask(url.fileSystemPath)), "errno": .integer(Int64(failureCode))],
            )
        }
    #endif
}

public enum Temporary: Sendable {
    public enum Directory: String, CaseIterable, Equatable, Sendable {
        case systemDefault = "systemDefault"
        case applicationSupport = "applicationSupport"
    }

    static let productComponent = "Transform"

    private static let policy = Locked(Directory.systemDefault)

    public static func setDefaultPolicy(_ policy: Directory) {
        Self.policy.withLock { $0 = policy }
    }

    public static func directory(for policy: Directory? = nil) -> URL {
        let effective: Directory = policy ?? Self.policy.withLock { $0 }

        return switch effective {
        case .systemDefault:
            FileManager.default.temporaryDirectory

        case .applicationSupport:
            applicationSupportDirectory()
        }
    }

    private static func applicationSupportDirectory() -> URL {
        guard let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appending(path: productComponent, directoryHint: .isDirectory)
            .appending(path: "Temp", directoryHint: .isDirectory)
        else {
            return FileManager.default.temporaryDirectory
        }

        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
}

public enum StaleFiles {
    @discardableResult
    public static func remove(
        in directory: URL,
        matchingPrefix prefix: String,
        olderThan cutoff: Date,
        directoriesOnly: Bool = false,
        includingHidden: Bool = false,
    ) -> Int {
        DirectoryListing.entries(in: directory, includingHidden: includingHidden)
            .filter { $0.url.lastPathComponent.hasPrefix(prefix) }
            .filter { entry in
                guard !directoriesOnly || entry.url.hasDirectoryPath, let created = entry.created, created < cutoff else { return false }

                return (try? FileManager.default.removeItem(at: entry.url)) != nil
            }
            .count
    }
}

public enum Cache {
    public static let minimumAgeDays = 1
    public static let maximumAgeDays = 30
    public static let defaultAgeDays = 7

    public static func run(_ preferences: CachePreferences) {
        guard preferences.automaticCleanupEnabled else { return }

        let cutoff = Date(timeIntervalSinceNow: -TimeInterval(preferences.maxAgeDays) * 24 * 60 * 60)
        for policy in Temporary.Directory.allCases {
            StaleFiles.remove(
                in: Temporary.directory(for: policy),
                matchingPrefix: Temporary.productComponent,
                olderThan: cutoff,
            )
        }
    }
}

public enum DirectoryMonitor {
    @MemberwiseInit(access: "internal")
    public struct Change: Sendable, Equatable {
        public var added: [String]
        public var removed: [String]
        public var modified: [String]

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty && modified.isEmpty }
    }

    private struct Stamp: Equatable, Sendable {
        var size: Int64
        var modified: Date?
    }

    public static func changes(at directory: URL, interval: Duration = .seconds(1)) -> AsyncStream<Change> {
        AsyncStream { continuation in
            let task = OwnedTask.run {
                let period = max(.milliseconds(1), interval)
                var previous = sample(directory)
                while !Task.isCancelled {
                    try? await Task.sleep(for: period)
                    guard !Task.isCancelled else { break }

                    let current = sample(directory)
                    if let change = difference(from: previous, to: current) {
                        continuation.yield(change)
                    }
                    previous = current
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func sample(_ directory: URL) -> [String: Stamp] {
        DirectoryListing.entries(in: directory, includingHidden: true)
            .reduce(into: [String: Stamp]()) { stamps, entry in
                stamps[entry.url.lastPathComponent] = Stamp(size: entry.size, modified: entry.modified)
            }
    }

    private static func difference(from previous: [String: Stamp], to current: [String: Stamp]) -> Change? {
        let added = current.keys.filter { previous[$0] == nil }.sorted()
        let removed = previous.keys.filter { current[$0] == nil }.sorted()
        let modified = current.keys
            .filter { previous[$0] != nil && previous[$0] != current[$0] }
            .sorted()
        let change = Change(added: added, removed: removed, modified: modified)
        return change.isEmpty ? nil : change
    }
}

public enum ArchiveLoader {
    public enum Contents: Sendable {
        case image(Format, Data, entries: [StdKitListedEntry])
        case volumeParts(Format, [Data], entries: [StdKitListedEntry])

        public var format: Format {
            switch self {
            case let .image(format, _, _):
                format

            case let .volumeParts(format, _, _):
                format
            }
        }

        public var entries: [StdKitListedEntry] {
            switch self {
            case let .image(_, _, entries):
                entries

            case let .volumeParts(_, _, entries):
                entries
            }
        }

        public var image: Data? {
            guard case let .image(_, data, _) = self else { return nil }

            return data
        }
    }

    public static func detect(at url: URL) throws -> Format? {
        if let set = VolumeSet.set(for: url) { return set.format }

        return try headerFormat(at: url)
    }

    private static func headerFormat(at url: URL) throws -> Format? {
        try Bookmarks.shared.coordinatedRead(at: url) { url in
            HeaderReader.defaultRead(url).flatMap { Format.detect(url: url, header: $0) }
        }
    }

    public static func read(at url: URL, execution: StdKitExecutionPreferences) throws -> Data {
        try Bookmarks.shared.coordinatedRead(at: url) { url in
            try url.archiveInputData(execution: execution)
        }
    }

    public static func load(
        at url: URL,
        execution: StdKitExecutionPreferences,
    ) throws -> Contents? {
        if let group = VolumeSet.set(for: url) {
            if !group.isJoinable {
                let parts = try VolumeSet.readParts(of: group, execution: execution)
                let entries = try StdKitClient().listVolumeArchive(parts: parts)
                return .volumeParts(group.format, parts, entries: entries)
            }

            let data = try Bookmarks.shared.coordinatedRead(at: url) { url in
                try VolumeSet.image(of: group, execution: execution)
                    ?? url.fileContents(limitedTo: execution.maxArchiveInputBytes)
            }
            let entries = try StdKitClient().listArchive(
                group.format,
                sourceData: data,
                execution: execution,
            )
            return .image(group.format, data, entries: entries)
        }

        guard let format = try headerFormat(at: url) else { return nil }

        let data = try read(at: url, execution: execution)
        let entries = try StdKitClient().listArchive(format, sourceData: data, execution: execution)
        return .image(format, data, entries: entries)
    }

    public static func list(
        at url: URL,
        format: Format,
        password: String? = nil,
        execution: StdKitExecutionPreferences,
    ) throws -> [StdKitListedEntry] {
        try Bookmarks.shared.coordinatedRead(at: url) { url in
            try StdKitClient().listArchive(
                format,
                sourceURL: url,
                password: password,
                execution: execution,
            )
        }
    }

    public static func membership(for url: URL) -> Membership? {
        VolumeSet.membership(for: url)
    }
}

@MemberwiseInit
public struct HeaderReader: Sendable {
    public static let window = Signature.window

    public var read: @Sendable (URL) -> Data? = Self.defaultRead

    public static func defaultRead(_ url: URL) -> Data? {
        Bookmarks.withScope(to: url) {
            FileHandleLifetime.read(at: url, upTo: window)
        }
    }
}

enum VolumeSet {
    @MemberwiseInit(access: "internal")
    struct Group: Sendable {
        var format: Format
        var members: [URL]
        var isTruncated: Bool = false

        var isJoinable: Bool { format == .zip || format == .sevenZip }

        func readParts(execution: StdKitExecutionPreferences) throws -> [Data] {
            try members.map { try $0.fileContents(limitedTo: execution.maxArchiveInputBytes) }
        }
    }

    private static let memberLimit = 1_000

    static func set(for url: URL) -> Group? {
        let name = url.lastPathComponent
        var members: [URL] = []
        var index = 1

        while index <= memberLimit {
            guard let member = memberName(name, index: index), let part = sibling(member, of: url) else { break }

            members.append(part)
            index += 1
        }

        let truncated = index > memberLimit
            && memberName(name, index: memberLimit + 1).flatMap { sibling($0, of: url) } != nil

        let terminal = terminalPart(name, beside: url)

        var schemeFormat = KERNEL_FORMAT_UNKNOWN
        let status = unsafe name.withKernelSlice { slice in
            unsafe kernel_volume_set(slice, members.count, terminal != nil, &schemeFormat)
        }
        guard status == KERNEL_STATUS_OK, let format = portFormat(schemeFormat) else { return nil }

        if let terminal {
            members.append(terminal)
        }
        return Group(format: format, members: members, isTruncated: truncated)
    }

    static func membership(for url: URL) -> Membership? {
        guard let group = set(for: url), !group.isTruncated else { return nil }

        return Membership(members: group.members)
    }

    private static func memberName(_ name: String, index: Int) -> String? {
        unsafe name.withKernelSlice { slice in
            unsafe kernelText { out in
                unsafe kernel_volume_member_name(slice, index, nil, out)
            }
        }
    }

    private static func terminalPart(_ name: String, beside url: URL) -> URL? {
        let spelling = unsafe name.withKernelSlice { slice in
            unsafe kernelText { out in
                unsafe kernel_volume_terminal_name(slice, out)
            }
        }
        guard let spelling else { return nil }

        return sibling(spelling, of: url)
    }

    private static func ordinal(_ name: String) -> Int {
        unsafe name.withKernelSlice { slice in
            unsafe kernel_volume_ordinal(slice)
        }
    }

    private static func portFormat(_ format: kernel_format) -> Format? {
        switch format {
        case KERNEL_FORMAT_ZIP:
            .zip

        case KERNEL_FORMAT_RAR:
            .rar

        case KERNEL_FORMAT_SEVENZIP:
            .sevenZip

        case KERNEL_FORMAT_TAR:
            .tar

        case KERNEL_FORMAT_WIM:
            .wim

        default:
            nil
        }
    }

    private static func siblingURL(_ name: String, of url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }

    private static func sibling(_ name: String, of url: URL) -> URL? {
        let candidate = siblingURL(name, of: url)
        return FileManager.default.fileExists(atPath: candidate.fileSystemPath) ? candidate : nil
    }

    private static func missingRarPart(for url: URL) -> URL? {
        let name = url.lastPathComponent
        let declared = ordinal(name)
        guard declared > 1 else { return nil }

        for index in 1 ..< declared {
            guard let member = memberName(name, index: index) else { break }

            if sibling(member, of: url) == nil {
                return siblingURL(member, of: url)
            }
        }
        return nil
    }

    private static func sizes(_ group: Group) throws -> (lengths: [Int], total: Int) {
        var lengths: [Int] = []
        lengths.reserveCapacity(group.members.count)
        var total = 0

        for member in group.members {
            let values = try member.resourceValues(forKeys: [.fileSizeKey])
            guard let count = values.fileSize, count >= 0 else {
                throw StdKitError.invalidData(
                    "The \(group.format.rawValue) volume set member \(member.lastPathComponent) has no size.",
                )
            }

            let (summed, overflow) = total.addingReportingOverflow(count)
            guard !overflow else {
                throw StdKitError.resourceLimit("Volume set size exceeds the addressable range.")
            }

            total = summed
            lengths.append(count)
        }
        return (lengths, total)
    }

    private struct Plan {
        let group: Group
        let lengths: [Int]
        let total: Int

        init(group: Group, execution: StdKitExecutionPreferences) throws {
            guard !group.isTruncated else {
                throw StdKitError.resourceLimit(
                    "The \(group.format.rawValue) volume set exceeds the \(memberLimit)-part probe limit.",
                )
            }
            guard group.isJoinable else {
                throw StdKitError.unsupportedOperation(
                    "The \(group.format.rawValue) volume set in \(group.members.count) parts has no joined image; its reads ride the volume walk.",
                )
            }

            let (lengths, total) = try VolumeSet.sizes(group)
            if execution.maxArchiveInputBytes > 0, UInt64(total) > execution.maxArchiveInputBytes {
                throw StdKitError.resourceLimit(
                    "Volume set size \(total) bytes exceeds the input ceiling of \(execution.maxArchiveInputBytes) bytes.",
                )
            }
            guard total > 0 else {
                throw StdKitError.invalidData("The \(group.format.rawValue) volume set is empty.")
            }

            self.group = group
            self.lengths = lengths
            self.total = total
        }

        @unsafe func fill(_ base: UnsafeMutableRawPointer, execution: StdKitExecutionPreferences) throws {
            var offset = 0
            for (member, length) in zip(group.members, lengths) {
                let part = try member.fileContents(limitedTo: execution.maxArchiveInputBytes)
                guard part.count == length else {
                    throw StdKitError.invalidData(
                        "The \(group.format.rawValue) volume set member \(member.lastPathComponent) changed size while the set was read.",
                    )
                }

                if length > 0 {
                    unsafe part.withUnsafeBytes { source in
                        guard let source = source.baseAddress else { return }

                        unsafe memcpy(base + offset, source, length)
                    }
                }
                offset += length
            }
        }

        @unsafe func join(_ base: UnsafeMutableRawPointer) throws -> Data {
            let slices = UnsafeMutableBufferPointer<kernel_slice>.allocate(capacity: lengths.count)
            defer { unsafe slices.deallocate() }

            var offset = 0
            for (index, length) in lengths.enumerated() {
                unsafe slices[index] = kernel_slice(
                    ptr: UnsafeRawPointer(base + offset).assumingMemoryBound(to: UInt8.self),
                    len: length,
                )
                offset += length
            }
            let kernelSlices = unsafe kernel_slices(ptr: slices.baseAddress, count: slices.count)

            let sizing = unsafe kernelRequiredCapacity { out in
                unsafe kernel_volumes_image(kernelSlices, out)
            }
            guard let required = sizing.required else {
                throw VolumeSet.refusal(group: group, status: sizing.status)
            }
            guard required <= total else {
                throw VolumeSet.refusal(group: group, status: KERNEL_STATUS_RESOURCE_LIMIT)
            }

            var out = unsafe kernel_out(ptr: base, capacity: total, used: 0)
            let status = unsafe kernel_volumes_image(kernelSlices, &out)
            guard status == KERNEL_STATUS_OK, unsafe out.used <= total else {
                throw VolumeSet.refusal(group: group, status: status)
            }

            return unsafe Data(
                bytesNoCopy: base,
                count: unsafe out.used,
                deallocator: .custom { pointer, _ in
                    unsafe pointer.deallocate()
                },
            )
        }
    }

    private static func materialize(_ plan: Plan, execution: StdKitExecutionPreferences) throws -> Data {
        let image = UnsafeMutableRawBufferPointer.allocate(
            byteCount: plan.total,
            alignment: MemoryLayout<UInt64>.alignment,
        )
        var handedOver = false
        defer { if !handedOver { unsafe image.deallocate() } }

        guard let base = image.baseAddress else {
            throw StdKitError.invalidData("The \(plan.group.format.rawValue) volume set is empty.")
        }

        try unsafe plan.fill(base, execution: execution)
        let joined = try unsafe plan.join(base)
        handedOver = true
        return joined
    }

    static func image(at url: URL, execution: StdKitExecutionPreferences) throws -> Data? {
        guard let group = set(for: url) else { return nil }

        return try image(of: group, execution: execution)
    }

    static func image(of group: Group, execution: StdKitExecutionPreferences) throws -> Data? {
        let plan = try Plan(group: group, execution: execution)
        return try materialize(plan, execution: execution)
    }

    static func readParts(of group: Group, execution: StdKitExecutionPreferences) throws -> [Data] {
        guard !group.isTruncated else {
            throw StdKitError.resourceLimit(
                "The \(group.format.rawValue) volume set exceeds the \(memberLimit)-part probe limit.",
            )
        }

        return try group.readParts(execution: execution)
    }

    static func volumeParts(at url: URL, execution: StdKitExecutionPreferences) throws -> [Data] {
        if let group = set(for: url), !group.isJoinable {
            return try readParts(of: group, execution: execution)
        }

        if url.pathExtension.lowercased() == "rar", let missing = missingRarPart(for: url) {
            throw StdKitError.invalidData(
                "The RAR volume set is missing \(missing.lastPathComponent); restore it beside the other parts.",
            )
        }
        return []
    }

    private static func refusal(group: Group, status: kernel_status) -> StdKitError {
        switch status {
        case KERNEL_STATUS_INVALID_CALL, KERNEL_STATUS_INVALID_DATA:
            .invalidData("The \(group.format.rawValue) volume set in \(group.members.count) parts is malformed.")

        case KERNEL_STATUS_RESOURCE_LIMIT:
            .resourceLimit("The \(group.format.rawValue) volume set exceeds the supported size.")

        case KERNEL_STATUS_UNSUPPORTED:
            .unsupportedOperation("The \(group.format.rawValue) volume set uses a split form the kernel cannot join.")

        default:
            .ioFailure(downstreamStatus: UInt32(status.rawValue))
        }
    }

    static func creationPartURLs(destination: URL, format: Format, count: Int) throws -> [URL] {
        guard count > 1 else {
            throw StdKitError.invalidCall("A split set names its parts from a count above one; \(count) arrived.")
        }
        guard format.hasVolumeScheme else {
            throw StdKitError.unsupportedOperation("Split creation is unsupported for \(format.rawValue) archives.")
        }

        let head = try creationHead(destination: destination, format: format)

        var urls: [URL] = []
        urls.reserveCapacity(count)
        for index in 1 ... count {
            let keepsDestination = (format == .zip && index == count)
                || (format == .wim && index == 1)
            if keepsDestination {
                urls.append(destination)
                continue
            }
            guard let member = memberName(head, index: index) else {
                throw StdKitError.invalidCall("The \(format.rawValue) scheme does not spell part \(index) of \(head).")
            }

            urls.append(siblingURL(member, of: destination))
        }
        return urls
    }

    private static func creationHead(destination: URL, format: Format) throws -> String {
        let name = destination.lastPathComponent
        guard let suffix = format.volumeHeadSuffix else { return name }
        guard !format.volumeHeadKeepsExtension else { return name + suffix }

        let extensionText = "." + format.preferredExtension
        guard name.lowercased().hasSuffix(extensionText) else {
            throw StdKitError.invalidCall(
                "The \(format.rawValue) destination \(name) does not carry the \(extensionText) suffix.",
            )
        }

        return String(name.dropLast(extensionText.count)) + suffix
    }
}

public enum ArchiveParts {
    public static func urls(
        destination: URL,
        format: Format,
        count: Int,
    ) throws -> [URL] {
        try VolumeSet.creationPartURLs(destination: destination, format: format, count: count)
    }
}

@MemberwiseInit(access: "internal")
public struct Membership: Sendable {
    public let members: [URL]
}

private enum FileHandleLifetime {
    static func read(at url: URL, upTo count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }

        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    static func write(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
    }
}

private enum DirectoryListing {
    struct Entry: Sendable {
        let url: URL
        let size: Int64
        let modified: Date?
        let created: Date?
    }

    static func entries(in directory: URL, includingHidden: Bool) -> [Entry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .creationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: includingHidden ? [] : .skipsHiddenFiles,
        ) else { return [] }

        let keySet = Set(keys)
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: keySet)
            return Entry(
                url: url,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate,
                created: values?.creationDate,
            )
        }
    }
}

private func checkedKernelStatus(_ status: kernel_status, _ context: String) throws(StdKitError) {
    guard status != KERNEL_STATUS_OK else { return }

    throw KernelClient.kernelError(status, context: context)
}
