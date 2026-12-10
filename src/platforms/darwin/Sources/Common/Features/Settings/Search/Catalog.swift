import Backend
import Foundation
import Macros
import Shared

@MemberwiseInit(access: "private")
package struct SettingsSearchEntry: Identifiable, Sendable {
    package let pane: SettingsPane
    package let sectionID: String?
    package let declaration: SettingsSectionDeclaration

    package var id: String { "\(pane.rawValue).\(declaration.key ?? "pane")" }
    package var sectionKey: String? { declaration.key }
    package var optionKeys: [String] { declaration.optionKeys }
    package var standardOptionKeys: [String] { declaration.standardOptionKeys }
    package var keywords: [String] { declaration.keywords }
    package var scope: SettingsScope { declaration.scope }

    package init(
        pane: SettingsPane,
        sectionKey: String? = nil,
        optionKeys: [String] = [],
        standardOptionKeys: [String] = [],
        keywords: [String] = [],
        scope: SettingsScope = .streamlined,
    ) {
        self.init(
            pane: pane,
            sectionID: nil,
            declaration: SettingsSectionDeclaration(
                key: sectionKey,
                optionKeys: optionKeys,
                standardOptionKeys: standardOptionKeys,
                keywords: keywords,
                scope: scope,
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

    package func optionKeys(in scope: SettingsScope) -> [String] {
        guard scope >= self.scope else { return [] }

        return scope < .standard ? optionKeys : optionKeys + standardOptionKeys
    }

    package func matchCandidates(in scope: SettingsScope) -> [String] {
        guard scope >= self.scope else { return [] }

        let options = optionKeys(in: scope).map { #localized($0) }
        return [title] + options + keywords
    }
}

enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = SettingsPane.catalogPanes.flatMap { pane -> [SettingsSearchEntry] in
        let info = pane.info
        var entries = info.sections.map { SettingsSearchEntry(section: $0) }
        if let search = info.search {
            entries.append(SettingsSearchEntry(
                pane: pane,
                optionKeys: search.optionKeys,
                standardOptionKeys: search.standardOptionKeys,
                keywords: search.keywords,
                scope: search.scope,
            ))
        }
        return entries
    }

    static func results(for matcher: BrowserSearchMatcher, scope: SettingsScope) -> [SettingsSearchEntry] {
        let visible = entries.filter { $0.scope <= scope }
        let candidates = visible.map { $0.matchCandidates(in: scope) }
        let scores = matcher.scores(for: candidates.flatMap(\.self))

        var offset = 0
        var ranked: [(order: Int, score: Double)] = []
        for (order, list) in candidates.enumerated() {
            let slice = scores[offset ..< offset + list.count]
            offset += list.count
            guard let score = slice.compactMap(\.self).max() else { continue }

            ranked.append((order, score))
        }

        let ordered = ranked.sorted { lhs, rhs in
            lhs.score == rhs.score ? lhs.order < rhs.order : lhs.score > rhs.score
        }
        var seen = Set<String>()
        return ordered.compactMap { item in
            let entry = visible[item.order]
            return seen.insert(entry.id).inserted ? entry : nil
        }
    }
}
