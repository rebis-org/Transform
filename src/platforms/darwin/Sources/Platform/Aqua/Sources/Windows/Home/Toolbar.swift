import AppKit
import AquaApp
import Backend
import Design
import Shared
import Substrate

extension HomeWindow {
    func setupToolbar() {
        let toolbar = NSToolbar(identifier: "WorkbenchToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = false
        window?.toolbar = toolbar
        applyToolbarAppearance()
        self.toolbar = toolbar

        let stored = ToolbarLayout(stored: model.appSettings.window.toolbarItemOrder)
        reconciled = stored
        if !stored.isEmpty, toolbar.items.map(\.itemIdentifier) != stored.identifiers {
            rebuild(toolbar: toolbar, to: stored.identifiers)
        }

        let kinds: [Notices.Kind] = [.toolbarWillAddItem, .toolbarDidRemoveItem]
        toolbarObservations = kinds.map { kind in
            Notices.observe(kind, object: toolbar) { [weak self] notice in
                guard let self, let toolbar = self.toolbar,
                      notice.objectID == ObjectIdentifier(toolbar),
                      !isRebuildingToolbar
                else { return }

                scheduleOrderPersist()
            }
        }
    }

    func scheduleOrderPersist() {
        guard !isOrderPersistPending else { return }

        isOrderPersistPending = true
        FireAndForget.onMain { [weak self] in
            guard let self else { return }

            isOrderPersistPending = false
            persistToolbarOrder()
        }
    }

    func persistToolbarOrder() {
        guard let toolbar, !isRebuildingToolbar else { return }

        let layout = ToolbarLayout(identifiers: toolbar.items.map(\.itemIdentifier))
        let previous = reconciled
        reconciled = layout
        guard model.appSettings.window.toolbarItemOrder != layout.stored else { return }

        model.appSettings.window.toolbarItemOrder = layout.stored
        let change = previous.change(to: layout)
        Logs.emit(
            "toolbar.order.persisted",
            category: .app,
            level: .info,
            fields: [
                "count": .integer(Int64(layout.items.count)),
                "spaces": .integer(Int64(layout.spacerCount)),
                "added": .integer(Int64(change.added)),
                "removed": .integer(Int64(change.removed)),
                "reordered": .flag(change.reordered),
                "order": .text(layout.summary),
            ],
        )
    }

    func reconcileToolbar(_ toolbar: NSToolbar) {
        let stored = ToolbarLayout(stored: model.appSettings.window.toolbarItemOrder)
        guard stored != reconciled else { return }

        let target = stored.isEmpty ? ToolbarLayout.standard : stored
        reconciled = stored
        if toolbar.items.map(\.itemIdentifier) != target.identifiers {
            rebuild(toolbar: toolbar, to: target.identifiers)
        }
        Logs.emit(
            "toolbar.order.restored",
            category: .app,
            level: .notice,
            fields: [
                "count": .integer(Int64(target.items.count)),
                "order": .text(target.summary),
            ],
        )
    }

    func applyToolbarAppearance() {
        window?.toolbar?.displayMode = .default
    }

    func rebuild(toolbar: NSToolbar, to identifiers: [NSToolbarItem.Identifier]) {
        isRebuildingToolbar = true
        defer { isRebuildingToolbar = false }

        while !toolbar.items.isEmpty {
            toolbar.removeItem(at: toolbar.items.count - 1)
        }
        for identifier in identifiers {
            toolbar.insertItem(withItemIdentifier: identifier, at: toolbar.items.count)
        }
        toolbar.validateVisibleItems()
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        ToolbarLayout.standard.identifiers
    }

    func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        ToolbarLayout.allowedIdentifiers
    }

    // periphery:ignore
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let command = WorkbenchCommand(rawValue: item.itemIdentifier.rawValue),
              let validation = command.validation
        else {
            return true
        }

        return menuState.snapshot[keyPath: validation]
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool,
    ) -> NSToolbarItem? {
        guard let command = WorkbenchCommand(rawValue: itemIdentifier.rawValue) else { return nil }

        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.target = self
        item.action = #selector(toolbarAction(_:))
        configure(item, for: command, locale: Language.uiLocale)
        return item
    }

    @objc
    func toolbarAction(_ sender: NSToolbarItem) {
        guard let command = WorkbenchCommand(rawValue: sender.itemIdentifier.rawValue) else { return }

        performCommand(command)
    }

    func configure(_ item: NSToolbarItem, for command: WorkbenchCommand, locale: Locale) {
        let label = command.label(locale: locale)
        item.label = label
        item.paletteLabel = label
        item.toolTip = command.toolTip(locale: locale) ?? label
        item.image = command.symbolName.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: label)
        }
    }
}
