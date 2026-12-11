import AppKit
import AquaApp
import Backend
import Home
import Shared

extension AquaSpotlightController {
    func menuRows() -> [SpotlightRow] {
        guard let mainMenu = NSApp.mainMenu else { return [] }

        var rows: [SpotlightRow] = []
        func collect(_ menu: NSMenu, path: [String]) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()

            for item in menu.items {
                guard !item.isSeparatorItem, !item.isHidden, !item.isAlternate, !item.title.isEmpty
                else { continue }

                let path = path + [item.title]
                if let submenu = item.submenu {
                    collect(submenu, path: path)
                    continue
                }
                guard let command = item.representedObject as? WorkbenchCommand, item.isEnabled
                else { continue }

                let subtitle = path.dropLast().joined(separator: " \u{203A} ")
                rows.append(SpotlightRow(
                    id: "command:\(command.rawValue)",
                    kind: .command,
                    title: item.title,
                    subtitle: subtitle,
                    symbol: command.symbolName ?? "command",
                    shortcut: Self.shortcut(for: item),
                    terms: [item.title, subtitle],
                    subject: .command(command),
                ))
            }
        }
        collect(mainMenu, path: [])
        return rows
    }

    func archiveRows() -> [SpotlightRow] {
        app.home.state.recentArchives.map { url in
            let folder = url.deletingLastPathComponent().path
            return SpotlightRow(
                id: "archive:\(url.absoluteString)",
                kind: .archive,
                title: url.lastPathComponent,
                subtitle: folder,
                symbol: "clock",
                shortcut: nil,
                terms: [url.lastPathComponent, folder],
                subject: .archive(url),
            )
        }
    }

    private static func shortcut(for item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return nil }

        let mask = item.keyEquivalentModifierMask
        var text = ""
        if mask.contains(.control) { text += "\u{2303}" }
        if mask.contains(.option) { text += "\u{2325}" }
        if mask.contains(.shift) || key.lowercased() != key { text += "\u{21E7}" }
        if mask.contains(.command) { text += "\u{2318}" }
        return text + keyName(key)
    }

    private static let keyNames: [String: String] = [
        "\n": "\u{23CE}",
        "\r": "\u{23CE}",
        "\t": "\u{21E5}",
        " ": "Space",
        "\u{8}": "\u{232B}",
        "\u{7F}": "\u{2326}",
        "\u{1B}": "\u{238B}",
        "\u{F700}": "\u{2191}",
        "\u{F701}": "\u{2193}",
        "\u{F702}": "\u{2190}",
        "\u{F703}": "\u{2192}",
        "\u{F704}": "F1",
        "\u{F705}": "F2",
        "\u{F706}": "F3",
        "\u{F707}": "F4",
        "\u{F708}": "F5",
        "\u{F709}": "F6",
        "\u{F70A}": "F7",
        "\u{F70B}": "F8",
        "\u{F70C}": "F9",
        "\u{F70D}": "F10",
        "\u{F70E}": "F11",
        "\u{F70F}": "F12",
    ]

    private static func keyName(_ key: String) -> String {
        keyNames[key] ?? key.uppercased()
    }
}
