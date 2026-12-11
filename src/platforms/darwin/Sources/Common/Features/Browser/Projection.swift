import Backend
import Design
import Foundation
import Macros
import Shared
import SwiftUI

#if canImport(AppKit)
    import AppKit
#endif

struct Revisioned<Value> {
    var revision: Int
    var value: Value
}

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

struct TreeInput: Equatable {
    var revision: Int
    var showsHiddenFiles: Bool
    var matcher: BrowserSearchMatcher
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
        return Self(nodes: Tree.filtered(roots, showsHiddenFiles: showsHiddenFiles) {
            matcher.admits($0, scores: scores)
        })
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

enum NodeSorting {
    static func comparator(
        key: Sort.Key,
        ascending: Bool,
        groupsDirectoriesFirst: Bool,
    ) -> (Node, Node) -> Bool {
        let ordering: (Node, Node) -> Bool = Sort.Order.comparator(
            key,
            ascending: ascending,
            name: \.name,
            size: \.size,
            modificationTime: \.modificationTime,
            kind: \.kind,
            compressedSize: \.compressedSize,
        )
        guard groupsDirectoriesFirst else { return ordering }

        return Sort.Order.groupingDirectoriesFirst(isDirectory: \.isDirectory, then: ordering)
    }
}

#if canImport(AppKit)
    extension NSView {
        static func firstTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView {
                return table
            }

            for subview in view.subviews {
                if let found = firstTable(in: subview) {
                    return found
                }
            }
            return nil
        }

        var isHostingView: Bool {
            String(describing: type(of: self)).hasPrefix("NSHostingView")
        }
    }
#endif

private func archiveRootTitle(_ archiveName: String?) -> String {
    archiveName ?? #localized("sheet.archive")
}

private func archivePathValue(archiveName: String?, pathComponents: [String]) -> String {
    ([archiveRootTitle(archiveName)] + pathComponents).joined(separator: " / ")
}

#if canImport(AppKit)
    struct BrowserPathControl: NSViewRepresentable {
        let pathComponents: [String]
        let archiveName: String?
        let onNavigate: ([String]) -> Void

        func makeNSView(context: Context) -> NSPathControl {
            let control = NSPathControl()
            control.pathStyle = .standard
            control.backgroundColor = .clear
            control.isEditable = false
            control.target = context.coordinator
            control.action = #selector(Coordinator.pathControlClicked(_:))
            updatePath(control)
            return control
        }

        func updateNSView(_ control: NSPathControl, context _: Context) {
            updatePath(control)
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onNavigate: onNavigate)
        }

        private func updatePath(_ control: NSPathControl) {
            var items: [NSPathControlItem] = []

            let root = NSPathControlItem()
            root.title = archiveRootTitle(archiveName)
            items.append(root)

            for component in pathComponents {
                let item = NSPathControlItem()
                item.title = component
                items.append(item)
            }

            control.pathItems = items
            control.setAccessibilityLabel(#localized("browser.path"))
            control.setAccessibilityValue(
                archivePathValue(archiveName: archiveName, pathComponents: pathComponents),
            )
        }

        @MainActor
        @MemberwiseInit
        final class Coordinator: NSObject {
            let onNavigate: ([String]) -> Void

            @objc
            func pathControlClicked(_ sender: NSPathControl) {
                guard let clickedItem = sender.clickedPathItem,
                      let index = sender.pathItems.firstIndex(where: { $0 === clickedItem })
                else { return }

                if index == 0 {
                    onNavigate([])
                } else {
                    onNavigate(Array(sender.pathItems.prefix(index + 1)).dropFirst().map(\.title))
                }
            }
        }
    }
#else
    struct BrowserPathControl: View {
        let pathComponents: [String]
        let archiveName: String?
        let onNavigate: ([String]) -> Void

        var body: some View {
            ScrollView(.horizontal) {
                HStack(spacing: Dimensions.Layout.compact) {
                    pathButton(title: archiveRootTitle(archiveName), components: [])
                    ForEach(Array(pathComponents.enumerated()), id: \.offset) { index, component in
                        Image(systemName: "chevron.compact.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        pathButton(
                            title: component,
                            components: Array(pathComponents.prefix(index + 1)),
                        )
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(#localized("browser.path"))
            .accessibilityValue(
                archivePathValue(archiveName: archiveName, pathComponents: pathComponents),
            )
        }

        private func pathButton(title: String, components: [String]) -> some View {
            Button(title) { onNavigate(components) }
                .buttonStyle(.plain)
                .lineLimit(1)
        }
    }
#endif
