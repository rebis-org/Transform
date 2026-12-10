import Backend
import Design
import Foundation
import Shared
import SwiftUI

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

struct BrowserOutline: View {
    let model: BrowserModel
    @State private var collapsedPaths: Set<String> = []
    @State private var expandedPaths: Set<String> = []
    @State private var expansionSignature = ""

    var body: some View {
        let defaults = model.defaultExpandedPaths(depth: Int(model.preferences.defaultExpansionDepth))
        Group {
            if model.preferences.allowsMultipleSelection {
                list(selection: multiSelectionBinding, defaults: defaults)
            } else {
                list(selection: selectionBinding, defaults: defaults)
            }
        }
        .onChange(of: expansionPlanSignature, initial: true) { _, signature in
            guard expansionSignature != signature else { return }

            expansionSignature = signature
            collapsedPaths.removeAll()
            expandedPaths.removeAll()
        }
        .onKeyPress(.return) {
            guard let selectedNode, selectedNode.isDirectory else { return .ignored }

            model.open(selectedNode.entry)
            return .handled
        }
        .browserSelectionKeys(model: model)
    }

    private var expansionPlanSignature: String {
        "\(model.visibleTreeRevision):\(model.preferences.defaultExpansionDepth):\(model.state.archiveURL?.absoluteString ?? "")"
    }

    private func list(selection: Binding<ArchiveEntryID?>, defaults: Set<String>) -> some View {
        List(selection: selection) {
            ForEach(model.visibleTreeNodes, id: \.path) { node in
                outlineRow(node, level: 0, defaults: defaults)
            }
        }
        .listStyle(.plain)
    }

    private func list(selection: Binding<Set<ArchiveEntryID>>, defaults: Set<String>) -> some View {
        List(selection: selection) {
            ForEach(model.visibleTreeNodes, id: \.path) { node in
                outlineRow(node, level: 0, defaults: defaults)
            }
        }
        .listStyle(.plain)
    }

    @ContentBuilder
    private func outlineRow(_ node: Node, level: Int, defaults: Set<String>) -> some View {
        if node.children.isEmpty {
            row(node, level: level)
                .tag(node.entry.id)
        } else {
            let expansion = isExpanded(node, defaults: defaults)
            ExpandableSection(isExpanded: expansion) {
                row(node, level: level)
            } content: {
                if expansion.wrappedValue {
                    ForEach(node.children, id: \.path) { child in
                        outlineRow(child, level: level + 1, defaults: defaults)
                    }
                }
            }
            .tag(node.entry.id)
        }
    }

    private func row(_ node: Node, level: Int) -> some View {
        EntryRow(
            entry: node.entry,
            highlighted: model.highlightedName(node.entry.displayTitle),
            showsSize: model.preferences.showsSizeColumn,
            indentation: CGFloat(level) * CGFloat(model.preferences.outlineIndentationPerLevel),
        )
        .entryMenu(model, node.entry)
        .entryDoubleClick(model, node.entry)
    }

    private func isExpanded(_ node: Node, defaults: Set<String>) -> Binding<Bool> {
        Binding(
            get: {
                expandedPaths.contains(node.path)
                    || (!collapsedPaths.contains(node.path) && defaults.contains(node.path))
            },
            set: { expanded in
                if expanded {
                    collapsedPaths.remove(node.path)
                    expandedPaths.insert(node.path)
                } else {
                    expandedPaths.remove(node.path)
                    collapsedPaths.insert(node.path)
                }
            },
        )
    }

    private var selectionBinding: Binding<ArchiveEntryID?> {
        Binding(
            get: { model.state.selectedEntry?.id },
            set: { id in
                guard let id, let node = model.node(for: id) else {
                    model.select(nil)
                    return
                }

                model.select(node.entry)
            },
        )
    }

    private var multiSelectionBinding: Binding<Set<ArchiveEntryID>> {
        Binding(
            get: { model.state.selectedEntryIDs },
            set: { ids in
                model.select(entries: ids.compactMap { model.node(for: $0)?.entry })
            },
        )
    }

    private var selectedNode: Node? {
        guard let id = model.state.selectedEntry?.id else { return nil }

        return model.node(for: id)
    }
}
