import Macros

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
        var stack = nodes
        while let node = stack.popLast() {
            accumulator.add(isDirectory: node.isDirectory, size: node.size)
            stack.append(contentsOf: node.children)
        }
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
        func walk(_ nodes: [Node], level: Int) {
            for node in nodes {
                let withinDepth = depth.map { level < $0 } ?? true
                if withinDepth, predicate(node) {
                    plan.append(node)
                }
                walk(node.children, level: level + 1)
            }
        }
        walk(nodes, level: 0)
        return plan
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
