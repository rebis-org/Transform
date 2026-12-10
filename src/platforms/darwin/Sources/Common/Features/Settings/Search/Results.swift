public import Backend
public import SwiftUI
import Design
import Foundation
import Macros
import Shared
import Substrate

package struct SettingsSearchResults: View {
    let query: String
    let select: (SettingsSearchEntry) -> Void

    let visiblePanes: [SettingsPane]

    let scope: SettingsScope

    let tuning: SearchTuning
    let assistantEnabled: Bool
    let assistantSource: AssistantSource
    @Environment(\.assistant)
    private var assistant
    @State private var isPresentingAssistant = false

    package init(
        query: String,
        select: @escaping (SettingsSearchEntry) -> Void,
        visiblePanes: [SettingsPane],
        scope: SettingsScope,
        tuning: SearchTuning,
        assistantEnabled: Bool,
        assistantSource: AssistantSource,
    ) {
        self.query = query
        self.select = select
        self.visiblePanes = visiblePanes
        self.scope = scope
        self.tuning = tuning
        self.assistantEnabled = assistantEnabled
        self.assistantSource = assistantSource
    }

    package var body: some View {
        let results = SettingsSearchIndex
            .results(for: BrowserSearchMatcher(query: query, tuning: tuning), scope: scope)
            .filter { visiblePanes.contains($0.pane) }

        VStack(spacing: 0) {
            if showsAssistantRow {
                assistantRow(query: query)
                    .padding(.top, Dimensions.Layout.base)
            }

            if results.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { entry in
                            resultRow(entry)
                            Divider()
                        }
                    }
                    .padding(.vertical, Dimensions.Layout.base)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .sheet(isPresented: $isPresentingAssistant) {
            SettingsAssistantSheet(
                initialQuestion: query,
                scope: scope,
                onDismiss: { isPresentingAssistant = false },
                onOpenSettings: { select(SettingsSearchEntry(pane: .assistant)) },
                source: assistantSource,
            )
        }
    }

    private var showsAssistantRow: Bool {
        assistant != nil && assistantEnabled
    }

    private func searchRow(
        icon: String,
        title: String,
        subtitle: String?,
        showsChevron: Bool,
        titleLineLimit: Int?,
        identifier: String,
        action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            ListRow(
                hoverHighlight: true,
                padding: EdgeInsets(
                    top: Dimensions.Row.verticalInset,
                    leading: Dimensions.Layout.base,
                    bottom: Dimensions.Row.verticalInset,
                    trailing: Dimensions.Layout.base,
                ),
                icon: {
                    Image(systemName: icon)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: Dimensions.Row.iconColumn)
                        .accessibilityHidden(true)
                },
                title: {
                    Text(verbatim: title)
                        .foregroundStyle(.primary)
                        .lineLimit(titleLineLimit)
                },
                caption: {
                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                },
                trailing: {
                    if showsChevron {
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                },
            )

            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(identifier)
        }
        .buttonStyle(.plain)
    }

    private func resultRow(_ entry: SettingsSearchEntry) -> some View {
        searchRow(
            icon: entry.pane.systemImage,
            title: entry.title,
            subtitle: entry.breadcrumb,
            showsChevron: true,
            titleLineLimit: nil,
            identifier: "settings.search.\(entry.id)",
        ) {
            select(entry)
        }
    }

    @ContentBuilder
    private func assistantRow(query: String) -> some View {
        searchRow(
            icon: "sparkles",
            title: #localized("settings.search.assistant", query),
            subtitle: nil,
            showsChevron: false,
            titleLineLimit: 1,
            identifier: "settings.search.assistant",
        ) {
            isPresentingAssistant = true
        }
        Divider()
    }
}
