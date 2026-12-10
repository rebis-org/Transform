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

    private func table(selection: Binding<Entry.ID?>) -> some View {
        Table(selection: selection, sortOrder: sortOrderBinding) {
            columns
        } rows: {
            ForEach(model.displayEntries) { entry in
                TableRow(entry)
                    .contextMenu { EntryContextMenu(menu: model.menu(for: entry)) }
            }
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
                ForEach(model.displayEntries) { entry in
                    TableRow(entry)
                        .contextMenu { EntryContextMenu(menu: model.menu(for: entry)) }
                }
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
