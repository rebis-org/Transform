import AppKit
import Backend
import FinderSync
import Macros

extension ActionRequest {
    var finderColumns: (visibility: Selection.Column, subject: Selection.Column) {
        switch self {
        case .open:
            (.archives, .archives)

        case .decompress:
            (.streams, .streams)

        case .unarchive:
            (.containers, .containers)

        case .compress:
            (.files, .files)

        case .archive:
            (.directories, .all)
        }
    }
}

struct Command: Sendable, Equatable {
    let tag: Int
    let row: ActionMenuRow

    var message: String { row.message }
    var title: String { row.title }
    var action: ActionRequest { row.action }
}

struct Menu: Sendable {
    static let openTag = -1

    let selection: Selection
    let preferences: FinderExtensionPreferences
    let root: URL

    var showsOpen: Bool {
        preferences.showsOpenItem && !selection[.archives].isEmpty
    }

    var commands: [Command] {
        ActionMenu.rows.enumerated().compactMap { index, row in
            guard preferences.shows(row), !selection[row.action.finderColumns.visibility].isEmpty else { return nil }

            return Command(tag: index, row: row)
        }
    }

    var isEmpty: Bool {
        commands.isEmpty && !showsOpen
    }

    func title(for row: ActionMenuRow) -> String {
        row.title
    }

    func request(for row: ActionMenuRow) -> ActionExtensionRequest? {
        let columns = row.action.finderColumns
        let sources = selection[columns.subject]
        guard !sources.isEmpty else { return nil }

        return ActionExtensionRequest(
            action: row.action,
            fileURLs: sources,
            destination: row.asksForDestination ? nil : root,
        )
    }

    func request(forTag tag: Int) -> ActionExtensionRequest? {
        if tag == Self.openTag {
            let files = selection[.archives]
            guard preferences.showsOpenItem, !files.isEmpty else { return nil }

            return ActionExtensionRequest(action: .open, fileURLs: files, destination: nil)
        }
        guard let row = ActionMenu.row(at: tag), preferences.shows(row) else { return nil }

        return request(for: row)
    }

    var openTitle: String {
        let verb = #localized("common.open")
        let files = selection[.archives]
        guard files.count == 1, let only = files.first else {
            return "\(verb) \(files.count) \(#localized("finder.archive.plural"))"
        }

        return "\(verb) \"\(only.lastPathComponent)\""
    }
}

@MemberwiseInit(access: "internal")
struct MenuBuilder: Sendable {
    var preferencesProvider: @Sendable () -> FinderExtensionPreferences = { .shared }

    init(preferences: FinderExtensionPreferences) {
        self.init { preferences }
    }

    func model(selection: Selection, root: URL) -> Menu {
        Menu(selection: selection, preferences: preferencesProvider(), root: root)
    }

    @MainActor
    func menu(
        for menuKind: FIMenuKind,
        selection: Selection,
        root: URL,
        target: AnyObject?,
    ) -> NSMenu {
        let menu = model(selection: selection, root: root)
        guard !menu.isEmpty else {
            return menuKind == .toolbarItemMenu ? emptyToolbarMenu() : NSMenu()
        }

        let submenu = NSMenu(title: #localized("app.name"))
        if menu.showsOpen {
            let item = submenu.addItem(
                title: menu.openTitle,
                action: #selector(FinderExtension.handleMenuAction(_:)),
                target: target,
            )
            item.tag = Menu.openTag
        }
        for command in menu.commands {
            let item = submenu.addItem(
                title: command.title,
                action: #selector(FinderExtension.handleMenuAction(_:)),
                target: target,
            )
            item.tag = command.tag
        }

        if menuKind == .toolbarItemMenu { return submenu }

        let outer = NSMenu(title: "")
        let rootItem = NSMenuItem(title: #localized("app.name"), action: nil, keyEquivalent: "")
        outer.setSubmenu(submenu, for: rootItem)
        outer.addItem(rootItem)
        return outer
    }

    @MainActor
    private func emptyToolbarMenu() -> NSMenu {
        let submenu = NSMenu(title: #localized("app.name"))
        let empty = NSMenuItem(
            title: #localized("finder.menu.noSelection"),
            action: nil,
            keyEquivalent: "",
        )
        empty.isEnabled = false
        submenu.addItem(empty)
        return submenu
    }
}

@MainActor
extension NSMenu {
    fileprivate func addItem(title: String, action: Selector?, target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        addItem(item)
        return item
    }
}
