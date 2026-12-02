import AppKit
import AquaApp
import Backend
import Browser
import Changelog
import Design
import Shared
import SwiftUI

extension Workbench {
    func showSettings() {
        settingsWindow.show {
            SettingsWindowController(model: model)
        }
    }

    func showLog() {
        logWindow.show {
            let window = ShellWindow(
                title: #localized("command.log"),
                contentSize: NSSize(width: 760, height: 480),
                minimumSize: NSSize(width: 420, height: 300),
            )
            window.host(LogConsoleView())
            return window
        }
    }

    func showCheatsheet() {
        cheatsheetWindow.show {
            ShellWindow(
                title: #localized("menu.shortcutsCheatsheet"),
                contentSize: NSSize(width: 460, height: 460),
                minimumSize: NSSize(width: 380, height: 280),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
            )
        } prepare: { [weak self] window in
            guard let self else { return }

            window.host(ShortcutsCheatsheetView(
                menuState: menuState,
                scheme: model.appSettings.commandKeyScheme,
                overrides: model.appSettings.commandShortcuts,
            ))
        }
    }

    func showReleaseNotes() {
        releaseNotesWindow.show {
            let window = ShellWindow(
                title: #localized("menu.releaseNotes"),
                contentSize: NSSize(width: 460, height: 560),
                minimumSize: NSSize(width: 380, height: 420),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
            )
            window.host(ChangelogBrowser())
            return window
        }
    }

    func showViewOptions() {
        guard let browser = model.browserExtension else {
            browseArchive()
            return
        }

        viewOptionsWindow.show {
            let window = ShellWindow(
                title: #localized("settings.viewOptions"),
                contentSize: NSSize(width: 560, height: 620),
                styleMask: [.titled, .closable, .utilityWindow],
                floating: true,
            )
            window.window?.center()
            window.host(BrowserViewOptions(model: browser) { [weak window] in
                window?.close()
            })
            return window
        }
    }
}
