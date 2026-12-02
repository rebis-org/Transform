public import Backend
public import SwiftUI
import Foundation
import Macros
import Shared

@CaseIdentifiable
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general = "general"
    case archives = "archives"
    case template = "template"
    case engine = "engine"
    case exclusions = "exclusions"
    case extensions = "extensions"
    case shortcuts = "shortcuts"
    case mods = "mods"
    case diagnostics = "diagnostics"
    case assistant = "assistant"
    case paid = "paid"
    case licenses = "licenses"
    case changelog = "changelog"
}

package enum SettingsScope: Int, Comparable, Sendable {
    case streamlined = 0
    case standard = 1

    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

@MemberwiseInit(access: "package")
package struct PaneSearch: Sendable {
    package var optionKeys: [String] = []
    package var standardOptionKeys: [String] = []
    package var keywords: [String] = []
    package var scope: SettingsScope = .streamlined
}

@MemberwiseInit(access: "package")
package struct PanePlatforms: OptionSet, Sendable {
    package let rawValue: Int

    package static let macOS = Self(rawValue: 1 << 0)
    package static let iOS = Self(rawValue: 1 << 1)
    package static let all: PanePlatforms = [.macOS, .iOS]

    package static var current: Self {
        #if canImport(AppKit)
            .macOS
        #else
            .iOS
        #endif
    }
}

package enum SettingsGroup: Int, CaseIterable, Sendable {
    case app = 0
    case operations = 1
    case integration = 2
    case support = 3

    package var title: LocalizedStringResource {
        switch self {
        case .app:
            "settings.app"

        case .operations:
            "settings.operations"

        case .integration:
            "settings.group.integration"

        case .support:
            "settings.support"
        }
    }
}

@MemberwiseInit(access: "package")
package struct SettingsPaneDescriptor: Sendable {
    package var pane: SettingsPane
    package var title: LocalizedStringResource
    package var symbol: String
    package var platforms: PanePlatforms
    package var group: SettingsGroup
    package var sections: [SettingsSection] = []
    package var search: PaneSearch?
    package var content: @MainActor @Sendable (SettingsModel) -> AnyView

    package var identifier: String {
        "settings.pane.\(pane.rawValue)"
    }

    package var isVisibleOnCurrentPlatform: Bool {
        platforms.contains(.current)
    }
}

enum SettingsPaneCatalog {
    static let rows: [SettingsPaneDescriptor] = [
        general,
        shortcuts,
        archives,
        template,
        exclusions,
        engine,
        extensions,
        mods,
        paid,
        assistant,
        diagnostics,
        licenses,
        changelog,
    ]

    static func descriptor(for pane: SettingsPane) -> SettingsPaneDescriptor {
        guard let row = rows.first(where: { $0.pane == pane }) else {
            preconditionFailure("no catalog row for pane \(pane.rawValue)")
        }

        return row
    }

    private static let general = SettingsPaneDescriptor(
        pane: .general,
        title: "settings.general",
        symbol: "gearshape",
        platforms: .all,
        group: .app,
        sections: GeneralSections.all,
    ) { AnyView(GeneralSettingsPane(model: $0)) }

    private static let shortcuts = SettingsPaneDescriptor(
        pane: .shortcuts,
        title: "settings.shortcutsPane",
        symbol: "command",
        platforms: .macOS,
        group: .app,
        sections: shortcutSections,
        content: shortcutContent,
    )

    private static let archives = SettingsPaneDescriptor(
        pane: .archives,
        title: "settings.archives",
        symbol: "archivebox",
        platforms: .all,
        group: .operations,
        sections: ArchivesSections.all,
    ) { AnyView(ArchivesSettingsPane(model: $0)) }

    private static let template = SettingsPaneDescriptor(
        pane: .template,
        title: "settings.presets.title",
        symbol: "square.stack.3d.up",
        platforms: .all,
        group: .operations,
        sections: PresetsSections.all,
        search: PresetsPane.search,
    ) { AnyView(PresetsSettingsPane(model: $0)) }

    private static let exclusions = SettingsPaneDescriptor(
        pane: .exclusions,
        title: "options.exclusions",
        symbol: "xmark.circle",
        platforms: .all,
        group: .operations,
        sections: ExclusionSections.all,
        search: ExclusionsPane.search,
    ) { AnyView(ExclusionsSettingsPane(model: $0)) }

    private static let engine = SettingsPaneDescriptor(
        pane: .engine,
        title: "settings.engine.title",
        symbol: "engine.combustion",
        platforms: .all,
        group: .operations,
        sections: EngineSections.all,
    ) { AnyView(EngineSettingsPane(model: $0)) }

    private static let extensions = SettingsPaneDescriptor(
        pane: .extensions,
        title: "settings.extensions",
        symbol: "puzzlepiece",
        platforms: .macOS,
        group: .integration,
        sections: extensionSections,
        content: extensionContent,
    )

    private static let mods: SettingsPaneDescriptor = {
        var row = SettingsPaneDescriptor(
            pane: .mods,
            title: "settings.mods",
            symbol: "puzzlepiece.extension",
            platforms: .macOS,
            group: .integration,
        ) { model in model.modsDetail?(model) ?? AnyView(EmptyView()) }
        #if MODS_DISABLED
            row.platforms = []
        #else
            row.search = PaneSearch(
                optionKeys: ["settings.mods.limits"],
                keywords: [
                    "mods", "limits", "limit", "budget", "quota", "heap", "memory",
                    "cpu", "timer", "sandbox", "restart",
                ],
            )
        #endif
        return row
    }()

    private static let paid = SettingsPaneDescriptor(
        pane: .paid,
        title: "settings.pane.paid",
        symbol: "star.circle",
        platforms: .all,
        group: .support,
        search: PaneSearch(
            keywords: ["paid", "subscription", "upgrade", "restore", "purchase", "lifetime"],
        ),
    ) { _ in AnyView(SettingsPaidPane()) }

    private static let assistant = SettingsPaneDescriptor(
        pane: .assistant,
        title: "settings.assistant",
        symbol: "sparkles",
        platforms: .all,
        group: .support,
        sections: [AssistantSections.enabled, AssistantSections.connection],
        search: AssistantPane.search,
    ) { model in
        AnyView(AssistantSettingsPane(
            model: model,
            scope: model.settings.showsAllSettings ? .standard : .streamlined,
        ))
    }

    private static let diagnostics = SettingsPaneDescriptor(
        pane: .diagnostics,
        title: "settings.diagnostics.title",
        symbol: "stethoscope",
        platforms: .all,
        group: .support,
        sections: DiagnosticsSections.all,
    ) { AnyView(DiagnosticsSettingsPane(model: $0)) }

    private static let licenses = SettingsPaneDescriptor(
        pane: .licenses,
        title: "licenses.title",
        symbol: "doc.plaintext",
        platforms: .macOS,
        group: .support,
        search: PaneSearch(
            keywords: ["licenses", "third", "party", "notices"],
        ),
    ) { _ in AnyView(SettingsLicensesPane()) }

    private static let changelog = SettingsPaneDescriptor(
        pane: .changelog,
        title: "changelog.title",
        symbol: "newspaper",
        platforms: .iOS,
        group: .support,
        search: PaneSearch(
            keywords: ["changelog", "release", "notes", "news", "version", "what's new"],
        ),
    ) { _ in AnyView(SettingsChangelogPane()) }

    #if canImport(AppKit)
        private static let shortcutSections = ShortcutsSections.all
        private static let extensionSections = ExtensionsSections.all
    #else
        private static let shortcutSections: [SettingsSection] = []
        private static let extensionSections: [SettingsSection] = []
    #endif

    @MainActor
    private static func shortcutContent(_ model: SettingsModel) -> AnyView {
        #if canImport(AppKit)
            AnyView(ShortcutsSettingsPane(model: model))
        #else
            AnyView(EmptyView())
        #endif
    }

    @MainActor
    private static func extensionContent(_ model: SettingsModel) -> AnyView {
        #if canImport(AppKit)
            AnyView(ExtensionsSettingsPane(model: model))
        #else
            AnyView(EmptyView())
        #endif
    }
}

@MemberwiseInit
public struct SettingsSidebarSection: Identifiable, Sendable {
    public let title: LocalizedStringResource
    public let panes: [SettingsPane]

    public var id: String {
        panes.first?.rawValue ?? ""
    }
}

extension SettingsPane {
    package var descriptor: SettingsPaneDescriptor {
        SettingsPaneCatalog.descriptor(for: self)
    }

    public var title: LocalizedStringResource {
        descriptor.title
    }

    public var systemImage: String {
        descriptor.symbol
    }

    public static var macOSPanes: [Self] {
        allCases.filter { $0.descriptor.platforms.contains(.macOS) }
    }

    public var visiblePanes: [Self] {
        #if canImport(AppKit)
            Self.macOSPanes
        #else
            Self.allCases.filter { $0.descriptor.platforms.contains(.iOS) }
        #endif
    }

    package static var catalogPanes: [Self] {
        sidebarSections.flatMap(\.panes)
    }

    public static var sidebarSections: [SettingsSidebarSection] {
        SettingsGroup.allCases.compactMap { group in
            let panes = SettingsPaneCatalog.rows
                .filter { $0.group == group && $0.isVisibleOnCurrentPlatform }
                .map(\.pane)
            guard !panes.isEmpty else { return nil }

            return SettingsSidebarSection(title: group.title, panes: panes)
        }
    }
}

@MainActor
package func settingsDetail(for pane: SettingsPane, model: SettingsModel) -> some View {
    PaidScopeLock(isStandardScope: model.settings.showsAllSettings) {
        SettingsPaneCatalog.descriptor(for: pane).content(model)
    }
    .environment(
        \.settingsSectionHighlight,
        model.state.highlightedSectionID.map {
            SettingsSectionHighlight(
                sectionID: $0,
                rowID: model.state.highlightedRowID,
                paneScope: model.state.highlightedPaneScope,
                token: model.state.highlightToken,
            )
        },
    )
    .task(id: model.state.highlightToken) { @MainActor in
        guard model.state.highlightedSectionID != nil else { return }

        try? await Task.sleep(for: .seconds(1.6))
        model.clearHighlight()
    }
}
