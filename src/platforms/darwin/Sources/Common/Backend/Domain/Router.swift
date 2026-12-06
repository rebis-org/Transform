public import Foundation
import Macros
import Substrate

public enum EntryIndex {
    public enum Backend: String, Codable, CaseIterable, Sendable {
        case database = "database"
        case mapped = "mapped"
    }

    @MemberwiseInit
    public struct Record: Equatable, Sendable {
        public var path: String
        public var name: String
        public var isDirectory: Bool
        public var size: UInt64?
        public var modified: UInt64?
    }

    @MemberwiseInit
    public struct Hit: Equatable, Sendable, Identifiable {
        public var id: String { "\(archive.fileSystemPath)\u{0}\(entryPath)" }
        public let archive: URL
        public let entryPath: String
        public let isDirectory: Bool
    }

    public enum SearchOutcome: Equatable, Sendable {
        case hits([Hit])
        case invalidQuery
    }

    struct SearchRequest: Sendable {
        var query: String
        var limit: Int
        var archives: [String]?

        func admit(indexed: Set<String>) async -> Admission {
            guard limit > 0,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return .hits([]) }

            if let archives, archives.isEmpty { return .hits([]) }
            guard let plan = EntryQuery.plan(query) else { return .invalidQuery }

            let live = await EntryIndex.liveArchivePaths(indexed)
            let scope = archives.map(Set.init)
            let allowed = scope.map { $0.intersection(live) } ?? live
            guard !allowed.isEmpty else { return .hits([]) }

            let filter = scope == nil && allowed == indexed ? nil : allowed.sorted()
            return .run(plan: plan, allowed: allowed, filter: filter)
        }
    }

    enum Admission: Sendable {
        case hits([Hit])
        case invalidQuery
        case run(plan: EntryQuery.Plan, allowed: Set<String>, filter: [String]?)
    }

    static func liveArchivePaths(_ paths: Set<String>) async -> Set<String> {
        await OwnedTask.value(priority: .utility) {
            let fileManager = FileManager.default
            return Set(paths.filter { fileManager.fileExists(atPath: $0) })
        }
    }

    protocol Store: Sendable {
        @discardableResult
        func replaceArchive(_ archive: URL, records: [Record]) async -> Bool

        @discardableResult
        func removeAll() async -> Bool

        @discardableResult
        func replaceAll(_ groups: [(archive: URL, records: [Record])]) async -> Bool

        func archiveCount() async -> Int

        func dump() async -> [(archive: URL, records: [Record])]

        func search(_ query: String, limit: Int, archives: [String]?) async -> SearchOutcome

        func reclassify(_ classifier: EntryType.Classifier) async
    }

    public final class Router: Sendable {
        public static let shared = Router()

        private let database: Database
        private let mapped: Mapped
        private let selected: Locked<Backend>
        private let writes = AsyncMutex()

        private convenience init() {
            let directory = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
            ).first ?? FileManager.default.temporaryDirectory
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.init(directory: directory)
        }

        init(
            directory: URL,
            backend: Backend = .database,
            classifier: EntryType.Classifier = .system,
        ) {
            database = Database(
                url: directory.appending(path: "entry-index.sqlite", directoryHint: .notDirectory),
                classifier: classifier,
            )
            mapped = Mapped(
                url: directory.appending(path: "entry-index.bin", directoryHint: .notDirectory),
                classifier: classifier,
            )
            selected = Locked(backend)
        }

        private var backend: Backend {
            selected.withLock { $0 }
        }

        private var store: any Store {
            backendStore(backend)
        }

        private func backendStore(_ backend: Backend) -> any Store {
            switch backend {
            case .database:
                database

            case .mapped:
                mapped
            }
        }

        public func adopt(_ backend: Backend) {
            selected.withLock { $0 = backend }
        }

        public func select(_ backend: Backend) async {
            await writes.withLock {
                guard backend != self.backend else { return }

                let groups = await store.dump()
                guard await backendStore(backend).replaceAll(groups) else {
                    Logs.emit(
                        "index.backend.select.failed",
                        category: .app,
                        level: .notice,
                        message: "The destination index refused the migration",
                        fields: ["backend": .text(backend.rawValue)],
                    )
                    return
                }

                selected.withLock { $0 = backend }
            }
        }

        public func applyRules(_ rules: [Rules.Rule]) async {
            await writes.withLock {
                let classifier = EntryType.Classifier(rules: rules)
                await database.reclassify(classifier)
                await mapped.reclassify(classifier)
            }
        }

        public func replaceArchive(_ archive: URL, records: [Record]) async {
            await writes.withLock {
                let stored = await store.replaceArchive(archive, records: records)
                guard stored else {
                    Logs.emit(
                        "index.archive.write.failed",
                        category: .app,
                        level: .notice,
                        message: "The entry index refused an archive",
                        fields: ["archive": .text(archive.fileSystemPath)],
                    )
                    return
                }
            }
        }

        public func archiveCount() async -> Int {
            await store.archiveCount()
        }

        public func search(
            _ query: String,
            limit: Int = 100,
            archives: [String]? = nil,
        ) async -> SearchOutcome {
            await store.search(query, limit: limit, archives: archives)
        }
    }

    // swiftlint:disable:next prefer_self_in_static_references
    @Client
    public struct Client: Sendable {
        public var index: @Sendable (URL, [Record]) async -> Void
        public var scopedSearch: @Sendable (String, Int, [String]?) async -> SearchOutcome
        public var archiveCount: @Sendable () async -> Int

        public static let liveValue = Self(
            index: { await EntryIndex.Router.shared.replaceArchive($0, records: $1) },
            scopedSearch: { await EntryIndex.Router.shared.search($0, limit: $1, archives: $2) },
            archiveCount: { await EntryIndex.Router.shared.archiveCount() },
        )
    }
}
