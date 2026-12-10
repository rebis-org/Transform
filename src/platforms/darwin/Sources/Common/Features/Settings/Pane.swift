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

@MemberwiseInit(access: "package")
package struct PaneSearch: Sendable {
    package var optionKeys: [String] = []
    package var standardOptionKeys: [String] = []
    package var keywords: [String] = []
    package var scope: SettingsScope = .streamlined
}

@MemberwiseInit(access: "package")
package struct PaneInfo: Sendable {
    package var title: LocalizedStringResource
    package var symbol: String
    package var macOS: Bool
    package var iOS: Bool
    package var sidebarGroup: Int?
    package var sidebarOrder: Int
    package var sections: [SettingsSection] = []
    package var search: PaneSearch?
}

extension SettingsPane {
    package var info: PaneInfo {
        switch self {
        case .general:
            PaneInfo(
                title: "settings.general", symbol: "gearshape", macOS: true, iOS: true,
                sidebarGroup: 0, sidebarOrder: 0, sections: GeneralSections.all,
            )

        case .archives:
            PaneInfo(
                title: "settings.archives", symbol: "archivebox", macOS: true, iOS: true,
                sidebarGroup: 1, sidebarOrder: 0, sections: ArchivesSections.all,
            )

        case .template:
            PaneInfo(
                title: "settings.presets.title", symbol: "square.stack.3d.up", macOS: true, iOS: true,
                sidebarGroup: 1, sidebarOrder: 2, sections: PresetsSections.all, search: PresetsPane.search,
            )

        case .extensions:
            PaneInfo(
                title: "settings.extensions", symbol: "puzzlepiece", macOS: true, iOS: false,
                sidebarGroup: 0, sidebarOrder: 1, sections: Self.extensionSections,
            )

        case .shortcuts:
            PaneInfo(
                title: "settings.shortcutsPane", symbol: "command", macOS: true, iOS: false,
                sidebarGroup: 0, sidebarOrder: 3, sections: Self.shortcutSections,
            )

        case .mods:
            #if MODS_DISABLED
                PaneInfo(
                    title: "settings.mods", symbol: "puzzlepiece.extension", macOS: true, iOS: false,
                    sidebarGroup: 0, sidebarOrder: 2,
                )
            #else
                PaneInfo(
                    title: "settings.mods", symbol: "puzzlepiece.extension", macOS: true, iOS: false,
                    sidebarGroup: 0, sidebarOrder: 2, search: PaneSearch(
                        optionKeys: ["settings.mods.limits"],
                        keywords: [
                            "mods", "limits", "limit", "budget", "quota", "heap", "memory",
                            "cpu", "timer", "sandbox", "restart",
                        ],
                    ),
                )
            #endif

        case .engine:
            PaneInfo(
                title: "settings.engine.title", symbol: "engine.combustion", macOS: true, iOS: true,
                sidebarGroup: 1, sidebarOrder: 1, sections: EngineSections.all,
            )

        case .exclusions:
            PaneInfo(
                title: "options.exclusions", symbol: "xmark.circle", macOS: true, iOS: true,
                sidebarGroup: 1, sidebarOrder: 3, sections: ExclusionSections.all, search: ExclusionsPane.search,
            )

        case .diagnostics:
            PaneInfo(
                title: "settings.diagnostics.title", symbol: "stethoscope", macOS: true, iOS: true,
                sidebarGroup: 2, sidebarOrder: 0, sections: DiagnosticsSections.all,
            )

        case .assistant:
            PaneInfo(
                title: "settings.assistant", symbol: "sparkles", macOS: true, iOS: true,
                sidebarGroup: 2, sidebarOrder: 1, search: AssistantPane.search,
            )

        case .paid:
            PaneInfo(
                title: "settings.pane.paid", symbol: "star.circle", macOS: true, iOS: true,
                sidebarGroup: 2, sidebarOrder: 2, search: PaneSearch(
                    keywords: ["paid", "subscription", "upgrade", "restore", "purchase", "lifetime"],
                ),
            )

        case .licenses:
            PaneInfo(
                title: "licenses.title", symbol: "doc.plaintext", macOS: true, iOS: false,
                sidebarGroup: 2, sidebarOrder: 3, search: PaneSearch(
                    keywords: ["licenses", "third", "party", "notices"],
                ),
            )

        case .changelog:
            PaneInfo(
                title: "changelog.title", symbol: "newspaper", macOS: false, iOS: true,
                sidebarGroup: nil, sidebarOrder: 0, search: PaneSearch(
                    keywords: ["changelog", "release", "notes", "news", "version", "what's new"],
                ),
            )
        }
    }

    public var title: LocalizedStringResource {
        info.title
    }

    public var systemImage: String {
        info.symbol
    }

    package static var modsCompiledIn: Bool {
        #if MODS_DISABLED
            false
        #else
            true
        #endif
    }

    package var isVisibleOnCurrentPlatform: Bool {
        #if canImport(AppKit)
            info.macOS && (Self.modsCompiledIn || self != .mods)
        #else
            info.iOS
        #endif
    }

    public static var macOSPanes: [Self] {
        allCases.filter { $0.info.macOS && (modsCompiledIn || $0 != .mods) }
    }

    public var visiblePanes: [Self] {
        #if canImport(AppKit)
            Self.macOSPanes
        #else
            Self.allCases.filter(\.info.iOS)
        #endif
    }

    package static var catalogPanes: [Self] {
        allCases.filter(\.isVisibleOnCurrentPlatform)
    }

    private static var extensionSections: [SettingsSection] {
        #if canImport(AppKit)
            ExtensionsSections.all
        #else
            []
        #endif
    }

    private static var shortcutSections: [SettingsSection] {
        #if canImport(AppKit)
            ShortcutsSections.all
        #else
            []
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
    public static let macOSSidebarSections: [SettingsSidebarSection] = [
        sidebarSection("settings.app", group: 0),

        sidebarSection("settings.sidebar.formats", group: 1),
        sidebarSection("settings.support", group: 2),
    ]

    private static func sidebarSection(_ title: LocalizedStringResource, group: Int) -> SettingsSidebarSection {
        SettingsSidebarSection(
            title: title,
            panes: macOSPanes
                .filter { $0.info.sidebarGroup == group }
                .sorted { $0.info.sidebarOrder < $1.info.sidebarOrder },
        )
    }
}

@MainActor
package func settingsDetail(for pane: SettingsPane, model: SettingsModel) -> some View {
    paneDetail(for: pane, model: model)
        .environment(
            \.settingsSectionHighlight,
            model.state.highlightedSectionID.map {
                SettingsSectionHighlight(sectionID: $0, token: model.state.highlightToken)
            },
        )

        .task(id: model.state.highlightToken) { @MainActor in
            guard model.state.highlightedSectionID != nil else { return }

            try? await Task.sleep(for: .seconds(1.6))
            model.clearSectionHighlight()
        }
}

package struct SettingsPaneView<Content: View>: View {
    @ContentBuilder let content: Content

    package init(@ContentBuilder content: () -> Content) {
        self.content = content()
    }

    package var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor
private func paneDetail(for pane: SettingsPane, model: SettingsModel) -> some View {
    let content: AnyView = switch pane {
    case .general:
        AnyView(GeneralSettingsPane(model: model))

    case .archives:
        AnyView(ArchivesSettingsPane(model: model))

    case .template:
        AnyView(PresetsSettingsPane(model: model))

    case .extensions:
        #if canImport(AppKit)
            AnyView(ExtensionsSettingsPane(model: model))
        #else
            AnyView(EmptyView())
        #endif

    case .shortcuts:
        #if canImport(AppKit)
            AnyView(ShortcutsSettingsPane(model: model))
        #else
            AnyView(EmptyView())
        #endif

    case .engine:
        AnyView(EngineSettingsPane(model: model))

    case .exclusions:
        AnyView(ExclusionsSettingsPane(model: model))

    case .diagnostics:
        AnyView(DiagnosticsSettingsPane(model: model))

    case .paid:
        AnyView(SettingsPaidPane())

    case .licenses:
        AnyView(SettingsLicensesPane())

    case .changelog:
        AnyView(SettingsChangelogPane())

    case .mods:
        model.modsDetail?(model) ?? AnyView(EmptyView())

    case .assistant:
        AnyView(AssistantSettingsPane(
            model: model,
            scope: model.settings.showsAllSettings ? .standard : .streamlined,
        ))
    }

    return PaidScopeLock(isStandardScope: model.settings.showsAllSettings) { content }
}
