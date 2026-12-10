public import Backend
public import Design
public import Foundation
public import Observation
public import Shared
import Macros
import Substrate

public struct HomeState: Equatable, Sendable {
    public var capabilities: Capabilities?
    public var recentArchives: [URL] = []
    public var recentMetadata: [URL: RecentArchiveMetadata] = [:]
    public var errors = ErrorQueue()

    public init() {}
}

public enum HomeTransition {
    @discardableResult
    public static func updateCapabilities(_ state: inout HomeState, _ matrix: Capabilities) -> Bool {
        guard state.capabilities != matrix else { return false }

        state.capabilities = matrix
        return true
    }

    public static func receiveRecents(_ state: inout HomeState, _ urls: [URL]) {
        var seen = Set<URL>()
        state.recentArchives = urls.filter { seen.insert($0).inserted }
    }

    public static func receiveMetadata(_ state: inout HomeState, _ metadata: [URL: RecentArchiveMetadata]) {
        state.recentMetadata = metadata
    }

    public static func presentError(_ state: inout HomeState, _ error: OperationError) {
        state.errors.present(error)
    }

    public static func presentCapabilitiesFailure(_ state: inout HomeState, _ error: OperationError) {
        state.errors.present(error)
        state.capabilities = Capabilities(formats: [])
    }

    public static func dismissError(_ state: inout HomeState) {
        state.errors.dismiss()
    }
}

@Observable
@MainActor
@MemberwiseInit
public final class HomeModel {
    public private(set) var state: HomeState = .init()

    public var onDocumentRouted: ((Capabilities.Route?) -> Void)?

    public var onCapabilitiesLoaded: ((Capabilities) -> Void)?

    public let settings: AppSettingsModel

    private let archiveBackend: ArchiveBackendClient
    private let recentArchivesClient: RecentArchivesClient
    private let registry: TaskRegistry<RegistryKey> = .init()

    public enum RegistryKey: Sendable {
        case capabilities
        case recents
        case metadata
        case document
    }

    public var displayRecents: KeyedArray<RecentArchive> {
        KeyedArray(uniqueElements: state.recentArchives.map(RecentArchive.init(url:)))
    }

    public func loadCapabilities() {
        let load = archiveBackend.loadCapabilities
        registry.spawn(.capabilities, priority: .utility) { [weak self] in
            do {
                let capabilities = try load()
                await self?.updateCapabilities(capabilities)
            } catch {
                Logs.emit(
                    "engine.capabilities.loadFailed",
                    category: .engine,
                    level: .error,
                    message: failure("load capabilities"),
                    error: error,
                )
                await self?.presentCapabilitiesFailure(error)
            }
        }
    }

    public func updateCapabilities(_ matrix: Capabilities) {
        guard HomeTransition.updateCapabilities(&state, matrix) else { return }

        onCapabilitiesLoaded?(matrix)
    }

    public func loadRecents() {
        let load = recentArchivesClient.load
        registry.spawn(.recents, priority: .utility) { [weak self] in
            let urls = await load()
            await self?.receiveRecents(urls)
        }
    }

    public func openDocument(_ url: URL) {
        let capabilities = state.capabilities ?? Capabilities(formats: [])
        let probeFormat = archiveBackend.probeFormat
        let remember = settings.rememberRecentArchives
        let note = recentArchivesClient.note
        registry.spawnOrdered(.document, priority: .userInitiated) { [weak self] in
            guard let self else { return }

            let format = Format(url: url) ?? (try? probeFormat(url))
            let route = format.flatMap { capabilities.route(for: $0, url: url) }
            if route != nil {
                await note(url, remember)
            }
            await finishRouting(route: route)
        }
    }

    public func clearRecents() {
        let clear = recentArchivesClient.clear
        registry.spawn(.recents, priority: .utility) { [weak self] in
            await clear()
            await self?.loadRecents()
        }
    }

    public func restoreRecents(_ urls: [URL]) {
        let restore = recentArchivesClient.restore
        registry.spawn(.recents, priority: .utility) { [weak self] in
            await restore(urls)
            await self?.loadRecents()
        }
    }

    public func dismissError() {
        HomeTransition.dismissError(&state)
    }

    private func presentCapabilitiesFailure(_ error: any Error) {
        HomeTransition.presentCapabilitiesFailure(&state, OperationError(
            title: #localized("home.couldNotLoadCapabilities"),
            message: error.localizedDescription,
            underlyingError: error,
        ))
    }

    @ObservationIgnored private var metadataGeneration: UInt64 = 0

    func receiveRecents(_ urls: [URL]) {
        HomeTransition.receiveRecents(&state, urls)
        metadataGeneration &+= 1
        let generation = metadataGeneration
        let metadata = recentArchivesClient.metadata
        registry.spawn(.metadata, priority: .utility) { [weak self] in
            await self?.receiveMetadata(metadata(urls), generation: generation, urls: urls)
        }
    }

    private func receiveMetadata(_ metadata: [URL: RecentArchiveMetadata], generation: UInt64, urls: [URL]) {
        guard generation == metadataGeneration, state.recentArchives == urls else { return }

        HomeTransition.receiveMetadata(&state, metadata)
    }

    private func finishRouting(route: Capabilities.Route?) {
        if route == nil {
            HomeTransition.presentError(&state, OperationError(
                title: #localized("home.unsupportedFile"),
                message: #localized("home.selectedFileSupportedArchive"),
            ))
        } else {
            loadRecents()
        }
        onDocumentRouted?(route)
    }
}

@MemberwiseInit
public struct RecentArchive: Equatable, Identifiable, Sendable {
    public var id: URL { url }
    public var url: URL
}

@MemberwiseInit
public struct RecentArchiveMetadata: Equatable, Sendable {
    public var size: UInt64?
    public var modificationDate: Date?
}

@Client
public struct RecentArchivesClient: Sendable {
    public var note: @Sendable (_ url: URL, _ remember: Bool) async -> Void
    public var load: @Sendable () async -> [URL] = { [] }
    public var clear: @Sendable () async -> Void
    public var restore: @Sendable (_ urls: [URL]) async -> Void
    public var metadata: @Sendable (_ urls: [URL]) async -> [URL: RecentArchiveMetadata] = { _ in [:] }
}

extension RecentArchivesClient {
    private static let listKey = "recentArchives"
    private static let limit = 10

    private static var defaults: UserDefaults {
        Transport.sharedDefaults ?? .standard
    }

    private static func storedURLs() -> [URL] {
        (defaults.stringArray(forKey: listKey) ?? []).compactMap(URL.init(string:))
    }

    private static func storeURLs(_ urls: [URL]) {
        defaults.set(urls.map(\.absoluteString), forKey: listKey)
    }

    public static let liveValue = Self(
        note: { url, remember in
            guard remember else { return }

            Bookmarks.shared.store(url)
            var list = storedURLs().map(\.absoluteString)
            list.removeAll { $0 == url.absoluteString }
            list.insert(url.absoluteString, at: 0)
            defaults.set(Array(list.prefix(limit)), forKey: listKey)
        },
        load: { storedURLs() },
        clear: {
            for url in storedURLs() {
                Bookmarks.shared.remove(url)
            }
            defaults.removeObject(forKey: listKey)
        },
        restore: { urls in
            for url in urls {
                Bookmarks.shared.store(url)
            }
            storeURLs(urls)
        },
        metadata: { urls in
            var result: [URL: RecentArchiveMetadata] = [:]
            for url in urls {
                result[url] = Bookmarks.shared.access(url: url) {
                    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.fileSystemPath)
                    else {
                        return RecentArchiveMetadata()
                    }

                    let size = (attributes[.size] as? Int64).flatMap { $0 >= 0 ? UInt64($0) : nil }
                    return RecentArchiveMetadata(
                        size: size,
                        modificationDate: attributes[.modificationDate] as? Date,
                    )
                }
            }
            return result
        },
    )

    public static let testValue = Self(
        note: { _, _ in },
        load: { [] },
        clear: {},
        restore: { _ in },
        metadata: { _ in [:] },
    )
}

public enum SampleArchive {
    private struct Entry {
        var path: String
        var data: Data
    }

    public static func make() throws -> URL {
        let entries = [
            Entry(path: "Transform Sample/readme.txt", data: Data(sampleReadme.utf8)),
            Entry(path: "Transform Sample/docs/getting-started.md", data: Data(sampleGuide.utf8)),
            Entry(path: "Transform Sample/data/folders.csv", data: Data(sampleTable.utf8)),
            Entry(path: "Transform Sample/notes/completed.txt", data: Data(sampleDone.utf8)),
        ]

        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = directory.appending(path: "TransformSample.zip", directoryHint: .notDirectory)
        try writeZip(entries: entries, to: url)
        return url
    }

    private static func writeZip(entries: [Entry], to url: URL) throws {
        var local = Data()
        var central = Data()
        var offset = 0

        for entry in entries {
            let name = Array(entry.path.utf8)
            let crc = crc32(entry.data)

            local += le32(0x0403_4B50)
            local += le16(20)
            local += le16(0x0800)
            local += le16(0)
            local += le16(0)
            local += le16(0x21)
            local += le32(crc)
            local += le32(UInt32(entry.data.count))
            local += le32(UInt32(entry.data.count))
            local += le16(UInt16(name.count))
            local += le16(0)
            local += Data(name)
            local += entry.data

            central += le32(0x0201_4B50)
            central += le16(20)
            central += le16(20)
            central += le16(0x0800)
            central += le16(0)
            central += le16(0)
            central += le16(0x21)
            central += le32(crc)
            central += le32(UInt32(entry.data.count))
            central += le32(UInt32(entry.data.count))
            central += le16(UInt16(name.count))
            central += le16(0)
            central += le16(0)
            central += le16(0)
            central += le16(0)
            central += le32(0)
            central += le32(UInt32(offset))

            offset += 30 + name.count + entry.data.count
            central += Data(name)
        }

        var archive = local
        archive += central
        archive += le32(0x0605_4B50)
        archive += le16(0)
        archive += le16(0)
        archive += le16(UInt16(entries.count))
        archive += le16(UInt16(entries.count))
        archive += le32(UInt32(central.count))
        archive += le32(UInt32(local.count))
        archive += le16(0)

        try archive.write(to: url, options: .atomic)
    }

    private static func le16(_ value: UInt16) -> Data {
        var little = value.littleEndian
        return unsafe Data(bytes: &little, count: 2)
    }

    private static func le32(_ value: UInt32) -> Data {
        var little = value.littleEndian
        return unsafe Data(bytes: &little, count: 4)
    }

    private static let crcTable: [UInt32] = (UInt8(0) ... 255).map { byte in
        var crc = UInt32(byte)
        for _ in 0 ..< 8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
        return crc
    }

    private static func crcStep(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
        (crc >> 8) ^ crcTable[Int(crc ^ UInt32(byte)) & 0xFF]
    }

    private static func crc32(_ data: Data) -> UInt32 {
        if #available(macOS 26, iOS 26, *) {
            let span = data.span
            var crc: UInt32 = 0xFFFF_FFFF
            for index in span.indices {
                crc = crcStep(crc, span[index])
            }
            return crc ^ 0xFFFF_FFFF
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcStep(crc, byte)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let sampleReadme = """
    Transform Sample Archive
    ========================
    This archive demonstrates browsing, search, and extraction.
    Open it, find entries with the workbench search, then extract it.
    """

    private static let sampleGuide = """
    # Getting Started

    1. Drop any file or folder onto the workbench.
    2. Choose Archive to pack it, or Extract to unpack an archive.
    3. Watch progress in the task center.
    """

    private static let sampleTable = """
    name,kind
    documents,folder
    photos,folder
    archive.zip,file
    """

    private static let sampleDone = "Sample task complete."
}
