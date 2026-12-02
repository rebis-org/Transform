import AppKit
import AquaApp
import Backend
import Design
import Settings
import Shared
import Substrate
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, ShellPresenting {
    private let model: AquaAppModel
    private var observations: [ModelObservation] = []
    private let splitController = NSSplitViewController()
    private let sidebar: SettingsSidebarController
    private let settingsToolbar = NSToolbar(identifier: "SettingsToolbar")
    var onClose: (() -> Void)?

    private lazy var detailHost = NSHostingController(
        rootView: SettingsContent(model: model) { @MainActor @Sendable [weak self] in
            self?.syncSidebar()
        },
    )

    init(model: AquaAppModel) {
        self.model = model
        sidebar = SettingsSidebarController(model: model.settingsModel)

        let window = ShellWindow.makeWindow(
            title: #localized("settings.title"),
            contentSize: NSSize(
                width: Dimensions.SettingsWindow.contentSize.width,
                height: Dimensions.SettingsWindow.contentSize.height,
            ),
        )
        window.contentMinSize = NSSize(
            width: Dimensions.SettingsWindow.minimumContentSize.width,
            height: Dimensions.SettingsWindow.minimumContentSize.height,
        )

        super.init(window: window)
        window.delegate = self

        splitController.splitView.dividerStyle = .thin
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = Dimensions.SettingsSidebar.minWidth
        sidebarItem.maximumThickness = Dimensions.SettingsSidebar.maxWidth
        sidebarItem.canCollapse = true
        let detailItem = NSSplitViewItem(viewController: detailHost)
        detailItem.minimumThickness = Dimensions.SettingsDetail.minWidth
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(detailItem)
        window.contentViewController = splitController

        settingsToolbar.delegate = self
        settingsToolbar.displayMode = .iconOnly
        settingsToolbar.allowsUserCustomization = false
        settingsToolbar.autosavesConfiguration = false
        window.toolbar = settingsToolbar

        syncSidebar()
        observations.append(observeModel { [weak self] in
            guard let self else { return }

            _ = self.model.settingsModel.settings.appLanguage
            self.window?.title = #localized("settings.title")
        })
        window.centerOnScreen()
        splitController.splitView.setPosition(Dimensions.SettingsSidebar.idealWidth, ofDividerAt: 0)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func syncSidebar() {
        sidebar.syncSelection()
        sidebar.syncSearchQuery()
    }

    func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace]
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace]
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool,
    ) -> NSToolbarItem? {
        guard identifier == .toggleSidebar else { return nil }

        let label = #localized("settings.sidebar")
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: "workbench.sidebar.left", accessibilityDescription: label)
        item.target = splitController
        item.action = #selector(NSSplitViewController.toggleSidebar(_:))
        return item
    }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        sidebar.focusList()
        NSApp.activate()
        Logs.emit("settings.window.shown", category: .app, level: .debug)
    }

    func windowWillClose(_: Notification) {
        model.settingsModel.setSearchQuery("")
        onClose?()
    }
}
