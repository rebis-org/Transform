public import Foundation
import Macros
import Substrate

public enum Workflow: String, Codable, Hashable, Sendable {
    case archive = "createArchive"
    case browseArchive = "browseArchive"
    case unarchive = "extractArchive"
    case compress = "compressFile"
    case decompress = "decompressFile"

    public enum Category: Sendable {
        case archive
        case singleFile
    }

    private static let categories: [Self: Category] = [
        .archive: .archive,
        .browseArchive: .archive,
        .unarchive: .archive,
        .compress: .singleFile,
        .decompress: .singleFile,
    ]

    public var category: Category {
        Self.categories[self] ?? .singleFile
    }

    public var isSingleFile: Bool {
        category == .singleFile
    }
}

@MemberwiseInit
public struct OperationSpec: Hashable, Sendable {
    public let action: ActionRequest
    public let menuLabelKey: String?
    public let tooltipKey: String?
    public let symbol: String

    public var label: String {
        "operation.\(action.rawValue)"
    }
}

public enum OperationTable {
    public static let rows: [OperationSpec] = [
        OperationSpec(
            action: .decompress,
            menuLabelKey: nil,
            tooltipKey: "command.decompressSingleCompressedFile",
            symbol: "square.and.arrow.up",
        ),
        OperationSpec(
            action: .unarchive,
            menuLabelKey: nil,
            tooltipKey: "command.unarchiveDestinationFolder",
            symbol: "tray.and.arrow.up",
        ),
        OperationSpec(
            action: .compress,
            menuLabelKey: "common.compress",
            tooltipKey: "command.compressSingleFile",
            symbol: "square.and.arrow.down",
        ),
        OperationSpec(
            action: .archive,
            menuLabelKey: "common.archive",
            tooltipKey: "command.createArchiveSelectedSources",
            symbol: "tray.and.arrow.down",
        ),
    ]

    public static func spec(for action: ActionRequest) -> OperationSpec? {
        rows.first { $0.action == action }
    }
}

@MemberwiseInit
public struct ActionMenuRow: Hashable, Sendable {
    public let message: String
    public let action: ActionRequest
    public let asksForDestination: Bool
    public let titleKey: String
}

extension ActionMenuRow {
    public var title: String {
        Localization.string(titleKey)
    }
}

public enum ActionMenu {
    public static let rows: [ActionMenuRow] = OperationTable.rows.flatMap(rows(for:))

    private struct Placement {
        let suffix: String
        let asksForDestination: Bool
        let keySuffix: String
    }

    private static let placements: [Placement] = [
        Placement(suffix: "Here", asksForDestination: false, keySuffix: "here"),
        Placement(suffix: "To", asksForDestination: true, keySuffix: "to"),
    ]

    public static func rows(for spec: OperationSpec) -> [ActionMenuRow] {
        placements.map { placement in
            ActionMenuRow(
                message: "\(spec.action.rawValue)\(placement.suffix)",
                action: spec.action,
                asksForDestination: placement.asksForDestination,
                titleKey: "menu.\(spec.action.rawValue).\(placement.keySuffix)",
            )
        }
    }

    public static func row(named message: some StringProtocol) -> ActionMenuRow? {
        let name = String(message)
        return rows.first { $0.message == name }
    }

    public static func row(at index: Int) -> ActionMenuRow? {
        if rows.indices.contains(index) { rows[index] } else { nil }
    }

    public static func index(of row: ActionMenuRow) -> Int? {
        rows.firstIndex(of: row)
    }
}

extension EntryIndex {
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
