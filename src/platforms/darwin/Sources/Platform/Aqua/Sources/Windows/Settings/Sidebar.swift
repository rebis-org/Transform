import AppKit
import Backend
import Design
import Settings
import Shared
import Substrate

@MainActor
final class SettingsSidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case section(id: String, title: LocalizedStringResource)
        case pane(SettingsPane)
    }

    private let model: SettingsModel
    private var observations: [ModelObservation] = []
    private let tableView = NSTableView()
    private let searchField = NSSearchField()
    private let restoreButton = NSButton()
    private let scrollView = NSScrollView()
    private var rows: [Row] = []
    private var isSyncingSelection = false

    init(model: SettingsModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
        configureSearchField()
        configureTable()
        configureScrollView()
        configureRestoreButton()
        addSubviews()
        activateLayout()
    }

    private func configureSearchField() {
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = #localized("settings.search.prompt")
        searchField.sendsSearchStringImmediately = true
        searchField.controlSize = .regular
        searchField.target = self
        searchField.action = #selector(searchFieldChanged(_:))
        searchField.setAccessibilityIdentifier("settings.search.field")
        searchField.setAccessibilityLabel(#localized("settings.search.prompt"))
    }

    private func configureTable() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settings.sidebar.pane"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowSizeStyle = .default
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.floatsGroupRows = false
        tableView.backgroundColor = .clear
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.focusRingType = .default
        tableView.setAccessibilityIdentifier("settings.sidebar")
        tableView.setAccessibilityLabel(#localized("settings.sidebar"))
    }

    private func configureScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
    }

    private func configureRestoreButton() {
        restoreButton.translatesAutoresizingMaskIntoConstraints = false
        restoreButton.title = #localized("settings.restoreDefaults")
        restoreButton.isBordered = false
        restoreButton.alignment = .left
        restoreButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        restoreButton.contentTintColor = .secondaryLabelColor
        restoreButton.target = self
        restoreButton.action = #selector(restoreDefaults(_:))
        restoreButton.setAccessibilityIdentifier("settings.restoreDefaults")
    }

    private func addSubviews() {
        view.addSubview(searchField)
        view.addSubview(scrollView)
        view.addSubview(restoreButton)
    }

    private func activateLayout() {
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: restoreButton.topAnchor, constant: -8),

            restoreButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            restoreButton.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            restoreButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            restoreButton.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reloadRows()
        observations.append(observeModel { [weak self] in
            guard let self else { return }

            _ = model.settings.appLanguage
            refreshLocalizations()
        })
    }

    private func refreshLocalizations() {
        searchField.placeholderString = #localized("settings.search.prompt")
        searchField.setAccessibilityLabel(#localized("settings.search.prompt"))
        restoreButton.title = #localized("settings.restoreDefaults")
        tableView.setAccessibilityLabel(#localized("settings.sidebar"))
        reloadRows()
    }

    func focusList() {
        unsafe view.window?.makeFirstResponder(tableView)
    }

    func syncSelection() {
        let selected = model.state.selectedPane
        let pane = visiblePanes.contains(selected) ? selected : .general
        guard let index = rows.firstIndex(where: {
            if case let .pane(candidate) = $0 { candidate == pane } else { false }
        }), tableView.selectedRow != index else { return }

        isSyncingSelection = true
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        isSyncingSelection = false
    }

    func syncSearchQuery() {
        let query = model.state.searchQuery
        guard searchField.stringValue != query else { return }

        searchField.stringValue = query
    }

    private var visiblePanes: [SettingsPane] {
        SettingsPane.macOSPanes
    }

    private func reloadRows() {
        let visible = visiblePanes
        rows = SettingsPane.sidebarSections.flatMap { section -> [Row] in
            let panes = section.panes.filter { visible.contains($0) }
            guard !panes.isEmpty else { return [] }

            return [.section(id: panes[0].rawValue, title: section.title)] + panes.map(Row.pane)
        }
        tableView.reloadData()
        syncSelection()
    }

    func numberOfRows(in _: NSTableView) -> Int {
        rows.count
    }

    func tableView(_: NSTableView, isGroupRow row: Int) -> Bool {
        if case .section = rows[row] { return true }
        return false
    }

    func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .section = rows[row] { return false }
        return true
    }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .section = rows[row] { return 22 }
        return 26
    }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .section(id, title):
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: Localization.resource(title))
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
            label.textColor = .labelColor
            label.lineBreakMode = .byTruncatingTail
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            cell.setAccessibilityIdentifier("settings.sidebar.section.\(id)")
            return cell

        case let .pane(pane):
            let cell = NSTableCellView()
            let title = Localization.resource(pane.title)
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.image = NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: nil)
            image.contentTintColor = .secondaryLabelColor
            image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            let label = NSTextField(labelWithString: title)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .systemFont(ofSize: NSFont.systemFontSize)
            label.lineBreakMode = .byTruncatingTail
            cell.addSubview(image)
            cell.addSubview(label)
            unsafe cell.imageView = image
            unsafe cell.textField = label
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            cell.setAccessibilityIdentifier("settings.\(pane.rawValue).item")
            cell.setAccessibilityLabel(title)
            return cell
        }
    }

    func tableViewSelectionDidChange(_: Notification) {
        guard !isSyncingSelection,
              tableView.selectedRow >= 0,
              case let .pane(pane) = rows[tableView.selectedRow]
        else {
            return
        }

        if !model.state.searchQuery.isEmpty {
            model.setSearchQuery("")
        }
        guard model.state.selectedPane != pane else { return }

        model.selectPane(pane)
    }

    @objc
    private func searchFieldChanged(_ sender: NSSearchField) {
        model.setSearchQuery(sender.stringValue)
    }

    @objc
    private func restoreDefaults(_: Any?) {
        guard let window = unsafe view.window else { return }

        let alert = NSAlert()
        alert.messageText = #localized("settings.restoreDefaults")
        alert.informativeText = #localized("settings.storedSettingsIncludingExtensionPreferencesReturn")
        alert.alertStyle = .warning
        alert.addButton(withTitle: #localized("settings.restore"))
        alert.addButton(withTitle: #localized("common.cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }

            self?.model.resetSettings()
        }
    }
}
