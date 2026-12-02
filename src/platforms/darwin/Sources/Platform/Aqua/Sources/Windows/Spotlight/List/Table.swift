import AppKit
import Shared

extension AquaSpotlightView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in _: NSTableView) -> Int {
        items.count
    }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        items[row].height
    }

    func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        items[row].isSelectable
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        switch items[row] {
        case let .section(title):
            let identifier = NSUserInterfaceItemIdentifier("sectionCell")
            let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? AquaSpotlightSectionCell)
                ?? AquaSpotlightSectionCell()
            cell.identifier = identifier
            cell.configure(title)
            return cell

        case .hit:
            let identifier = NSUserInterfaceItemIdentifier("hitCell")
            let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? AquaSpotlightCell)
                ?? AquaSpotlightCell()
            cell.identifier = identifier
            configure(cell, at: row)
            return cell
        }
    }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        AquaSpotlightRowView()
    }

    func tableViewSelectionDidChange(_: Notification) {
        refreshSelection()
    }
}
