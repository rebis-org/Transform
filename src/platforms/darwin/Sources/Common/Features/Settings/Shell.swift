public import SwiftUI
import Backend
import Macros
import Shared

#if canImport(AppKit)
    @MemberwiseInit
    public struct SettingsView: View {
        let model: SettingsModel

        @Environment(\.settingsSelectionDidChange)
        private var selectionDidChange

        public var body: some View {
            Group {
                if model.state.searchQuery.isEmpty {
                    detail
                } else {
                    SettingsSearchResults(
                        query: model.state.searchQuery,
                        select: select,
                        visiblePanes: visible,
                        scope: model.settings.showsAllSettings ? .standard : .streamlined,
                        tuning: model.settings.searchTuning,
                        assistantEnabled: model.settings.assistant.enabled,
                        assistantSource: model.settings.assistant.source,
                        settings: model.settings,
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .exportErrorAlert(model: model)
        }

        private var visible: [SettingsPane] {
            SettingsPane.macOSPanes
        }

        private var detail: some View {
            let pane = visible.contains(model.state.selectedPane) ? model.state.selectedPane : .general
            return settingsDetail(for: pane, model: model)
                .id(pane)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        private func select(_ result: SettingsSearchResult) {
            model.selectPane(result.entry.pane)
            model.noteHighlight(
                sectionID: result.entry.sectionID,
                rowID: result.row?.identifier,
                paneScope: result.entry.paneScope,
            )
            model.setSearchQuery("")
            if let selectionDidChange {
                selectionDidChange()
            }
        }
    }

    @MemberwiseInit
    public struct SettingsSelectionAction: Sendable {
        private let action: @MainActor @Sendable () -> Void

        @MainActor
        public func callAsFunction() {
            action()
        }
    }

    private struct SettingsSelectionDidChangeKey: EnvironmentKey {
        static let defaultValue: SettingsSelectionAction? = nil
    }

    extension EnvironmentValues {
        public var settingsSelectionDidChange: SettingsSelectionAction? {
            get { self[SettingsSelectionDidChangeKey.self] }
            set { self[SettingsSelectionDidChangeKey.self] = newValue }
        }
    }
#endif

extension View {
    package func exportErrorAlert(model: SettingsModel) -> some View {
        alert(
            model.state.exportError ?? #localized("common.operationFailed"),
            isPresented: Binding(
                get: { model.state.exportError != nil },
                set: { if !$0 { model.dismissExportError() } },
            ),
        ) {
            Button(#localized("menu.ok")) { model.dismissExportError() }
        }
    }
}

package struct SettingsPaneView<Content: View>: View {
    @ContentBuilder let content: Content
    @Environment(\.settingsSectionHighlight) private var highlight

    package init(@ContentBuilder content: () -> Content) {
        self.content = content()
    }

    package var body: some View {
        ScrollViewReader { proxy in
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .task(id: highlight?.token) {
                    guard let rowID = highlight?.rowID else { return }

                    for _ in 0 ..< 6 {
                        await Task.yield()
                        try? await Task.sleep(for: .milliseconds(50))
                        guard !Task.isCancelled else { return }

                        proxy.scrollTo(rowID, anchor: .center)
                    }
                }
        }
    }
}
