public import Foundation
import Macros

@MemberwiseInit
public struct Node: Hashable, Sendable {
    public var entry: Entry
    public var ordinal: UInt64?
    public var children: [Self] = []
    public var containerArchiveData: Data?
    public var containerArchiveFormat: Format?

    public init(
        name: String,
        path: String,
        kind: StdKitArchiveEntryKind? = nil,
        isDirectory: Bool,
        isHidden: Bool,
        size: UInt64? = nil,
        compressedSize: UInt64? = nil,
        ordinal: UInt64? = nil,
        modificationTime: UInt64? = nil,
        children: [Self] = [],
        containerArchiveData: Data? = nil,
        containerArchiveFormat: Format? = nil,
    ) {
        self.init(
            entry: Entry(
                path: path,
                name: name,
                kind: kind,
                isDirectory: isDirectory,
                isHidden: isHidden,
                size: size,
                compressedSize: compressedSize,
                modificationTime: modificationTime,
            ),
            ordinal: ordinal,
            children: children,
            containerArchiveData: containerArchiveData,
            containerArchiveFormat: containerArchiveFormat,
        )
    }

    public var name: String { entry.name }
    public var path: String { entry.path }
    public var kind: StdKitArchiveEntryKind? { entry.kind }
    public var isDirectory: Bool { entry.isDirectory }
    public var isHidden: Bool { entry.isHidden }
    public var size: UInt64? { entry.size }
    public var compressedSize: UInt64? { entry.compressedSize }
    public var modificationTime: UInt64? { entry.modificationTime }

    public var isArchiveEntry: Bool {
        fileFormat != nil
    }

    public var fileFormat: Format? {
        guard !isDirectory else { return nil }

        let format = Format(url: URL(filePath: name, directoryHint: .notDirectory))
        return format?.isContainer == true ? format : nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.path == rhs.path
    }

    public func hash(into hasher: inout Swift.Hasher) {
        hasher.combine(path)
    }

    public func withChildren(_ children: [Self]) -> Self {
        var copy = self
        copy.children = children
        return copy
    }

    public func first(where predicate: (Self) -> Bool) -> Self? {
        if predicate(self) {
            return self
        }
        return Self.first(in: children, where: predicate)
    }

    public static func first(in nodes: [Self], where predicate: (Self) -> Bool) -> Self? {
        for node in nodes {
            if let found = node.first(where: predicate) {
                return found
            }
        }
        return nil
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

    fileprivate enum Projection {
        case row
        case node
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
        self.init(
            from: listed.enumerated().map { Row(entry: $0.element, ordinal: UInt64($0.offset)) },
            containerArchiveData: containerArchiveData,
            containerArchiveFormat: containerArchiveFormat,
        )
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

private struct RecordFields {
    let size: UInt64?
    let compressedSize: UInt64?
    let modificationTime: UInt64?
}

extension Listing.Record {
    func entry(for projection: Listing.Projection) -> Entry {
        let fields = switch projection {
        case .row:
            RecordFields(
                size: isDirectory ? size.value : lastExact?.size,
                compressedSize: isDirectory ? compressed.value : lastExact?.compressedSize,
                modificationTime: modification,
            )

        case .node:
            RecordFields(
                size: isDirectory ? nil : lastExact?.size,
                compressedSize: isDirectory ? nil : lastExact?.compressedSize,
                modificationTime: isDirectory ? lastExact?.modificationTime : modification,
            )
        }
        return Entry(
            path: path,
            name: name,
            kind: lastExact?.kind,
            isDirectory: isDirectory,
            isHidden: ArchiveEntryVisibility.isHiddenName(name),
            size: fields.size,
            compressedSize: fields.compressedSize,
            modificationTime: fields.modificationTime,
        )
    }
}

extension StdKitListedEntry {
    public var isDirectoryEntry: Bool {
        isDirectory == true || kind == .directory
    }
}

public enum Tree {
    @MemberwiseInit
    public struct Summary: Equatable, Sendable {
        public var fileCount: Int
        public var folderCount: Int
        public var totalSize: UInt64?
    }

    public static func filtered(
        _ nodes: [Node],
        showsHiddenFiles: Bool,
        matches: (String) -> Bool,
    ) -> [Node] {
        let visible = showsHiddenFiles ? nodes : nodes.filter { !ArchiveEntryVisibility.isHiddenName($0.name) }
        return visible.compactMap { node in
            let filteredChildren = filtered(node.children, showsHiddenFiles: showsHiddenFiles, matches: matches)
            guard matches(node.name) || !filteredChildren.isEmpty else { return nil }

            return node.withChildren(filteredChildren)
        }
    }

    public static func node(path: String, in nodes: [Node]) -> Node? {
        Node.first(in: nodes) { $0.path == path }
    }

    public static func node(id: ArchiveEntryID, in nodes: [Node]) -> Node? {
        Node.first(in: nodes) { ArchiveEntryID($0.path) == id }
    }

    @discardableResult
    public static func replaceNode(path: String, in nodes: inout [Node], with newNode: Node) -> Bool {
        if let index = nodes.firstIndex(where: { $0.path == path }) {
            nodes[index] = newNode
            return true
        }
        for index in nodes.indices where replaceNode(path: path, in: &nodes[index].children, with: newNode) {
            return true
        }
        return false
    }

    public static func names(in nodes: [Node]) -> [String] {
        var names: [String] = []
        var stack = nodes
        while let node = stack.popLast() {
            names.append(node.name)
            stack.append(contentsOf: node.children)
        }
        return names
    }

    public static func summary(_ nodes: [Node]) -> Summary {
        var accumulator = SummaryAccumulator()
        walk(nodes) { node, _ in accumulator.add(isDirectory: node.isDirectory, size: node.size) }
        return accumulator.summary
    }

    public static func summary(_ rows: [Listing.Row]) -> Summary {
        var accumulator = SummaryAccumulator()
        for row in rows {
            accumulator.add(isDirectory: row.entry.isDirectoryEntry, size: row.entry.size)
        }
        return accumulator.summary
    }

    public static func expansionPlan(
        _ nodes: [Node],
        depth: Int? = nil,
        where predicate: (Node) -> Bool,
    ) -> [Node] {
        var plan: [Node] = []
        walk(nodes) { node, level in
            if depth.map({ level < $0 }) ?? true, predicate(node) {
                plan.append(node)
            }
        }
        return plan
    }

    private static func walk(_ nodes: [Node], depth: Int = 0, visit: (Node, Int) -> Void) {
        for node in nodes {
            visit(node, depth)
            walk(node.children, depth: depth + 1, visit: visit)
        }
    }

    private struct SummaryAccumulator {
        var fileCount = 0
        var folderCount = 0
        var totalSize: UInt64? = 0

        mutating func add(isDirectory: Bool, size: UInt64?) {
            if isDirectory {
                folderCount += 1
            } else {
                fileCount += 1
                totalSize = totalSize.addingClamped(size)
            }
        }

        var summary: Summary {
            Summary(fileCount: fileCount, folderCount: folderCount, totalSize: totalSize)
        }
    }
}

public enum ArchiveItemIndex {
    public static func make<Value, Key: Hashable>(
        listing: [Value],
        keyedBy key: KeyPath<Value, Key>,
    ) -> (items: [Key: Value], duplicateCount: Int) {
        var items: [Key: Value] = [:]
        var duplicateCount = 0
        for value in listing {
            let key = value[keyPath: key]
            if items[key] == nil {
                items[key] = value
            } else {
                duplicateCount += 1
            }
        }
        return (items, duplicateCount)
    }
}
