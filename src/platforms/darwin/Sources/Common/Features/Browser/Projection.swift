import Backend
import Foundation
import Shared

struct ModProjection: Equatable, Sendable {
    var decisions: [ArchiveEntryID: ModsClient.Decision] = [:]
    var revision = 0

    var hasRank: Bool {
        decisions.values.contains { $0.rank != nil }
    }

    func apply(_ entries: [Entry]) -> [Entry] {
        guard !decisions.isEmpty else { return entries }

        var visible: [Entry] = []
        visible.reserveCapacity(entries.count)
        for entry in entries {
            guard let decision = decisions[entry.id] else {
                visible.append(entry)
                continue
            }
            guard !decision.hidden else { continue }

            var decorated = entry
            decorated.displayLabel = decision.label
            decorated.displaySymbol = decision.symbol
            decorated.displayBadge = decision.badge
            decorated.displayAccent = decision.accent
            visible.append(decorated)
        }

        guard hasRank else { return visible }

        return visible
            .enumerated()
            .sorted { lhs, rhs in
                let left = decisions[lhs.element.id]?.rank ?? Int.max
                let right = decisions[rhs.element.id]?.rank ?? Int.max
                if left != right { return left < right }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

struct TreeProjection: Sendable {
    var nodes: [Node] = []
    private var byPath: [String: Node] = [:]

    init(nodes: [Node]) {
        self.nodes = nodes
        var index: [String: Node] = [:]
        var stack = nodes
        while let node = stack.popLast() {
            index[node.path] = node
            stack.append(contentsOf: node.children)
        }
        byPath = index
    }

    func node(for id: ArchiveEntryID) -> Node? {
        byPath[id.rawValue]
    }

    func node(at path: String) -> Node? {
        byPath[path]
    }

    static func make(
        roots: borrowing [Node],
        showsHiddenFiles: Bool,
        matcher: BrowserSearchMatcher,
    ) -> Self {
        guard !roots.isEmpty else { return Self(nodes: []) }

        let scores = matcher.isEmpty ? [:] : matcher.scoreTable(for: Tree.names(in: roots))

        func visible(_ nodes: [Node]) -> [Node] {
            var result: [Node] = []
            result.reserveCapacity(nodes.count)
            for raw in nodes {
                var node = raw
                if !showsHiddenFiles, node.isHidden { continue }

                let children = visible(raw.children)
                node.children = children

                if node.isDirectory {
                    let nameMatches = matcher.admits(node.name, scores: scores)
                    guard !children.isEmpty || nameMatches else { continue }
                } else if !matcher.admits(node.name, scores: scores) {
                    continue
                }
                result.append(node)
            }
            return result
        }

        return Self(nodes: visible(roots))
    }
}

struct DisplayInput: Equatable {
    var listingRevision: Int
    var listingIndexRevision: Int
    var pathComponents: [String]
    var sortKey: Sort.Key
    var sortAscending: Bool
    var showsHiddenFiles: Bool
    var groupsDirectoriesFirst: Bool
    var query: BrowserQuery
    var ranks: Int
    var mods: Int

    var preferences: Entry.DisplayPreferences {
        Entry.DisplayPreferences(
            sortKey: sortKey,
            sortAscending: sortAscending,
            showsHiddenFiles: showsHiddenFiles,
            groupsDirectoriesFirst: groupsDirectoriesFirst,
        )
    }
}

enum DisplayProjection {
    static func entries(
        listing: Listing?,
        fallback: [StdKitListedEntry],
        input: DisplayInput,
        ranks: RankTable,
        mods: ModProjection,
        now: Date,
    ) -> KeyedArray<Entry> {
        let query = input.query
        let rows: [Entry] = if let listing {
            listing.rows(at: input.pathComponents, preferences: input.preferences)
        } else {
            Listing.rows(from: fallback, at: input.pathComponents, preferences: input.preferences)
        }

        let scores: [String: Double] = if query.matcher.isEmpty {
            [:]
        } else if let scanned = ranks.scores(for: query.matcher, listingRevision: input.listingRevision) {
            scanned
        } else {
            query.matcher.scoreTable(for: rows.map(\.name))
        }

        let matched = rows.filter { query.admits($0, scores: scores, now: now) }
        let decorated = mods.apply(matched)
        guard !query.matcher.isEmpty else { return KeyedArray(uniqueElements: decorated) }

        return KeyedArray(
            uniqueElements: BrowserSearchMatcher.ranked(
                decorated,
                scores: decorated.map { scores[$0.name] },
            ),
        )
    }
}

final class Memoized<Input: Equatable, Output> {
    private var cache: (input: Input, output: Output)?

    func value(for input: Input, produce: (Input) -> Output) -> Output {
        if let cache, cache.input == input {
            return cache.output
        }
        let output = produce(input)
        cache = (input, output)
        return output
    }
}

struct NameTable: Equatable {
    var revision: Int
    var names: [String]

    static func make(from entries: [StdKitListedEntry], revision: Int) -> Self {
        var seen = Set<String>()
        var names: [String] = []
        names.reserveCapacity(entries.count)
        for entry in entries {
            let name = ArchivePath.name(of: entry.name)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }

            names.append(name)
        }
        return Self(revision: revision, names: names)
    }
}

struct TotalSize: Equatable {
    var revision: Int
    var value: UInt64?

    static func make(from entries: [StdKitListedEntry], revision: Int) -> Self {
        var total: UInt64? = 0
        for entry in entries where !entry.isDirectoryEntry {
            total = total.addingClamped(entry.size)
        }
        return Self(revision: revision, value: total)
    }
}
