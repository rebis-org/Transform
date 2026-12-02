public import Foundation
import Backend
import Macros
import Observation

#if canImport(AppKit)
    public import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

public enum WorkbenchCommand: String, CaseIterable, Sendable {
    case archive = "archive"
    case unarchive = "unarchive"
    case compress = "compress"
    case decompress = "decompress"
    case browseArchive = "browseArchive"
    case mountInFinder = "mountInFinder"
    case settings = "settings"
    case close = "close"
    case toggleToolbar = "toggleToolbar"
    case customizeToolbar = "customizeToolbar"
    case runOperation = "runOperation"
    case cancelOperation = "cancelOperation"
    case toggleProgressHUD = "toggleProgressHUD"
    case showViewOptions = "showViewOptions"
    case viewModeList = "viewModeList"
    case viewModeIcon = "viewModeIcon"
    case viewModeColumn = "viewModeColumn"
    case viewModeOutline = "viewModeOutline"
    case sortByName = "sortByName"
    case sortBySize = "sortBySize"
    case sortByKind = "sortByKind"
    case sortByDate = "sortByDate"
    case sortByCompressed = "sortByCompressed"
    case sortAscending = "sortAscending"
    case sortDescending = "sortDescending"
    case toggleHiddenFiles = "toggleHiddenFiles"
    case togglePathBar = "togglePathBar"
    case showHelp = "showHelp"
    case openGitHubDiscussions = "openGitHubDiscussions"
    case showMainWindow = "showMainWindow"
    case verifyChecksum = "verifyChecksum"
    case showLog = "showLog"
    case spotlight = "spotlight"

    #if canImport(AppKit)
        public var toolbarIdentifier: NSToolbarItem.Identifier {
            NSToolbarItem.Identifier(rawValue)
        }
    #endif

    private enum MenuCondition: Sendable {
        case canRunCurrentOperation
        case canCancelCurrentOperation
        case canBrowseArchive
        case showsToolbar
        case showsProgressHUD

        var keyPath: KeyPath<AquaMenu, Bool> {
            switch self {
            case .canRunCurrentOperation:
                \.canRunCurrentOperation

            case .canCancelCurrentOperation:
                \.canCancelCurrentOperation

            case .canBrowseArchive:
                \.canBrowseArchive

            case .showsToolbar:
                \.showsToolbar

            case .showsProgressHUD:
                \.showsProgressHUD
            }
        }
    }

    private enum MenuLabel {
        case key(String)
        case toggle(hidden: String, shown: String, condition: MenuCondition)
    }

    @MemberwiseInit(access: "fileprivate")
    private struct Row {
        var label: String
        var menuLabel: MenuLabel?
        var remappableLabel: String?
        var tooltip: String?
        var symbol: String?
        var finder: String?
        var commander: String?
        var isToolbarItem: Bool = false
        var isRemappable: Bool = false
        var validation: MenuCondition?
    }

    private static let rows: [Row] = [
        operationRow(.archive, finder: "cmd+shift+n", commander: "f5"),
        operationRow(.unarchive, finder: "cmd+e", commander: "f6"),
        operationRow(.compress, finder: "cmd+shift+c", commander: "f7"),
        operationRow(.decompress, finder: "cmd+d", commander: "f8"),
        Row(
            label: "browser.title",
            menuLabel: .key("home.browse"),
            tooltip: "command.browseArchivesContents",
            symbol: "archivebox",
            finder: "cmd+shift+b",
            commander: "f3",
            isToolbarItem: true,
            isRemappable: true,
            validation: .canBrowseArchive,
        ),
        Row(
            label: "command.mountFinder",
            finder: "cmd+shift+m",
            isRemappable: true,
            validation: .canBrowseArchive,
        ),
        Row(
            label: "settings.title",
            tooltip: "command.openTransformSettings",
            symbol: "gearshape",
            isToolbarItem: true,
        ),
        Row(label: "common.close", finder: "cmd+w"),
        Row(
            label: "common.toolbar",
            menuLabel: .toggle(hidden: "menu.showToolbar", shown: "menu.hideToolbar", condition: .showsToolbar),
            remappableLabel: "command.toggleToolbar",
            finder: "cmd+opt+t",
            isRemappable: true,
        ),
        Row(label: "menu.customizeToolbar"),
        Row(
            label: "command.run",
            finder: "cmd+r",
            commander: "f9",
            isRemappable: true,
            validation: .canRunCurrentOperation,
        ),
        Row(
            label: "common.cancel",
            finder: "cmd+.",
            commander: "f10",
            isRemappable: true,
            validation: .canCancelCurrentOperation,
        ),
        Row(
            label: "command.progressPanel",
            menuLabel: .toggle(hidden: "command.showProgressPanel", shown: "command.hideProgressPanel", condition: .showsProgressHUD),
        ),
        Row(label: "settings.viewOptions", finder: "cmd+j"),
        Row(label: "common.list", finder: "cmd+1"),
        Row(label: "common.icon", finder: "cmd+2"),
        Row(label: "browser.column", finder: "cmd+3"),
        Row(label: "browser.outline", finder: "cmd+4"),
        Row(label: "common.name"),
        Row(label: "common.size"),
        Row(label: "common.kind"),
        Row(label: "settings.date"),
        Row(label: "settings.compressedSize"),
        Row(label: "settings.sortAscending"),
        Row(label: "settings.sortDescending"),
        Row(
            label: "settings.browser.showHidden",
            finder: "cmd+shift+.",
            commander: "ctrl+h",
            isRemappable: true,
        ),
        Row(
            label: "settings.browser.showPathBar",
            finder: "cmd+opt+p",
            commander: "f2",
            isRemappable: true,
        ),
        Row(label: "menu.help"),
        Row(label: "command.githubDiscussions"),
        Row(label: "menu.showMainWindow", finder: "cmd+n", isRemappable: true),
        Row(
            label: "command.checksum",
            tooltip: "command.checksumTooltip",
            finder: "cmd+shift+k",
            commander: "f11",
            isRemappable: true,
        ),
        Row(
            label: "command.log",
            tooltip: "command.logTooltip",
            finder: "cmd+shift+l",
            isRemappable: true,
        ),
        Row(
            label: "command.spotlight",
            tooltip: "command.spotlightTooltip",
            finder: "cmd+shift+p",
            isRemappable: true,
        ),
    ]

    private static func operationRow(
        _ action: ActionRequest,
        finder: String,
        commander: String,
    ) -> Row {
        let spec = OperationTable.spec(for: action)
        return Row(
            label: spec?.label ?? "operation.\(action.rawValue)",
            menuLabel: spec?.menuLabelKey.map(MenuLabel.key),
            tooltip: spec?.tooltipKey,
            symbol: spec?.symbol,
            finder: finder,
            commander: commander,
            isToolbarItem: true,
            isRemappable: true,
        )
    }

    private var row: Row {
        guard let index = Self.allCases.firstIndex(of: self) else {
            preconditionFailure("missing command row for \(rawValue)")
        }

        return Self.rows[index]
    }

    public var labelKey: String {
        row.label
    }

    public var menuLabelKey: String {
        switch row.menuLabel {
        case let .key(key):
            key

        case nil, .toggle:
            row.label
        }
    }

    public func label(locale: Locale) -> String {
        LocalizationTable.string(labelKey, locale: locale)
    }

    public func menuLabel(snapshot: AquaMenu, locale: Locale) -> String {
        switch row.menuLabel {
        case let .toggle(hidden, shown, condition):
            LocalizationTable.string(snapshot[keyPath: condition.keyPath] ? shown : hidden, locale: locale)

        case let .key(key):
            LocalizationTable.string(key, locale: locale)

        case nil:
            LocalizationTable.string(row.label, locale: locale)
        }
    }

    public var tooltipKey: String? {
        row.tooltip
    }

    public func toolTip(locale: Locale) -> String? {
        tooltipKey.map { LocalizationTable.string($0, locale: locale) }
    }

    public var symbolName: String? {
        row.symbol
    }

    public func builtinKey(for scheme: CommandKeyScheme) -> CommandKey? {
        let token =
            if scheme == .commander {
                row.commander ?? row.finder
            } else {
                row.finder
            }
        return token.flatMap(CommandKey.init(token:))
    }

    public func key(for scheme: CommandKeyScheme, overrides: [String: String]) -> CommandKey? {
        guard let token = overrides[rawValue] else { return builtinKey(for: scheme) }

        return CommandKey(token: token) ?? builtinKey(for: scheme)
    }

    public var borrowsFinderKey: Bool {
        row.commander == nil
    }

    public static var remappable: [Self] {
        allCases.filter(\.isRemappable)
    }

    public var isRemappable: Bool {
        row.isRemappable
    }

    public static func duplicateKeys(
        for scheme: CommandKeyScheme,
        overrides: [String: String],
    ) -> Set<CommandKey> {
        var counts: [CommandKey: Int] = [:]
        for command in allCases {
            guard let key = command.key(for: scheme, overrides: overrides) else { continue }

            counts[key, default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    public var remappableLabelKey: String {
        row.remappableLabel ?? menuLabelKey
    }

    public var validation: KeyPath<AquaMenu, Bool>? {
        row.validation?.keyPath
    }

    public var isToolbarItem: Bool {
        row.isToolbarItem
    }

    public static var toolbarItems: [Self] {
        allCases.filter(\.isToolbarItem)
    }
}

@MemberwiseInit
public struct AquaMenu: Equatable, Hashable, Sendable {
    public var canRunCurrentOperation: Bool
    public var canCancelCurrentOperation: Bool
    public var canBrowseArchive: Bool
    public var showsProgressHUD: Bool
    public var showsToolbar: Bool

    public static let initial = Self(
        canRunCurrentOperation: false,
        canCancelCurrentOperation: false,

        canBrowseArchive: true,
        showsProgressHUD: true,
        showsToolbar: true,
    )
}

@MainActor
@Observable
@MemberwiseInit
public final class AquaMenuState {
    public var snapshot: AquaMenu = .initial
    public var locale: Locale = .current

    public func apply(_ snapshot: AquaMenu) {
        self.snapshot = snapshot
    }

    public func apply(locale: Locale) {
        self.locale = locale
    }
}
