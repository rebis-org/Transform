#if canImport(AppKit)
    package import SwiftUI
    import Backend
    import Macros
    import Shared

    @MemberwiseInit(access: "internal")
    struct WindowSettingsSection: View {
        @Bindable private var model: SettingsModel
        @State private var confirmsFrameReset: Bool = false

        var body: some View {
            Section {
                SettingsToggleRow(
                    titleKey: "settings.window.showsAtLaunch",
                    isOn: $model.settings.showsWorkbenchWindowAtLaunch,
                    forcedKey: AppSettingsModel.Key.showsWorkbenchWindowAtLaunchName,
                    domain: .standard,
                    identifier: "settings.general.window.showsAtLaunch",
                )

                SettingsToggleRow(titleKey: "settings.rememberMainWindowSizePosition", isOn: $model.settings.window.remembersFrame, forcedKey: AppSettingsModel.Key.rememberMainWindowFrameName, domain: .standard, identifier: "settings.general.window.rememberFrame")
            } header: {
                SettingsSectionHeader(GeneralSections.window) {
                    Button(#localized("settings.resetWindow")) { confirmsFrameReset = true }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(!model.settings.window.remembersFrame || model.settings.window.frameString == nil)
                        .accessibilityIdentifier("settings.general.window.resetFrame")
                }
            } footer: {
                EmptyView()
            }
            .alert(#localized("settings.resetWindow"), isPresented: $confirmsFrameReset) {
                Button(#localized("settings.reset"), role: .destructive) { model.resetMainWindowFrame() }
                    .accessibilityIdentifier("settings.general.window.confirmReset")
                Button(#localized("common.cancel"), role: .cancel) {}
                    .accessibilityIdentifier("settings.general.window.cancelReset")
            }
        }
    }

    extension GeneralSections {
        static let window = SettingsSection(
            pane: .general,
            key: "settings.window.section",
            optionKeys: [
                "settings.window.showsAtLaunch",
                "settings.rememberMainWindowSizePosition",
                "settings.resetWindow",
            ],
            keywords: ["window", "size", "position", "tabbing", "toolbar", "launch", "quit", "frame"],
            keyNames: { AppSettingsModel.windowKeyNames },
            domain: .standard,
        )
    }
#endif
