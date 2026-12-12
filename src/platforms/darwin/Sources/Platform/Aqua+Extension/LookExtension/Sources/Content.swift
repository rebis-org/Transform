import Backend
import Foundation

enum Column: String, CaseIterable, Sendable {
    case path = "path"
    case name = "name"
    case size = "size"
    case timestamp = "timestamp"

    var titleKey: String {
        switch self {
        case .path:
            "common.path"

        case .name:
            "common.name"

        case .size:
            "common.size"

        case .timestamp:
            "preview.column.date"
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .path:
            620

        case .name:
            420

        case .size:
            100

        case .timestamp:
            140
        }
    }

    var minWidth: CGFloat {
        switch self {
        case .name, .path:
            120

        case .size:
            60

        case .timestamp:
            80
        }
    }

    static func columns(for mode: LookExtensionViewMode, precision: TimestampPrecision) -> [Self] {
        let leading: Self = mode == .flat ? .path : .name
        return precision == .hidden ? [leading, .size] : [leading, .size, .timestamp]
    }
}

struct Row: Hashable {
    var node: Node
    let label: String
    var isHidden: Bool

    var children: [Self] {
        node.children.map { Self(node: $0, label: $0.name, isHidden: $0.isHidden) }
    }

    var isDirectory: Bool { node.isDirectory }
    var size: UInt64? { node.size }
    var modificationTime: UInt64? { node.modificationTime }

    func text(for column: Column, preferences: LookExtensionPreferences) -> String {
        switch column {
        case .name, .path:
            label

        case .size:
            isDirectory ? Formatting.notAvailable : Formatting.byteCount(size)

        case .timestamp:
            Formatting.modificationDate(
                modificationTime,
                precision: preferences.timestampPrecision,
                usesSystemFormat: preferences.usesSystemTimestampFormat,
            )
        }
    }

    func showsIcon(for column: Column) -> Bool {
        column == .name || column == .path
    }
}

struct Content {
    let items: [Row]
    let summary: Tree.Summary
}

enum Projection {
    static func content(
        for loaded: Preview,
        preferences: LookExtensionPreferences,
    ) -> Content {
        switch preferences.viewMode {
        case .flat:
            let rows = Listing.pairs(
                from: loaded.entries,
                showsHiddenFiles: preferences.showsHiddenFiles,
                sort: rowSort(preferences),
            )
            let tree = nodesByPath(Listing(from: loaded.entries).nodes())
            let items = rows.map { row in
                let path = normalizedPath(row.entry.name)
                return Row(
                    node: tree[path] ?? Node(row),
                    label: path,
                    isHidden: ArchiveEntryVisibility.isHiddenPath(row.entry.name),
                )
            }
            return Content(items: items, summary: Tree.summary(rows))

        case .hierarchy:
            let nodes = Listing(from: loaded.entries).nodes(
                sort: nodeSort(preferences),
                showsHiddenFiles: preferences.showsHiddenFiles,
            )
            return Content(items: nodes.map(item), summary: Tree.summary(nodes))
        }
    }

    private static func normalizedPath(_ path: String) -> String {
        path.split(separator: "/").joined(separator: "/")
    }

    private static func item(_ node: Node) -> Row {
        Row(node: node, label: node.name, isHidden: node.isHidden)
    }

    private static func nodesByPath(_ nodes: [Node]) -> [String: Node] {
        var byPath: [String: Node] = [:]
        var stack = nodes
        while let node = stack.popLast() {
            byPath[node.path] = node
            stack.append(contentsOf: node.children)
        }
        return byPath
    }

    private static func nodeSort(
        _ preferences: LookExtensionPreferences,
    ) -> (Node, Node) -> Bool {
        Sort.Order.groupingDirectoriesFirst(
            isDirectory: \.isDirectory,
            then: Sort.Order.comparator(
                preferences.sortKey,
                ascending: preferences.sortAscending,
                name: \.name,
                size: \.size,
                modificationTime: \.modificationTime,
            ),
        )
    }

    private static func rowSort(
        _ preferences: LookExtensionPreferences,
    ) -> (Listing.Row, Listing.Row) -> Bool {
        Sort.Order.comparator(
            preferences.sortKey,
            ascending: preferences.sortAscending,
            name: \Listing.Row.entry.name,
            size: \Listing.Row.entry.size,
            modificationTime: \Listing.Row.entry.modificationTime,
        )
    }
}
