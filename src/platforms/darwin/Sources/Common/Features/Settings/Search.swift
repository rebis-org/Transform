public import Backend
public import Shared
public import SwiftUI
import Design
import Foundation
import Macros
import Substrate

@MemberwiseInit(access: "package")
package struct SettingsSearchCandidate: Sendable {
    package let text: String
    package let row: SettingsRow?
}

@MemberwiseInit(access: "private")
package struct SettingsSearchEntry: Identifiable, Sendable {
    package let pane: SettingsPane
    package let sectionID: String?
    package let declaration: SettingsSectionDeclaration

    package var id: String { "\(pane.rawValue).\(sectionID ?? declaration.key ?? "pane")" }
    package var sectionKey: String? { declaration.key }
    package var rows: [SettingsRow] { declaration.rows }
    package var terms: [String] { declaration.terms }
    package var keywords: [String] { declaration.keywords }
    package var scope: SettingsScope { declaration.scope }
    package var paneScope: String? { declaration.paneScope }

    package init(
        pane: SettingsPane,
        sectionKey: String? = nil,
        rows: [SettingsRow] = [],
        terms: [String] = [],
        keywords: [String] = [],
        scope: SettingsScope = .streamlined,
        paneScope: String? = nil,
    ) {
        self.init(
            pane: pane,
            sectionID: nil,
            declaration: SettingsSectionDeclaration(
                key: sectionKey,
                rows: rows,
                terms: terms,
                keywords: keywords,
                scope: scope,
                paneScope: paneScope,
            ),
        )
    }

    package init(pane: SettingsPane, declaration: SettingsSectionDeclaration) {
        self.init(pane: pane, sectionID: nil, declaration: declaration)
    }

    package init(section: SettingsSection) {
        self.init(pane: section.pane, sectionID: section.id, declaration: section.declaration)
    }

    package var title: String {
        sectionKey.map { #localized($0) } ?? Localization.resource(pane.title)
    }

    package var breadcrumb: String {
        guard sectionKey != nil else { return Localization.resource(pane.title) }

        return "\(Localization.resource(pane.title)) › \(title)"
    }

    @MainActor
    package func matchCandidates(in scope: SettingsScope, settings: AppSettingsModel?) -> [SettingsSearchCandidate] {
        guard scope >= self.scope else { return [] }

        let candidates = declaration.rows
            .filter { $0.scope <= scope }
            .filter { row in settings.map { row.isAvailable(in: $0) } ?? true }
            .map { SettingsSearchCandidate(text: $0.label, row: $0) }
        return [SettingsSearchCandidate(text: title, row: nil)]
            + candidates
            + declaration.terms.map { SettingsSearchCandidate(text: #localized($0), row: nil) }
            + keywords.map { SettingsSearchCandidate(text: $0, row: nil) }
    }

    package func optionKeys(in scope: SettingsScope) -> [String] {
        guard scope >= self.scope else { return [] }

        return declaration.rows.filter { $0.scope <= scope }.map(\.key) + declaration.terms
    }
}

private struct RankedSettingsEntry {
    let order: Int
    let score: Double
    let row: SettingsRow?
}

@MemberwiseInit(access: "package")
package struct SettingsSearchResult: Identifiable, Sendable {
    package let entry: SettingsSearchEntry
    package let row: SettingsRow?

    package var id: String { entry.id }
}

enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = SettingsPane.catalogPanes.flatMap { pane -> [SettingsSearchEntry] in
        let descriptor = pane.descriptor
        var entries = descriptor.sections.map { SettingsSearchEntry(section: $0) }
        if let search = descriptor.search {
            entries.append(SettingsSearchEntry(
                pane: pane,
                terms: search.optionKeys + search.standardOptionKeys,
                keywords: search.keywords,
                scope: search.scope,
            ))
        }
        return entries
    }

    @MainActor
    static func results(
        for matcher: BrowserSearchMatcher,
        scope: SettingsScope,
        settings: AppSettingsModel? = nil,
    ) -> [SettingsSearchResult] {
        let visible = entries.filter { $0.scope <= scope }
        let candidates = visible.map { $0.matchCandidates(in: scope, settings: settings) }
        let scores = matcher.scores(for: candidates.flatMap { $0.map(\.text) })

        var offset = 0
        var ranked: [RankedSettingsEntry] = []
        for (order, list) in candidates.enumerated() {
            let slice = scores[offset ..< offset + list.count]
            offset += list.count

            var best: (score: Double, row: SettingsRow?)?
            for (index, score) in slice.enumerated() {
                guard let score, score > (best?.score ?? -.infinity) else { continue }

                best = (score, list[index].row)
            }
            guard let best else { continue }

            ranked.append(RankedSettingsEntry(order: order, score: best.score, row: best.row))
        }

        let ordered = ranked.sorted { lhs, rhs in
            lhs.score == rhs.score ? lhs.order < rhs.order : lhs.score > rhs.score
        }
        var seen = Set<String>()
        return ordered.compactMap { item in
            let entry = visible[item.order]
            guard seen.insert(entry.id).inserted else { return nil }

            return SettingsSearchResult(entry: entry, row: item.row)
        }
    }

    static func paneScope(forSectionID id: String) -> String? {
        entries.first { $0.sectionID == id }?.paneScope
    }
}

extension GeneralSections {
    static let searchIndexBackend = SettingsRow(
        "settings.entryIndex",
        id: "settings.general.entryIndex",
        scope: .standard,
    )

    static let searchIndex = SettingsSection(
        pane: .general,
        key: "settings.searchIndex",
        rows: [searchIndexBackend],
        keywords: ["search", "index", "storage", "database", "sqlite", "mmap", "snapshot"],
        scope: .standard,
        keyNames: [AppSettingsModel.Key.entryIndexBackendName],
    )
}

@MemberwiseInit(access: "package")
package struct SearchIndexSettingsSection: View {
    @Bindable private var model: SettingsModel

    package var body: some View {
        Section {
            SettingsPaidPickerRow(
                .row(GeneralSections.searchIndexBackend),
                value: $model.settings.entryIndexBackend,
                options: EntryIndex.Backend.allCases,
            ) { $0.titleKey }
        } header: {
            SettingsSectionHeader(GeneralSections.searchIndex)
        } footer: {
            Text(#localized("settings.entryIndexFootnote"))
        }
    }
}

extension EntryIndex.Backend {
    var titleKey: String {
        switch self {
        case .database:
            "settings.entryIndex.database"

        case .mapped:
            "settings.entryIndex.mapped"
        }
    }
}

extension GeneralSections {
    static let searchDepth = SettingsRow("settings.searchDepth", id: "settings.general.searchDepth", scope: .standard)
    static let searchTypos = SettingsRow("settings.searchTypos", id: "settings.general.searchTypos", scope: .standard)
    static let searchStrictness = SettingsRow(
        "settings.searchStrictness",
        id: "settings.general.searchStrictness",
        scope: .standard,
    )
    static let searchEmphasis = SettingsRow(
        "settings.searchEmphasis",
        id: "settings.general.searchEmphasis",
        scope: .standard,
    )

    static let searchRelevance = SettingsSection(
        pane: .general,
        key: "settings.searchRelevance",
        rows: [searchDepth, searchTypos, searchStrictness, searchEmphasis],
        keywords: ["search", "relevance", "ranking", "fuzzy", "typo", "depth", "match", "emphasis"],
        scope: .standard,
        keyNames: [AppSettingsModel.Key.searchTuningName],
    )
}

@MemberwiseInit(access: "package")
package struct SearchRelevanceSettingsSection: View {
    @Bindable private var model: SettingsModel

    package var body: some View {
        Section {
            SettingsPaidPickerRow(
                .row(GeneralSections.searchDepth),
                value: $model.settings.searchTuning.depth,
                options: SearchDepthWeight.allCases,
            ) { $0.titleKey }

            SettingsPaidPickerRow(
                .row(GeneralSections.searchTypos),
                value: $model.settings.searchTuning.typos,
                options: SearchTypoTolerance.allCases,
            ) { $0.titleKey }

            SettingsPaidPickerRow(
                .row(GeneralSections.searchStrictness),
                value: $model.settings.searchTuning.strictness,
                options: SearchStrictness.allCases,
            ) { $0.titleKey }

            SettingsPaidPickerRow(
                .row(GeneralSections.searchEmphasis),
                value: $model.settings.searchTuning.emphasis,
                options: SearchEmphasis.allCases,
            ) { $0.titleKey }
        } header: {
            SettingsSectionHeader(GeneralSections.searchRelevance)
        } footer: {
            Text(#localized("settings.searchRelevanceFootnote"))
        }
    }
}

extension SearchDepthWeight {
    var titleKey: String { switch self {
    case .ignore:
        "settings.searchDepth.ignore"

    case .slight:
        "settings.searchDepth.slight"

    case .moderate:
        "settings.searchDepth.moderate"

    case .strong:
        "settings.searchDepth.strong"
    }
    }
}

extension SearchTypoTolerance {
    var titleKey: String {
        switch self {
        case .literal:
            "settings.searchTypos.literal"

        case .one:
            "settings.searchTypos.one"

        case .standard:
            "settings.searchTypos.standard"

        case .wide:
            "settings.searchTypos.wide"
        }
    }
}

extension SearchStrictness {
    var titleKey: String {
        switch self {
        case .lenient:
            "settings.searchStrictness.lenient"

        case .standard:
            "settings.searchStrictness.standard"

        case .strict:
            "settings.searchStrictness.strict"
        }
    }
}

extension SearchEmphasis {
    var titleKey: String {
        switch self {
        case .wordBoundary:
            "settings.searchEmphasis.wordBoundary"

        case .balanced:
            "settings.searchEmphasis.balanced"

        case .contiguous:
            "settings.searchEmphasis.contiguous"

        case .early:
            "settings.searchEmphasis.early"
        }
    }
}

@MemberwiseInit(access: "package")
package struct SettingsSearchResults: View {
    let query: String
    let select: (SettingsSearchResult) -> Void

    let visiblePanes: [SettingsPane]

    let scope: SettingsScope

    let tuning: SearchTuning
    let assistantEnabled: Bool
    let assistantSource: AssistantSource
    let settings: AppSettingsModel
    @Environment(\.assistant)
    private var assistant
    @State private var isPresentingAssistant = false

    package var body: some View {
        let results = SettingsSearchIndex
            .results(for: BrowserSearchMatcher(query: query, tuning: tuning), scope: scope, settings: settings)
            .filter { visiblePanes.contains($0.entry.pane) }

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
                        ForEach(results) { result in
                            resultRow(result)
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
                onDismiss: { isPresentingAssistant = false },
                onOpenSettings: {
                    select(SettingsSearchResult(entry: SettingsSearchEntry(pane: .assistant), row: nil))
                },
                scope: scope,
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

    private func resultRow(_ result: SettingsSearchResult) -> some View {
        searchRow(
            icon: result.entry.pane.systemImage,
            title: result.entry.title,
            subtitle: result.entry.breadcrumb,
            showsChevron: true,
            titleLineLimit: nil,
            identifier: "settings.search.\(result.entry.id)",
        ) {
            select(result)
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
