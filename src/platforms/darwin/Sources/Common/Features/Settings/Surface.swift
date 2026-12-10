#if canImport(AppKit)
    public import SwiftUI
    import Backend
    import Macros
    import Shared

    public struct SettingsView: View {
        let model: SettingsModel

        @Environment(\.settingsSelectionDidChange)
        private var selectionDidChange

        public init(model: SettingsModel) {
            self.model = model
        }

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

        private func select(_ entry: SettingsSearchEntry) {
            model.selectPane(entry.pane)
            model.noteSectionHighlight(entry.sectionID)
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
