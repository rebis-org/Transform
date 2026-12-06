public import Foundation
import Macros

public struct Listing: Sendable {
    @MemberwiseInit
    public struct Row: Equatable, Sendable {
        public var entry: StdKitListedEntry
        public var ordinal: UInt64
    }

    fileprivate struct Sum: Sendable {
        private var total: UInt64 = 0
        private var known = false
        private var unknown = false

        mutating func replace(_ value: UInt64?) {
            total = 0
            known = false
            unknown = false
            add(value)
        }

        mutating func add(_ value: UInt64?) {
            guard let value else {
                unknown = true
                return
            }

            total = total.addingClamped(value)
            known = true
        }

        var value: UInt64? {
            if unknown || !known { nil } else { total }
        }
    }

    fileprivate struct Record: Sendable {
        let path: String
        let name: String
        var isDirectory = false
        var lastExact: StdKitListedEntry?
        var ordinal: UInt64?
        var size = Sum()
        var compressed = Sum()
        var modification: UInt64?
        var isHiddenPath = false
        var children: [Int] = []

        mutating func accept(
            _ entry: StdKitListedEntry,
            ordinal: UInt64?,
            exact: Bool,
            directory: Bool,
        ) {
            modification = Self.later(modification, entry.modificationTime)
            if exact {
                if isDirectory || directory {
                    if !directory || entry.size != nil {
                        size.add(entry.size)
                    }
                    if !directory || entry.compressedSize != nil {
                        compressed.add(entry.compressedSize)
                    }
                } else {
                    size.replace(entry.size)
                    compressed.replace(entry.compressedSize)
                }
                if directory { isDirectory = true }
                lastExact = entry
                self.ordinal = ordinal
            } else {
                isDirectory = true
                size.add(entry.size)
                compressed.add(entry.compressedSize)
            }
        }

        private static func later(_ lhs: UInt64?, _ rhs: UInt64?) -> UInt64? {
            switch (lhs, rhs) {
            case (nil, nil):
                nil

            case (let value?, nil):
                value

            case (nil, let value?):
                value

            case let (left?, right?):
                max(left, right)
            }
        }
    }

    private var records: [Record] = [
        Record(path: "", name: "", isDirectory: true),
    ]
    private var indexes: [String: Int] = ["": 0]
    private let containerArchiveData: Data?
    private let containerArchiveFormat: Format?

    public init(
        from listed: [StdKitListedEntry],
        containerArchiveData: Data? = nil,
        containerArchiveFormat: Format? = nil,
    ) {
        self.containerArchiveData = containerArchiveData
        self.containerArchiveFormat = containerArchiveFormat
        for (offset, entry) in listed.enumerated() {
            ingest(entry, ordinal: UInt64(offset))
        }
    }

    public init(
        from rows: [Row],
        containerArchiveData: Data? = nil,
        containerArchiveFormat: Format? = nil,
    ) {
        self.containerArchiveData = containerArchiveData
        self.containerArchiveFormat = containerArchiveFormat
        for row in rows {
            ingest(row.entry, ordinal: row.ordinal)
        }
    }

    public func rows(
        at pathComponents: [String],
        preferences: Entry.DisplayPreferences,
    ) -> [Entry] {
        guard let index = indexes[ArchivePath.join(pathComponents)] else { return [] }

        return Self.finish(
            records[index].children.map { records[$0] },
            preferences: preferences,
        )
    }

    public func nodes(
        sort: ((Node, Node) -> Bool)? = nil,
        showsHiddenFiles: Bool = true,
    ) -> [Node] {
        let ordering = sort.map {
            Sort.Order.tied($0, path: \Node.path)
        } ?? Sort.Order.natural(name: \Node.name, path: \Node.path)
        return build(index: 0, ordering: ordering, showsHiddenFiles: showsHiddenFiles)
    }

    public static func rows(
        from listed: [StdKitListedEntry],
        at pathComponents: [String],
        preferences: Entry.DisplayPreferences,
    ) -> [Entry] {
        Self(from: listed).rows(at: pathComponents, preferences: preferences)
    }

    public static func pairs(
        from rows: [Row],
        showsHiddenFiles: Bool,
        sort: @escaping (Row, Row) -> Bool,
    ) -> [Row] {
        let visible = showsHiddenFiles
            ? rows
            : rows.filter { !ArchiveEntryVisibility.isHiddenPath($0.entry.name) }
        return visible.sorted { lhs, rhs in
            if sort(lhs, rhs) { return true }
            if sort(rhs, lhs) { return false }
            if lhs.entry.name != rhs.entry.name { return lhs.entry.name < rhs.entry.name }
            return lhs.ordinal < rhs.ordinal
        }
    }

    private mutating func ingest(_ entry: StdKitListedEntry, ordinal: UInt64) {
        let components = ArchivePath.components(of: entry.name)
        guard !components.isEmpty else { return }

        let directory = entry.isDirectoryEntry
        var parent = 0
        var path = ""
        var hidden = false
        for (index, name) in components.enumerated() {
            path = path.isEmpty ? name : path + "/" + name
            hidden = hidden || ArchiveEntryVisibility.isHiddenName(name)
            let current: Int
            if let existing = indexes[path] {
                current = existing
            } else {
                current = records.count
                indexes[path] = current
                records.append(Record(path: path, name: name, isHiddenPath: hidden))
                records[parent].children.append(current)
            }
            records[current].accept(
                entry,
                ordinal: ordinal,
                exact: index == components.count - 1,
                directory: directory,
            )
            parent = current
        }
    }

    fileprivate enum Projection {
        case row
        case node
    }

    private func build(
        index: Int,
        ordering: (Node, Node) -> Bool,
        showsHiddenFiles: Bool,
    ) -> [Node] {
        records[index].children.compactMap { child in
            let record = records[child]
            if !showsHiddenFiles, record.isHiddenPath { return nil }

            return Node(
                entry: record.entry(for: .node),
                ordinal: record.isDirectory ? nil : record.ordinal,
                children: build(index: child, ordering: ordering, showsHiddenFiles: showsHiddenFiles),
                containerArchiveData: containerArchiveData,
                containerArchiveFormat: containerArchiveFormat,
            )
        }
        .sorted(by: ordering)
    }

    private static func finish(
        _ records: [Record],
        preferences: Entry.DisplayPreferences,
    ) -> [Entry] {
        let entries = records.map { $0.entry(for: .row) }
        let visible = preferences.showsHiddenFiles ? entries : entries.filter { !$0.isHidden }
        let ordering = Sort.Order.tied(
            Sort.Order.comparator(
                preferences.sortKey,
                ascending: preferences.sortAscending,
                name: \Entry.name,
                size: \Entry.size,
                modificationTime: \Entry.modificationTime,
                kind: \Entry.kind,
                compressedSize: \Entry.compressedSize,
            ),
            path: \Entry.path,
        )
        return visible.sorted(
            by: preferences.groupsDirectoriesFirst
                ? Sort.Order.groupingDirectoriesFirst(isDirectory: \.isDirectory, then: ordering)
                : ordering,
        )
    }
}

extension Listing.Record {
    func entry(for projection: Listing.Projection) -> Entry {
        let projectedSize: UInt64? = switch projection {
        case .row:
            isDirectory ? size.value : lastExact?.size

        case .node:
            isDirectory ? nil : lastExact?.size
        }
        let projectedCompressedSize: UInt64? = switch projection {
        case .row:
            isDirectory ? compressed.value : lastExact?.compressedSize

        case .node:
            isDirectory ? nil : lastExact?.compressedSize
        }
        let projectedModificationTime: UInt64? = switch projection {
        case .row:
            modification

        case .node:
            isDirectory ? lastExact?.modificationTime : modification
        }

        return Entry(
            path: path,
            name: name,
            kind: lastExact?.kind,
            isDirectory: isDirectory,
            isHidden: ArchiveEntryVisibility.isHiddenName(name),
            size: projectedSize,
            compressedSize: projectedCompressedSize,
            modificationTime: projectedModificationTime,
        )
    }
}

extension StdKitListedEntry {
    public var isDirectoryEntry: Bool {
        isDirectory == true || kind == .directory
    }
}

extension Node {
    public init(_ row: Listing.Row) {
        let path = ArchivePath.normalized(row.entry.name)
        let name = ArchivePath.name(of: path)
        let directory = row.entry.isDirectoryEntry
        self.init(
            name: name,
            path: path,
            kind: row.entry.kind,
            isDirectory: directory,
            isHidden: ArchiveEntryVisibility.isHiddenName(name),
            size: directory ? nil : row.entry.size,
            compressedSize: directory ? nil : row.entry.compressedSize,
            ordinal: directory ? nil : row.ordinal,
            modificationTime: row.entry.modificationTime,
        )
    }
}
