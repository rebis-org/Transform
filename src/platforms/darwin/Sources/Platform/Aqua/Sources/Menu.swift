import AppKit
import AquaApp
import Backend
import Shared

@MainActor
final class MainMenu: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private weak var target: any MenuCommandTarget?

    init(target: any MenuCommandTarget) {
        self.target = target
        super.init()
    }

    func makeMainMenu() -> NSMenu {
        let menu = NSMenu(title: "MainMenu")
        menu.addItem(appMenuItem())
        menu.addItem(submenu(fileMenuTitle, items: fileItems))
        menu.addItem(submenu(viewMenuTitle, items: viewItems))
        menu.addItem(submenu(operationsMenuTitle, items: operationItems))
        let windowItem = submenu(windowMenuTitle, items: windowItems)
        menu.addItem(windowItem)
        windowItem.submenu?.delegate = self
        NSApp.windowsMenu = windowItem.submenu
        menu.addItem(submenu(helpMenuTitle, items: helpItems))
        return menu
    }

    func rebuild() {
        NSApp.mainMenu = makeMainMenu()
    }

    private var appName: String {
        ProcessInfo.processInfo.processName
    }

    private func appMenuItem() -> NSMenuItem {
        submenu(appName, items: [
            item(
                #localized("aqua.app.about", appName),
                action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                target: NSApp,
            ),
            .separator(),
            settingsItem(),
            .separator(),
            item(#localized("aqua.quit"), action: #selector(NSApplication.terminate(_:)), target: NSApp, key: "q"),
        ])
    }

    private var fileMenuTitle: String { #localized("menu.file") }

    private var fileItems: [NSMenuItem] {
        commandItems([.archive, .unarchive, .compress, .decompress])
            + [.separator()]
            + commandItems([.browseArchive, .mountInFinder])
            + hiddenCommandItems([.close])
    }

    private var viewMenuTitle: String { #localized("menu.view") }

    private var viewItems: [NSMenuItem] {
        commandItems([.toggleToolbar, .toggleProgressHUD])
            + [.separator()]
            + commandItems([.customizeToolbar])
            + [.separator()]
            + [
                item(
                    #localized("aqua.app.hide", appName),
                    action: #selector(NSApplication.hide(_:)),
                    target: NSApp,
                    key: "h",
                ),
                item(
                    #localized("menu.hideOthers"),
                    action: #selector(NSApplication.hideOtherApplications(_:)),
                    target: NSApp,
                    key: "h",
                    modifiers: [.option, .command],
                ),
                item(
                    #localized("menu.showAll"),
                    action: #selector(NSApplication.unhideAllApplications(_:)),
                    target: NSApp,
                ),
            ]
            + hiddenCommandItems([
                .showViewOptions, .toggleHiddenFiles, .togglePathBar,
                .viewModeList, .viewModeIcon, .viewModeColumn, .viewModeOutline,
            ])
            + hiddenCommandItems([.spotlight])
    }

    private var operationsMenuTitle: String { #localized("menu.operations") }

    private var operationItems: [NSMenuItem] {
        commandItems([.runOperation, .cancelOperation])
            + [.separator()]
            + commandItems([.verifyChecksum, .showLog])
    }

    private var windowMenuTitle: String { #localized("settings.window.section") }

    private var windowItems: [NSMenuItem] {
        commandItems([.showMainWindow])
            + [
                .separator(),
                item(#localized("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), key: "m"),
                item(#localized("menu.zoom"), action: #selector(NSWindow.performZoom(_:))),
            ]
            + [
                .separator(),
                item(
                    #localized("menu.enterFullScreen"),
                    action: #selector(NSWindow.toggleFullScreen(_:)),
                    key: "f",
                    modifiers: [.control, .command],
                ),
            ]
    }

    private var helpMenuTitle: String { #localized("menu.help") }

    private var helpItems: [NSMenuItem] {
        commandItems([.showHelp, .openGitHubDiscussions])
            + [.separator()]
            + [item(#localized("menu.shortcutsCheatsheet"), action: #selector(openCheatsheet(_:)), target: self)]
            + [.separator()]
            + [item(#localized("menu.releaseNotes"), action: #selector(openReleaseNotes(_:)), target: self)]
    }

    private func settingsItem() -> NSMenuItem {
        item(#localized("menu.settings"), action: #selector(openSettings(_:)), target: self, key: ",")
    }

    private func hiddenCommandItems(_ commands: [WorkbenchCommand]) -> [NSMenuItem] {
        commandItems(commands).map { item in
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            return item
        }
    }

    private func commandItems(_ commands: [WorkbenchCommand]) -> [NSMenuItem] {
        commands.map(commandItem)
    }

    private func commandItem(_ command: WorkbenchCommand) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command
        style(item, for: command)
        return item
    }

    private func style(_ item: NSMenuItem, for command: WorkbenchCommand) {
        guard let target else { return }

        item.title = command.menuLabel(snapshot: target.menuState.snapshot, locale: target.menuState.locale)
        if let key = command.key(for: target.settings.commandKeyScheme, overrides: target.settings.commandShortcuts) {
            item.keyEquivalent = String(key.character)
            item.keyEquivalentModifierMask = key.menuModifierFlags
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    func refreshShortcuts() {
        guard let menu = NSApp.mainMenu else { return }

        applyShortcuts(in: menu)
    }

    private func applyShortcuts(in menu: NSMenu) {
        for item in menu.items {
            if let command = item.representedObject as? WorkbenchCommand {
                style(item, for: command)
            }
            if let submenu = item.submenu {
                applyShortcuts(in: submenu)
            }
        }
    }

    private func item(
        _ title: String,
        action: Selector?,
        target: AnyObject? = nil,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        menu.items = items
        item.submenu = menu
        return item
    }

    @objc
    private func performCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? WorkbenchCommand else { return }

        target?.perform(command)
    }

    @objc
    private func openSettings(_: Any?) {
        target?.perform(.settings)
    }

    @objc
    private func openCheatsheet(_: Any?) {
        target?.showCheatsheet()
    }

    @objc
    private func openReleaseNotes(_: Any?) {
        target?.showReleaseNotes()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === NSApp.windowsMenu else { return }

        Self.pruneSystemItems(in: menu)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let command = item.representedObject as? WorkbenchCommand, let target else { return true }

        style(item, for: command)
        if command == .showMainWindow { return target.canShowMainWindow }
        guard let validation = command.validation else { return true }

        return target.menuState.snapshot[keyPath: validation]
    }
}
