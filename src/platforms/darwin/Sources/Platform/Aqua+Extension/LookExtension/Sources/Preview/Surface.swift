import AppKit
import Backend
import Bridge

@MainActor
final class Surface {
    private let bridge = AppKitBridge<Row>()
    private weak var outlineView: NSOutlineView?
    private weak var tableView: NSTableView?

    var items: [Row] { bridge.items }

    var activeTable: NSTableView? { outlineView ?? tableView }

    var makeCellView: ((Row, NSUserInterfaceItemIdentifier?, NSTableView) -> NSView?)? {
        didSet { wire() }
    }

    var pasteboardWriter: ((Row) -> any NSPasteboardWriting?)? {
        didSet { wire() }
    }

    var selectionDidChange: (() -> Void)? {
        didSet { wire() }
    }

    var shouldExpandItem: ((Row) -> Bool)? {
        didSet { wire() }
    }

    init() {
        wire()
    }

    private func wire() {
        bridge.children = \.children
        bridge.isItemExpandable = { !$0.children.isEmpty || $0.node.isArchiveEntry }
        bridge.shouldExpandItem = { [weak self] item in
            self?.shouldExpandItem?(item) ?? true
        }
        bridge.makeCellView = { [weak self] item, identifier, view in
            self?.makeCellView?(item, identifier, view)
        }
        bridge.pasteboardWriter = { [weak self] item in
            self?.pasteboardWriter?(item)
        }
        bridge.selectionDidChange = { [weak self] _ in
            self?.selectionDidChange?()
        }
    }

    func install(
        mode: LookExtensionViewMode,
        columns: [Column],
        in scrollView: NSScrollView,
        preferences: LookExtensionPreferences,
    ) {
        outlineView?.removeFromSuperview()
        tableView?.removeFromSuperview()
        outlineView = nil
        tableView = nil
        bridge.items = []

        switch mode {
        case .flat:
            let table = NSTableView()
            configureBaseTable(table)
            let built = columns.map { makeColumn($0, preferences: preferences) }
            built.forEach(table.addTableColumn)
            bridge.install(on: table)
            scrollView.documentView = table
            tableView = table

        case .hierarchy:
            let outline = NSOutlineView()
            configureBaseTable(outline)
            outline.indentationPerLevel = 16
            outline.autosaveExpandedItems = false

            let built = columns.map { makeColumn($0, preferences: preferences) }
            built.forEach(outline.addTableColumn)
            if let nameColumn = built.first {
                unsafe outline.outlineTableColumn = nameColumn
            }

            bridge.install(on: outline)
            scrollView.documentView = outline
            outlineView = outline
        }
    }

    func setItems(_ items: [Row]) {
        bridge.items = items
        bridge.reloadData()
    }

    func expand(depth: Int) {
        bridge.expand(depth: depth) { !$0.children.isEmpty }
    }

    func selectedNodes() -> [Node] {
        bridge.selectedItems.map(\.node)
    }

    func reloadItem(_ node: Node, reloadChildren: Bool) {
        guard let item = Self.item(path: node.path, in: bridge.items) else { return }

        bridge.reloadItem(item, reloadChildren: reloadChildren)
    }

    func replace(_ node: Node) {
        var items = bridge.items
        guard Self.replace(path: node.path, in: &items, with: node) else { return }

        bridge.items = items
        guard let item = Self.item(path: node.path, in: items) else { return }

        bridge.reloadItem(item, reloadChildren: true)
        bridge.expandItem(item)
    }

    private func configureBaseTable(_ table: NSTableView) {
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.selectionHighlightStyle = .regular
        table.headerView = NSTableHeaderView()
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
    }

    private func makeColumn(
        _ column: Column,
        preferences: LookExtensionPreferences,
    ) -> NSTableColumn {
        let result = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
        result.title = LocalizationTable.string(column.titleKey)
        result.minWidth = column.minWidth
        result.width = max(preferences.columnWidths[column.rawValue] ?? column.defaultWidth, column.minWidth)
        return result
    }

    private static func item(path: String, in items: [Row]) -> Row? {
        for item in items {
            if item.node.path == path { return item }
            if let found = self.item(path: path, in: item.children) { return found }
        }
        return nil
    }

    private static func replace(path: String, in items: inout [Row], with node: Node) -> Bool {
        for index in items.indices {
            if items[index].node.path == path {
                items[index].node = node
                return true
            }
            if Tree.replaceNode(path: path, in: &items[index].node.children, with: node) {
                return true
            }
        }
        return false
    }
}
