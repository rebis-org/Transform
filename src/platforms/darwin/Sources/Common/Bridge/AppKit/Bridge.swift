public import AppKit

@MainActor
public final class AppKitBridge<Item>: NSObject,
    NSTableViewDataSource, NSTableViewDelegate,
    NSOutlineViewDataSource, NSOutlineViewDelegate {
    public var items: [Item] = []

    public var children: (Item) -> [Item] = { _ in [] }
    public var isItemExpandable: ((Item) -> Bool)?
    public var shouldExpandItem: (Item) -> Bool = { _ in true }
    public var makeCellView: (Item, NSUserInterfaceItemIdentifier?, NSTableView) -> NSView? = { _, _, _ in nil }
    public var pasteboardWriter: ((Item) -> (any NSPasteboardWriting)?)?
    public var selectionDidChange: (([Item]) -> Void)?

    private weak var tableView: NSTableView?
    private weak var outlineView: NSOutlineView?

    override public init() {}

    public func install(on tableView: NSTableView) {
        self.tableView = tableView
        outlineView = nil
        tableView.dataSource = self
        tableView.delegate = self
    }

    public func install(on outlineView: NSOutlineView) {
        self.outlineView = outlineView
        tableView = nil
        outlineView.dataSource = self
        outlineView.delegate = self
    }

    public func reloadData() {
        tableView?.reloadData()
        outlineView?.reloadData()
    }

    public var selectedItems: [Item] {
        if let outlineView {
            return outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? Item }
        }
        guard let tableView else { return [] }

        return tableView.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    public func expandItem(_ item: Item, expandChildren: Bool = false) {
        outlineView?.expandItem(item, expandChildren: expandChildren)
    }

    public func reloadItem(_ item: Item, reloadChildren: Bool = false) {
        outlineView?.reloadItem(item, reloadChildren: reloadChildren)
    }

    public func expand(depth: Int? = nil, where predicate: (Item) -> Bool) {
        func walk(_ items: [Item], level: Int) {
            for item in items {
                let withinDepth = depth.map { level < $0 } ?? true
                if withinDepth, predicate(item) {
                    outlineView?.expandItem(item)
                }
                walk(children(item), level: level + 1)
            }
        }
        walk(items, level: 0)
    }

    public func numberOfRows(in _: NSTableView) -> Int {
        items.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }

        return makeCellView(items[row], tableColumn?.identifier, tableView)
    }

    public func tableViewSelectionDidChange(_: Notification) {
        selectionDidChange?(selectedItems)
    }

    public func tableView(_: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard items.indices.contains(row) else { return nil }

        return pasteboardWriter?(items[row])
    }

    public func outlineView(_: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? Item else { return items.count }

        return children(item).count
    }

    public func outlineView(_: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item as? Item else { return items[index] }

        return children(item)[index]
    }

    public func outlineView(_: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? Item else { return false }

        return isItemExpandable?(item) ?? !children(item).isEmpty
    }

    public func outlineView(_: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let item = item as? Item else { return true }

        return shouldExpandItem(item)
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? Item else { return nil }

        return makeCellView(item, tableColumn?.identifier, outlineView)
    }

    public func outlineViewSelectionDidChange(_: Notification) {
        selectionDidChange?(selectedItems)
    }

    public func outlineView(_: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let item = item as? Item else { return nil }

        return pasteboardWriter?(item)
    }
}
