import AppKit
import Backend
import Design
import Shared

@MainActor
final class AquaSpotlightView: NSView {
    var onQueryChange: ((String) -> Void)?
    var onActivate: ((String) -> Void)?
    var onScopeChange: ((SpotlightScope) -> Void)?
    var onCycleScope: ((Int) -> Void)?
    weak var hostPanel: NSPanel? {
        didSet { header.hostPanel = hostPanel }
    }

    let header = AquaSpotlightHeaderView()
    let footerSeparator = NSBox()
    let table = AquaSpotlightTable()
    let scrollView = NSScrollView()
    let emptyView = AquaSpotlightEmptyView()
    let footer = AquaSpotlightFooterView()

    var items: [Item] = []
    var query = ""
    private var pendingScrollToTop = false
    private var configuredEmpty: AquaSpotlightEmpty?

    enum Item {
        case section(title: String)
        case hit(SpotlightRow)

        var isSelectable: Bool {
            if case .hit = self { return true }
            return false
        }

        var height: CGFloat {
            switch self {
            case .section:
                Dimensions.Spotlight.sectionHeaderHeight

            case .hit:
                Dimensions.Spotlight.rowHeight
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Dimensions.Spotlight.cornerRadius
        layer?.masksToBounds = true

        let backdrop = GlassBackdropView(
            weight: .regular,
            cornerRadius: Dimensions.Spotlight.cornerRadius,
        )
        addSubview(backdrop)

        configureHeader()
        configureList()
        configureFooter()

        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: AquaSpotlightHeaderView.height),

            footerSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerSeparator.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Dimensions.Spotlight.footerHeight),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor),

            emptyView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Dimensions.Layout.panel),
            emptyView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Dimensions.Layout.panel),
            emptyView.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyView.heightAnchor.constraint(lessThanOrEqualToConstant: Dimensions.Spotlight.emptyStateHeight),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        sizeTable()
        if pendingScrollToTop, scrollView.contentSize.height > 0 {
            pendingScrollToTop = false
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    var preferredHeight: CGFloat {
        AquaSpotlightHeaderView.height
            + (items.isEmpty ? Dimensions.Spotlight.emptyStateHeight : listHeight)
            + 1 + Dimensions.Spotlight.footerHeight
    }

    private var listHeight: CGFloat {
        let rows = items.reduce(0) { $0 + $1.height }
        return min(Dimensions.Spotlight.maxListHeight, rows + 2 * Dimensions.Layout.compact)
    }

    func prepare(scope: SpotlightScope) {
        query = ""
        header.prepare(scope: scope)
    }

    func focusField() {
        header.focusField()
    }

    func setScope(_ scope: SpotlightScope) {
        header.setScope(scope)
    }

    @discardableResult
    func update(
        hits: borrowing [SpotlightRow],
        query: String,
        archiveTitle: String?,
        empty: AquaSpotlightEmpty,
    ) -> CGFloat {
        self.query = query
        header.setClearVisible(!query.isEmpty)
        items = makeItems(hits, grouped: query.isEmpty, archiveTitle: archiveTitle)
        if hits.isEmpty, configuredEmpty != empty {
            configuredEmpty = empty
            emptyView.configure(empty)
        }
        emptyView.isHidden = !hits.isEmpty
        scrollView.isHidden = hits.isEmpty
        sizeTable()
        table.reloadData()
        selectFirst()
        pendingScrollToTop = true
        needsLayout = true
        return preferredHeight
    }

    func moveSelection(by offset: Int) {
        guard !items.isEmpty, offset != 0 else { return }

        let step = offset > 0 ? 1 : -1
        var index = table.selectedRow >= 0 ? table.selectedRow : (step > 0 ? -1 : items.count)
        var remaining = abs(offset)
        while remaining > 0 {
            index += step
            guard items.indices.contains(index) else { return }

            if items[index].isSelectable {
                remaining -= 1
            }
        }
        guard items.indices.contains(index), items[index].isSelectable else { return }

        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        refreshSelection()
    }

    func activateSelection() {
        guard let row = selectedRow else {
            NSSound.beep()
            return
        }

        onActivate?(row.id)
    }

    func jumpSelection(toLast: Bool) {
        let target = toLast
            ? items.lastIndex { $0.isSelectable }
            : items.firstIndex { $0.isSelectable }
        guard let target else { return }

        table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        table.scrollRowToVisible(target)
        refreshSelection()
    }

    private var selectedRow: SpotlightRow? {
        guard items.indices.contains(table.selectedRow),
              case let .hit(row) = items[table.selectedRow]
        else {
            return nil
        }

        return row
    }

    private func makeItems(
        _ hits: [SpotlightRow],
        grouped: Bool,
        archiveTitle: String?,
    ) -> [Item] {
        guard grouped else { return hits.map { .hit($0) } }

        return SpotlightGrouping.runs(hits).flatMap { run in
            [Item.section(title: sectionTitle(run.kind, archiveTitle: archiveTitle))]
                + run.rows.map { .hit($0) }
        }
    }

    private func sectionTitle(_ kind: SpotlightKind, archiveTitle: String?) -> String {
        guard kind == .entry, let archiveTitle, !archiveTitle.isEmpty else {
            return #localized(kind.sectionKey)
        }

        return archiveTitle
    }

    private func selectFirst() {
        guard let first = items.firstIndex(where: { $0.isSelectable }) else {
            table.deselectAll(nil)
            refreshSelection()
            return
        }

        table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        refreshSelection()
    }

    func configure(_ cell: AquaSpotlightCell, at row: Int) {
        guard items.indices.contains(row), case let .hit(hit) = items[row] else { return }

        cell.configure(
            hit,
            selected: row == table.selectedRow,
            query: query,
            showsKind: !query.isEmpty,
        )
    }

    func refreshSelection() {
        table.enumerateAvailableRowViews { _, row in
            guard let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? AquaSpotlightCell
            else { return }

            self.configure(cell, at: row)
        }
        footer.update(selectedRow, query: query)
    }

    private func sizeTable() {
        let width = scrollView.contentSize.width
        guard width > 0 else { return }

        let rows = items.reduce(0) { $0 + $1.height }
        table.frame = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: max(rows, scrollView.contentSize.height),
        )
        if let column = table.tableColumns.first, abs(column.width - width) > 0.5 {
            column.width = width
        }
    }
}
