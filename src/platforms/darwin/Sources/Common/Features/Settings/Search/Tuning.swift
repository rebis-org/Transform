package import SwiftUI
import Backend
import Macros
import Shared

extension GeneralSections {
    static let searchRelevance = SettingsSection(
        pane: .general,
        key: "settings.searchRelevance",
        optionKeys: [
            "settings.searchDepth",
            "settings.searchTypos",
            "settings.searchStrictness",
            "settings.searchEmphasis",
        ],
        keywords: ["search", "relevance", "ranking", "fuzzy", "typo", "depth", "match", "emphasis"],
        scope: .standard,
        keyNames: [AppSettingsModel.Key.searchTuningName],
    )
}

package struct SearchRelevanceSettingsSection: View {
    @Bindable private var model: SettingsModel

    package init(model: SettingsModel) {
        self.model = model
    }

    package var body: some View {
        Section {
            SettingsPaidPickerRow(
                label: "settings.searchDepth",
                value: $model.settings.searchTuning.depth,
                options: SearchDepthWeight.allCases,
                identifier: "settings.general.searchDepth",
            ) { $0.titleKey }

            SettingsPaidPickerRow(
                label: "settings.searchTypos",
                value: $model.settings.searchTuning.typos,
                options: SearchTypoTolerance.allCases,
                identifier: "settings.general.searchTypos",
            ) { $0.titleKey }

            SettingsPaidPickerRow(
                label: "settings.searchStrictness",
                value: $model.settings.searchTuning.strictness,
                options: SearchStrictness.allCases,
                identifier: "settings.general.searchStrictness",
            ) { $0.titleKey }

            SettingsPaidPickerRow(
                label: "settings.searchEmphasis",
                value: $model.settings.searchTuning.emphasis,
                options: SearchEmphasis.allCases,
                identifier: "settings.general.searchEmphasis",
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
