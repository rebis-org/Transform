public import Foundation
import Backend
import Macros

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
    case spotlight = "spotlight"

    #if canImport(AppKit)
        public var toolbarIdentifier: NSToolbarItem.Identifier {
            NSToolbarItem.Identifier(rawValue)
        }
    #endif

    private struct Spec {
        var label: String
        var menuLabel: String?
        var tooltip: String?
        var symbol: String?
        var finder: String?
        var commander: String?
        var isToolbarItem = false
        var isRemappable = false
        var validation: KeyPath<AquaMenu, Bool>?
    }

    private static func spec(
        _ label: String,
        menuLabel: String? = nil,
        tooltip: String? = nil,
        symbol: String? = nil,
        finder: String? = nil,
        commander: String? = nil,
        isToolbarItem: Bool = false,
        isRemappable: Bool = false,
        validation: KeyPath<AquaMenu, Bool>? = nil,
    ) -> Spec {
        Spec(
            label: label,
            menuLabel: menuLabel,
            tooltip: tooltip,
            symbol: symbol,
            finder: finder,
            commander: commander,
            isToolbarItem: isToolbarItem,
            isRemappable: isRemappable,
            validation: validation,
        )
    }

    private static func operationSpec(
        _ action: ActionRequest,
        finder: String,
        commander: String,
    ) -> Spec {
        let row = OperationTable.spec(for: action)
        return spec(
            row?.label ?? "operation.\(action.rawValue)",
            menuLabel: row?.menuLabelKey,
            tooltip: row?.tooltipKey,
            symbol: row?.symbol,
            finder: finder,
            commander: commander,
            isToolbarItem: true,
            isRemappable: true,
        )
    }

    private var spec: Spec {
        switch self {
        case .archive:
            Self.operationSpec(.archive, finder: "cmd+shift+n", commander: "f5")

        case .unarchive:
            Self.operationSpec(.unarchive, finder: "cmd+e", commander: "f6")

        case .compress:
            Self.operationSpec(.compress, finder: "cmd+shift+c", commander: "f7")

        case .decompress:
            Self.operationSpec(.decompress, finder: "cmd+d", commander: "f8")

        case .browseArchive:
            Self.spec(
                "browser.title",
                menuLabel: "home.browse",
                tooltip: "command.browseArchivesContents",
                symbol: "archivebox",
                finder: "cmd+shift+b",
                commander: "f3",
                isToolbarItem: true,
                isRemappable: true,
                validation: \.canBrowseArchive,
            )

        case .mountInFinder:
            Self.spec(
                "command.mountFinder",
                finder: "cmd+shift+m",
                isRemappable: true,
                validation: \.canBrowseArchive,
            )

        case .settings:
            Self.spec(
                "settings.title",
                tooltip: "command.openTransformSettings",
                symbol: "gearshape",
                isToolbarItem: true,
            )

        case .close:
            Self.spec("common.close", finder: "cmd+w")

        case .toggleToolbar:
            Self.spec("common.toolbar", finder: "cmd+opt+t", isRemappable: true)

        case .customizeToolbar:
            Self.spec("menu.customizeToolbar")

        case .runOperation:
            Self.spec(
                "command.run",
                finder: "cmd+r",
                commander: "f9",
                isRemappable: true,
                validation: \.canRunCurrentOperation,
            )

        case .cancelOperation:
            Self.spec(
                "common.cancel",
                finder: "cmd+.",
                commander: "f10",
                isRemappable: true,
                validation: \.canCancelCurrentOperation,
            )

        case .toggleProgressHUD:
            Self.spec("command.progressPanel")

        case .showViewOptions:
            Self.spec("settings.viewOptions", finder: "cmd+j")

        case .viewModeList:
            Self.spec("common.list", finder: "cmd+1")

        case .viewModeIcon:
            Self.spec("common.icon", finder: "cmd+2")

        case .viewModeColumn:
            Self.spec("browser.column", finder: "cmd+3")

        case .viewModeOutline:
            Self.spec("browser.outline", finder: "cmd+4")

        case .sortByName:
            Self.spec("common.name")

        case .sortBySize:
            Self.spec("common.size")

        case .sortByKind:
            Self.spec("common.kind")

        case .sortByDate:
            Self.spec("settings.date")

        case .sortByCompressed:
            Self.spec("settings.compressedSize")

        case .sortAscending:
            Self.spec("settings.sortAscending")

        case .sortDescending:
            Self.spec("settings.sortDescending")

        case .toggleHiddenFiles:
            Self.spec(
                "settings.browser.showHidden",
                finder: "cmd+shift+.",
                commander: "ctrl+h",
                isRemappable: true,
            )

        case .togglePathBar:
            Self.spec(
                "settings.browser.showPathBar",
                finder: "cmd+opt+p",
                commander: "f2",
                isRemappable: true,
            )

        case .showHelp:
            Self.spec("menu.help")

        case .openGitHubDiscussions:
            Self.spec("command.githubDiscussions")

        case .showMainWindow:
            Self.spec("menu.showMainWindow", finder: "cmd+n", isRemappable: true)

        case .verifyChecksum:
            Self.spec(
                "command.checksum",
                tooltip: "command.checksumTooltip",
                finder: "cmd+shift+k",
                commander: "f11",
                isRemappable: true,
            )

        case .spotlight:
            Self.spec(
                "command.spotlight",
                tooltip: "command.spotlightTooltip",
                finder: "cmd+shift+p",
                isRemappable: true,
            )
        }
    }

    public var labelKey: String {
        spec.label
    }

    public var menuLabelKey: String {
        spec.menuLabel ?? spec.label
    }

    public func label(locale: Locale) -> String {
        LocalizationTable.string(labelKey, locale: locale)
    }

    public func menuLabel(snapshot: AquaMenu, locale: Locale) -> String {
        switch self {
        case .toggleToolbar:
            LocalizationTable.string(
                snapshot.showsToolbar ? "menu.hideToolbar" : "menu.showToolbar",
                locale: locale,
            )

        case .toggleProgressHUD:
            LocalizationTable.string(
                snapshot.showsProgressHUD ? "command.hideProgressPanel" : "command.showProgressPanel",
                locale: locale,
            )

        default:
            LocalizationTable.string(menuLabelKey, locale: locale)
        }
    }

    public var tooltipKey: String? {
        spec.tooltip
    }

    public func toolTip(locale: Locale) -> String? {
        tooltipKey.map { LocalizationTable.string($0, locale: locale) }
    }

    public var symbolName: String? {
        spec.symbol
    }

    public func builtinKey(for scheme: CommandKeyScheme) -> CommandKey? {
        let token =
            if scheme == .commander {
                spec.commander ?? spec.finder
            } else {
                spec.finder
            }
        return token.flatMap(CommandKey.init(token:))
    }

    public func key(for scheme: CommandKeyScheme, overrides: [String: String]) -> CommandKey? {
        guard let token = overrides[rawValue] else { return builtinKey(for: scheme) }

        return CommandKey(token: token) ?? builtinKey(for: scheme)
    }

    public var borrowsFinderKey: Bool {
        spec.commander == nil
    }

    public static var remappable: [Self] {
        allCases.filter(\.isRemappable)
    }

    public var isRemappable: Bool {
        spec.isRemappable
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
        if self == .toggleToolbar { "command.toggleToolbar" } else { menuLabelKey }
    }

    public var validation: KeyPath<AquaMenu, Bool>? {
        spec.validation
    }

    public var isToolbarItem: Bool {
        spec.isToolbarItem
    }

    public static var toolbarItems: [Self] {
        allCases.filter(\.isToolbarItem)
    }
}
