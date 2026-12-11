import AppKit
import Backend
import Design
import Shared

extension AquaSpotlightView {
    func configureHeader() {
        header.translatesAutoresizingMaskIntoConstraints = false
        header.onQueryChange = { [weak self] query in
            guard let self else { return }

            self.query = query
            onQueryChange?(query)
        }
        header.onMoveSelection = { [weak self] offset in
            self?.moveSelection(by: offset)
        }
        header.onJumpSelection = { [weak self] toLast in
            self?.jumpSelection(toLast: toLast)
        }
        header.onActivate = { [weak self] in
            self?.activateSelection()
        }
        header.onScopeChange = { [weak self] scope in
            self?.onScopeChange?(scope)
        }
        header.onCycleScope = { [weak self] step in
            self?.onCycleScope?(step)
        }
        addSubview(header)
    }

    func configureList() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hit"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = Dimensions.Spotlight.rowHeight
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.focusRingType = .none
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(activateClickedRow)
        table.autoresizingMask = [.width]
        table.isRowHoverable = { [weak self] row in
            guard let self, items.indices.contains(row) else { return false }

            return items[row].isSelectable
        }

        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.contentInsets = NSEdgeInsets(
            top: Dimensions.Layout.compact,
            left: 0,
            bottom: Dimensions.Layout.compact,
            right: 0,
        )
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.isHidden = true
        addSubview(emptyView)
    }

    @objc
    func activateClickedRow() {
        let row = table.clickedRow
        guard items.indices.contains(row), items[row].isSelectable else { return }

        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        activateSelection()
    }

    func configureFooter() {
        footerSeparator.boxType = .separator
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footerSeparator)
        addSubview(footer)
    }
}
