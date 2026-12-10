import Backend
import Design
import Foundation
import Macros
import Shared
import SwiftUI

#if canImport(AppKit)
    import AppKit

    struct BrowserColumnView: NSViewControllerRepresentable {
        let model: BrowserModel

        func makeNSViewController(context _: Context) -> BrowserColumnViewController {
            let controller = BrowserColumnViewController()
            controller.loadViewIfNeeded()
            sync(controller: controller)
            return controller
        }

        func updateNSViewController(_ controller: BrowserColumnViewController, context _: Context) {
            sync(controller: controller)
        }

        private func sync(controller: BrowserColumnViewController) {
            let revision = model.visibleTreeRevision
            let preferences = model.preferences
            let dataChanged = controller.treeRevision != revision
                || controller.preferences != preferences
            controller.treeRevision = revision
            controller.preferences = preferences
            if dataChanged {
                controller.treeNodes = model.visibleTreeNodes
                controller.applyBrowserSettings()
                controller.reloadData()
            }

            controller.makeEntryMenu = { [model] entry in model.menu(for: entry) }
            controller.onSelect = { [model, weak controller] id in
                guard let controller else { return }
                guard let id, let node = controller.node(forID: id) else {
                    model.select(nil)
                    return
                }

                model.select(node.entry)
            }
            controller.onSelectEntries = { [model] entries in
                model.select(entries: entries)
            }
            controller.onSelectAll = { [model] in
                model.selectAll()
            }
            controller.onOpen = { [model, weak controller] id in
                guard let controller, let node = controller.node(forID: id), node.isDirectory else { return }

                model.open(node.entry)
            }

            controller.applySelection(
                ids: model.state.selectedEntryIDs,
                primary: model.state.selectedEntry?.id,
            )
        }
    }

    extension BrowserColumnView: Equatable {
        static func == (lhs: BrowserColumnView, rhs: BrowserColumnView) -> Bool {
            lhs.model.visibleTreeRevision == rhs.model.visibleTreeRevision
                && lhs.model.state.isBuildingTree == rhs.model.state.isBuildingTree
                && lhs.model.preferences == rhs.model.preferences
                && lhs.model.state.selectedEntry?.id == rhs.model.state.selectedEntry?.id
                && lhs.model.state.selectedEntryIDs == rhs.model.state.selectedEntryIDs
        }
    }

    @MainActor
    final class BrowserColumnViewController: NSViewController {
        var treeNodes: [Node] = []
        var preferences: BrowserPreferences = .init()
        fileprivate var treeRevision = -1

        var onSelect: @MainActor (ArchiveEntryID?) -> Void = { _ in }
        var onSelectEntries: @MainActor ([Entry]) -> Void = { _ in }
        var onSelectAll: @MainActor () -> Void = {}
        fileprivate var onOpen: @MainActor (ArchiveEntryID) -> Void = { _ in }
        fileprivate var makeEntryMenu: (Entry) -> EntryMenu? = { _ in nil }

        private var syncedViewIDs: Set<ArchiveEntryID> = []
        private var filteredRootNodes: [Node] = []
        private var index = TreeProjection(nodes: [])

        private let browser = ContextMenuBrowser()
        private let rowIcons = BrowserRowIcons()

        override func loadView() {
            browser.delegate = self
            browser.setCellClass(NSBrowserCell.self)
            browser.doubleAction = #selector(doubleClicked(_:))
            browser.rowMenuProvider = { [weak self] event in
                self?.rowMenu(for: event)
            }
            browser.selectionReconciler = { [weak self] in
                self?.reconcileSelection()
            }
            browser.selectAllAction = { [weak self] in
                self?.onSelectAll()
            }
            view = browser
        }

        func applyBrowserSettings() {
            browser.maxVisibleColumns = 0
            browser.minColumnWidth = preferences.columnViewMinColumnWidth
            browser.allowsMultipleSelection = preferences.allowsMultipleSelection
        }

        func reloadData() {
            filteredRootNodes = Tree.filtered(
                treeNodes,
                showsHiddenFiles: preferences.showsHiddenFiles,
            ) { _ in true }
            index = TreeProjection(nodes: filteredRootNodes)
            syncedViewIDs = []
            browser.loadColumnZero()
        }

        func node(forID id: ArchiveEntryID) -> Node? {
            index.node(for: id)
        }

        func node(at row: Int, column: Int) -> Node? {
            guard column >= 0 else { return nil }

            if column == 0 {
                guard row >= 0, row < filteredRootNodes.count else { return nil }

                return filteredRootNodes[row]
            }
            guard let parent = parentNode(for: column - 1),
                  row >= 0,
                  row < parent.children.count
            else { return nil }

            return parent.children[row]
        }

        private func parentNode(for column: Int) -> Node? {
            guard column >= 0 else { return nil }

            return node(at: browser.selectedRow(inColumn: column), column: column)
        }

        func applySelection(ids: Set<ArchiveEntryID>, primary: ArchiveEntryID?) {
            let target = ids.union(primary.map { [$0] } ?? [])
            guard target != syncedViewIDs else { return }

            let anchor = primary.flatMap { node(forID: $0) }
                ?? target
                .map(\.rawValue)
                .sorted()
                .lazy
                .compactMap { self.index.node(at: $0) }
                .first
            guard let anchor else {
                syncedViewIDs = []
                browser.loadColumnZero()
                return
            }

            var chain: [Node] = [anchor]
            while let parent = index.node(at: ArchivePath.parent(of: chain[chain.count - 1].path)) {
                chain.append(parent)
            }
            let path = Array(chain.reversed())

            for (depth, node) in path.enumerated() {
                guard let row = siblings(at: depth, in: path).firstIndex(where: { $0.path == node.path }) else { break }

                browser.selectRowIndexes(IndexSet(integer: row), inColumn: depth)
            }

            let depth = path.count - 1
            var rows = IndexSet()
            for (row, node) in siblings(at: depth, in: path).enumerated()
                where target.contains(ArchiveEntryID(node.path)) {
                rows.insert(row)
            }
            if !rows.isEmpty {
                browser.selectRowIndexes(rows, inColumn: depth)
            }

            syncedViewIDs = target
        }

        private func siblings(at depth: Int, in path: [Node]) -> [Node] {
            if depth == 0 { filteredRootNodes } else { path[depth - 1].children }
        }

        func reconcileSelection() {
            guard browser.allowsMultipleSelection else { return }

            var column = browser.lastColumn
            var rows: IndexSet = []
            while column >= 0 {
                if let selected = browser.selectedRowIndexes(inColumn: column), !selected.isEmpty {
                    rows = selected
                    break
                }
                column -= 1
            }

            guard column >= 0 else {
                syncedViewIDs = []
                onSelectEntries([])
                return
            }

            var entries: [Entry] = []
            for row in rows {
                if let node = node(at: row, column: column) {
                    entries.append(node.entry)
                }
            }
            syncedViewIDs = Set(entries.map(\.id))
            onSelectEntries(entries)
        }

        @objc
        private func doubleClicked(_: Any?) {
            let column = browser.selectedColumn
            let clicked = browser.clickedRow
            let row = clicked >= 0 ? clicked : browser.selectedRow(inColumn: column)
            guard let node = node(at: row, column: column) else { return }

            onOpen(ArchiveEntryID(node.path))
        }

        private func rowMenu(for event: NSEvent) -> NSMenu? {
            let point = browser.convert(event.locationInWindow, from: nil)
            var row: NSInteger = -1
            var column: NSInteger = -1
            guard
                unsafe browser.getRow(&row, column: &column, for: point),
                let node = node(at: row, column: column),
                let menu = makeEntryMenu(node.entry)
            else { return nil }

            let nsMenu = NSMenu()
            for item in menu.items {
                let menuItem = NSMenuItem(
                    title: menu.title(item),
                    action: #selector(runEntryMenuItem(_:)),
                    keyEquivalent: "",
                )
                menuItem.target = self
                menuItem.isEnabled = menu.isEnabled(item)
                menuItem.representedObject = EntryMenuAction { menu.perform(item) }
                nsMenu.addItem(menuItem)
            }
            return nsMenu
        }

        @objc
        private func runEntryMenuItem(_ sender: NSMenuItem) {
            guard let action = sender.representedObject as? EntryMenuAction else { return }

            action.run()
        }
    }

    private final class ContextMenuBrowser: NSBrowser {
        var rowMenuProvider: ((NSEvent) -> NSMenu?)?
        var selectionReconciler: (() -> Void)?
        var selectAllAction: (() -> Void)?

        override func menu(for event: NSEvent) -> NSMenu? {
            rowMenuProvider?(event)
        }

        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            selectionReconciler?()
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command),
               !event.modifierFlags.contains(.shift),
               event.charactersIgnoringModifiers == "a" {
                selectAllAction?()
                return
            }

            super.keyDown(with: event)
        }

        override func selectAll(_: Any?) {
            selectAllAction?()
        }
    }

    @MemberwiseInit
    private final class EntryMenuAction {
        let run: () -> Void
    }

    extension BrowserColumnViewController: NSBrowserDelegate {
        func browser(_: NSBrowser, numberOfRowsInColumn column: Int) -> Int {
            if column == 0 {
                return filteredRootNodes.count
            }
            guard let parent = parentNode(for: column - 1) else { return 0 }

            return parent.children.count
        }

        func browser(_: NSBrowser, willDisplayCell cell: Any, atRow row: Int, column: Int) {
            guard let cell = cell as? NSBrowserCell else { return }
            guard let node = node(at: row, column: column) else {
                cell.attributedStringValue = NSAttributedString(string: "")
                cell.isLeaf = true
                return
            }

            cell.isLeaf = !node.isDirectory
            cell.lineBreakMode = .byTruncatingMiddle
            cell.image = rowIcons.image(forDirectory: node.isDirectory)
            let attributes: [NSAttributedString.Key: Any] = node.isHidden
                ? [.foregroundColor: NSColor.labelColor.withAlphaComponent(preferences.hiddenItemDimmingOpacity)]
                : [:]
            cell.attributedStringValue = NSAttributedString(
                string: node.entry.displayTitle,
                attributes: attributes,
            )
        }

        func browser(_: NSBrowser, selectRow row: Int, inColumn column: Int) -> Bool {
            guard let node = node(at: row, column: column) else { return false }

            if browser.allowsMultipleSelection { return true }

            syncedViewIDs = [ArchiveEntryID(node.path)]
            onSelect(ArchiveEntryID(node.path))
            return true
        }
    }

    struct BrowserRowIcons {
        let folder = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        let doc = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)

        func image(forDirectory isDirectory: Bool) -> NSImage? {
            if isDirectory { folder } else { doc }
        }
    }
#endif
