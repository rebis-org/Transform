import Backend
import Design
import Foundation
import Macros
import Shared
import SwiftUI

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

struct BrowserList: View {
    let model: BrowserModel

    var body: some View {
        Group {
            #if canImport(AppKit)
                if #available(macOS 14.4, *) {
                    BrowserSwiftUITableView(model: model)
                } else {
                    BrowserCompatibilityList(model: model)
                }
            #else
                if #available(iOS 17.4, *) {
                    BrowserSwiftUITableView(model: model)
                } else {
                    BrowserCompatibilityList(model: model)
                }
            #endif
        }
        .browserSelectionKeys(model: model)
    }
}

@available(macOS 14.4, iOS 17.4, *)
struct BrowserSwiftUITableView: View {
    let model: BrowserModel

    var body: some View {
        #if canImport(AppKit)
            if model.preferences.allowsMultipleSelection {
                table(selection: multiSelectionBinding)
            } else {
                table(selection: selectionBinding)
            }
        #else
            table(selection: selectionBinding)
        #endif
    }

    @TableColumnBuilder<Entry, KeyPathComparator<Entry>> private var columns: some TableColumnContent<Entry, KeyPathComparator<Entry>> {
        if model.preferences.showsNameColumn {
            TableColumn(Text(#localized(BrowserColumn.name.titleKey)), value: \.name) { entry in
                BrowserTableNameCell(model: model, entry: entry)
            }
            .width(ideal: columnWidth(.name))
        }

        if model.preferences.showsSizeColumn {
            TableColumn(Text(#localized(BrowserColumn.size.titleKey)), value: \.sortSize) { entry in
                Entry.ValueCell(BrowserColumn.size.text(for: entry), isHidden: entry.isHidden)
            }
            .width(ideal: columnWidth(.size))
        }

        if model.preferences.showsKindColumn {
            TableColumn(Text(#localized(BrowserColumn.kind.titleKey)), value: \.localizedKindLabel) { entry in
                Entry.ValueCell(BrowserColumn.kind.text(for: entry), isHidden: entry.isHidden)
            }
            .width(ideal: columnWidth(.kind))
        }

        if model.preferences.showsModifiedColumn {
            TableColumn(Text(#localized(BrowserColumn.modified.titleKey)), value: \.sortDate) { entry in
                Entry.ValueCell(BrowserColumn.modified.text(for: entry), isHidden: entry.isHidden)
            }
            .width(ideal: columnWidth(.modified))
        }

        if model.preferences.showsCompressedColumn {
            TableColumn(Text(#localized(BrowserColumn.compressed.titleKey)), value: \.sortCompressedSize) { entry in
                Entry.ValueCell(BrowserColumn.compressed.text(for: entry), isHidden: entry.isHidden)
            }
            .width(ideal: columnWidth(.compressed))
        }
    }

    @TableRowBuilder<Entry> private var rows: some TableRowContent<Entry> {
        ForEach(model.displayEntries) { entry in
            TableRow(entry)
                .contextMenu { EntryContextMenu(menu: model.menu(for: entry)) }
        }
    }

    private func table(selection: Binding<Entry.ID?>) -> some View {
        Table(selection: selection, sortOrder: sortOrderBinding) {
            columns
        } rows: {
            rows
        }
        .background(doubleClickBridge)
        #if !canImport(AppKit)
            .onTapGesture(count: 2) {
                guard let entry = model.state.selectedEntry, entry.isDirectory else { return }

                model.open(entry)
            }
        #endif
    }

    #if canImport(AppKit)
        private func table(selection: Binding<Set<Entry.ID>>) -> some View {
            Table(selection: selection, sortOrder: sortOrderBinding) {
                columns
            } rows: {
                rows
            }
            .background(doubleClickBridge)
        }
    #endif

    private var doubleClickBridge: some View {
        #if canImport(AppKit)
            DoubleClickRowBridge(rows: { model.displayEntries.elements }) { entry in
                guard entry.isDirectory else { return }

                model.open(entry)
            }
        #else
            EmptyView()
        #endif
    }

    private func columnWidth(_ column: BrowserColumn) -> CGFloat? {
        model.preferences.columnWidths[column.id].map { CGFloat($0) }
    }

    #if canImport(AppKit)
        private var multiSelectionBinding: Binding<Set<Entry.ID>> {
            Binding(
                get: { model.state.selectedEntryIDs },
                set: { ids in
                    model.select(entries: model.displayEntries.filter { ids.contains($0.id) })
                },
            )
        }
    #endif

    private var selectionBinding: Binding<Entry.ID?> {
        Binding(
            get: { model.state.selectedEntry?.id },
            set: { id in
                model.select(id.flatMap { model.displayEntries[id: $0] })
            },
        )
    }

    private var sortOrderBinding: Binding<[KeyPathComparator<Entry>]> {
        Binding(
            get: {
                let comparator = model.state.sortKey.column.comparator(
                    order: model.state.sortAscending ? .forward : .reverse,
                )
                return [comparator]
            },
            set: { sortOrder in
                guard !sortOrder.isEmpty,
                      let comparator = sortOrder.first,
                      let column = BrowserColumn.column(for: comparator)
                else { return }

                model.updateSort(key: column.sortKey, ascending: comparator.order == .forward)
            },
        )
    }
}

@available(macOS 14.4, iOS 17.4, *)
private struct BrowserTableNameCell: View {
    let model: BrowserModel
    let entry: Entry
    @State private var isPreviewed = false

    var body: some View {
        Entry.NameCell(entry: entry, highlighted: model.highlightedName(entry.displayTitle))
        #if canImport(AppKit)
            .onHover { hovering in
                isPreviewed = hovering
            }
            .popover(isPresented: $isPreviewed) {
                EntryInspector(model: model, entry: entry)
                    .frame(width: 320, height: 280)
            }
        #endif
    }
}

struct BrowserCompatibilityList: View {
    let model: BrowserModel

    var body: some View {
        List(model.displayEntries) { entry in
            EntryRow(
                entry: entry,
                highlighted: model.highlightedName(entry.displayTitle),
                showsSize: model.preferences.showsSizeColumn,
            )
            .onTapGesture {
                model.select(entry)
            }
            .accessibilityAddTraits(.isButton)
            .entryDoubleClick(model, entry)
            .entryMenu(model, entry)
        }
        .listStyle(.plain)
    }
}

#if canImport(AppKit)
    struct DoubleClickRowBridge<Row: Identifiable>: NSViewRepresentable {
        let rows: () -> [Row]
        let onOpen: (Row) -> Void

        func makeNSView(context: Context) -> DoubleClickFinder {
            let finder = DoubleClickFinder()
            updateNSView(finder, context: context)
            return finder
        }

        func updateNSView(_ finder: DoubleClickFinder, context _: Context) {
            finder.openRow = { index in
                let entries = Array(rows())
                guard index >= 0, index < entries.count else { return }

                onOpen(entries[index])
            }
            finder.attemptInstall()
        }
    }

    final class DoubleClickFinder: NSView {
        var openRow: (Int) -> Void = { _ in }
        private var shim: TargetShim?
        private weak var installedTable: NSTableView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard unsafe window != nil else { return }

            attemptInstall()
        }

        func attemptInstall() {
            guard !installOnBackingTable() else { return }

            DispatchQueue.main.async { [weak self] in
                _ = self?.installOnBackingTable()
            }
        }

        private func installOnBackingTable() -> Bool {
            if let installedTable, unsafe installedTable.window != nil { return true }

            var candidate = unsafe superview
            while let current = candidate, !current.isHostingView {
                candidate = unsafe current.superview
            }
            guard let host = candidate, let table = NSView.firstTable(in: host) else { return false }

            let shim = shim ?? TargetShim(finder: self)
            self.shim = shim
            installedTable = table
            table.target = shim
            table.doubleAction = #selector(TargetShim.didDoubleClick(_:))
            return true
        }

        @MemberwiseInit(access: "internal")
        @objc final class TargetShim: NSObject {
            private weak var finder: DoubleClickFinder?

            @objc @MainActor func didDoubleClick(_ sender: NSTableView) {
                guard let finder else { return }

                finder.openRow(sender.clickedRow >= 0 ? sender.clickedRow : sender.selectedRow)
            }
        }
    }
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
            outlineRows(defaults: defaults)
        }
        .listStyle(.plain)
    }

    private func list(selection: Binding<Set<ArchiveEntryID>>, defaults: Set<String>) -> some View {
        List(selection: selection) {
            outlineRows(defaults: defaults)
        }
        .listStyle(.plain)
    }

    private func outlineRows(defaults: Set<String>) -> some View {
        ForEach(model.visibleTreeNodes, id: \.path) { node in
            outlineRow(node, level: 0, defaults: defaults)
        }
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

@available(macOS 14.4, iOS 17, *)
struct BrowserIcon: View {
    let model: BrowserModel
    @FocusState private var focusedEntryID: ArchiveEntryID?
    @State private var columnCount = 1

    private var spacing: CGFloat { Dimensions.Layout.section }
    private var cellWidth: CGFloat {
        max(Dimensions.BrowserIconCell.width, CGFloat(model.preferences.iconSize) + 32)
    }

    private var cellHeight: CGFloat {
        max(Dimensions.BrowserIconCell.height, CGFloat(model.preferences.iconSize) + 48)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: spacing),
                    count: columnCount,
                ),
                spacing: spacing,
            ) {
                ForEach(model.displayEntries) { entry in
                    IconItem(
                        model: model,
                        entry: entry,
                        highlighted: model.highlightedName(entry.displayTitle),
                        isSelected: model.state.selectedEntry?.id == entry.id,
                        width: cellWidth,
                        height: cellHeight,
                    )
                    .equatable()
                    .focused($focusedEntryID, equals: entry.id)
                    .focusEffectDisabled()
                }
            }
            .padding(Dimensions.Layout.spacious)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            let available = max(0, width - 2 * Dimensions.Layout.spacious)
            columnCount = max(1, Int((available + spacing) / (cellWidth + spacing)))
        }
        .onKeyPress(.leftArrow) {
            moveFocus(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveFocus(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveFocus(by: -columnCount)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveFocus(by: columnCount)
            return .handled
        }
        .onKeyPress(.return) {
            openFocusedEntry()
            return .handled
        }
        .browserSelectionKeys(model: model)
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled()
    }

    private var anchorID: ArchiveEntryID? {
        focusedEntryID ?? model.state.selectedEntry?.id
    }

    private func moveFocus(by offset: Int) {
        let entries = model.displayEntries
        guard !entries.isEmpty else { return }

        let currentIndex = entries.firstIndex { $0.id == anchorID } ?? 0
        let targetIndex = min(max(0, currentIndex + offset), entries.count - 1)
        guard targetIndex != currentIndex else { return }

        let entry = entries[targetIndex]
        focusedEntryID = entry.id
        model.select(entry)
    }

    private func openFocusedEntry() {
        guard let entry = model.displayEntries.first(where: { $0.id == anchorID }),
              entry.isDirectory
        else { return }

        model.open(entry)
    }
}

@available(macOS 14.4, iOS 17, *)
@MemberwiseEquatable
private struct IconItem: View, Equatable {
    @EqualityExcluded let model: BrowserModel
    let entry: Entry
    let highlighted: AttributedString?
    let isSelected: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Button {
            model.select(entry)
        } label: {
            VStack(spacing: Dimensions.Layout.small) {
                Entry.EntryIcon(entry: entry)
                    .font(.system(size: CGFloat(model.preferences.iconSize) * 0.56))

                Entry.NameLabel(entry: entry, highlighted: highlighted)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(width: width, height: height)
            .padding(Dimensions.Layout.small)
            .animatableHighlight(
                isActive: isSelected,
                color: Wash.active,
                opacity: Wash.emphasis,
                shape: RoundedRectangle(cornerRadius: Dimensions.Radius.control),
            )
            .animation(Motion.highlight.respectingReduceMotion, value: isSelected)
            .clipShape(RoundedRectangle(cornerRadius: Dimensions.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .entryMenu(model, entry)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            model.open(entry)
        })
        .accessibilityAction(.default) {
            if entry.isDirectory {
                model.open(entry)
            } else {
                model.select(entry)
            }
        }
    }
}
