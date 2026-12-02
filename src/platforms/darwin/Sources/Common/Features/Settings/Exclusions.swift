package import SwiftUI
import Backend
import Design
import Macros
import Operations
import Shared
import Substrate

enum ExclusionsPane {
    static let search = PaneSearch(
        optionKeys: [
            "settings.exclusionCustomRules",
            "settings.exclusionAddCustomRule",
            "settings.exclusionDefaultRules",
            "settings.excludeMacosSystemMetadataFiles",
            "settings.restoreDefaults",
            "settings.exclusionTokens",
            "settings.exclusionTokensEnabled",
        ],
        keywords: ["exclude", "rules", "metadata", "ds_store", "custom", "patterns", "regex", "glob", "token"],
    )
}

struct RuleScope: Identifiable, Hashable, Sendable {
    let id: String
    let titleKey: String
    let addKey: String
    let target: Exclusions.Rule.Target?

    static let paths = Self(
        id: "paths",
        titleKey: "settings.rules.target.exclusion",
        addKey: "settings.exclusionAddCustomRule",
        target: .exclusion,
    )

    static let fileTypes = Self(
        id: "fileTypes",
        titleKey: "settings.rules.target.fileType",
        addKey: "settings.rules.addFileTypeRule",
        target: .fileType,
    )

    static let atoms = Self(
        id: "atoms",
        titleKey: "settings.exclusionTokens",
        addKey: "settings.rules.addAtom",
        target: nil,
    )

    static let all: [Self] = [paths, fileTypes, atoms]

    static func of(_ target: Exclusions.Rule.Target) -> Self {
        if target == .fileType { .fileTypes } else { .paths }
    }
}

private struct DefaultLayer: Sendable {
    let titleKey: String
    let messageKey: String
    let identifier: String
    let reset: @MainActor @Sendable (SettingsModel) -> Void

    static let paths = Self(
        titleKey: "settings.resetExclusionRules",
        messageKey: "settings.restoresBuiltMacosMetadataDefaultsKeeps",
        identifier: "settings.exclusions.defaults",
    ) { model in
        model.settings.exclusion.resetDefaults()
    }

    static let atoms = Self(
        titleKey: "settings.resetExclusionTokens",
        messageKey: "settings.restoresBuiltTokenDefaults",
        identifier: "settings.rules.atom.defaults",
    ) { model in
        model.settings.exclusionTokenPolicy.resetDefaults()
    }
}

enum ExclusionSections {
    static func sequence(_ target: Exclusions.Rule.Target) -> SettingsSection {
        SettingsSection(
            pane: .exclusions,
            key: "settings.rules.sequence",
            id: "rules.sequence.\(target.rawValue)",
            paneScope: RuleScope.of(target).id,
            keyNames: [],
            domain: .shared,
        )
    }

    static let atomSequence = SettingsSection(
        pane: .exclusions,
        key: "settings.rules.sequence",
        id: "rules.sequence.atoms",
        paneScope: RuleScope.atoms.id,
        keyNames: [],
        domain: .shared,
    )

    static func tryIt(_ target: Exclusions.Rule.Target) -> SettingsSection {
        SettingsSection(
            pane: .exclusions,
            key: "settings.rules.tryIt",
            id: "rules.tryIt.\(target.rawValue)",
            paneScope: RuleScope.of(target).id,
            keyNames: [],
            domain: .shared,
        )
    }

    static let atomTryIt = SettingsSection(
        pane: .exclusions,
        key: "settings.rules.tryIt",
        id: "rules.tryIt.atoms",
        paneScope: RuleScope.atoms.id,
        keyNames: [],
        domain: .shared,
    )

    static let defaultLayer = SettingsSection(
        pane: .exclusions,
        key: "settings.rules.defaultLayer",
        paneScope: RuleScope.paths.id,
        keyNames: [],
        domain: .shared,
    )

    static let mods = SettingsSection(
        pane: .exclusions,
        key: "settings.exclusions.mods",
        paneScope: RuleScope.paths.id,
        keyNames: [],
        domain: .shared,
    )

    static let riskyAtoms = SettingsSection(
        pane: .exclusions,
        key: "settings.rules.riskyAtoms",
        paneScope: RuleScope.atoms.id,
        keyNames: [],
        domain: .standard,
    )

    static let all: [SettingsSection] = [
        sequence(.fileType),
        sequence(.exclusion),
        atomSequence,
        tryIt(.fileType),
        tryIt(.exclusion),
        atomTryIt,
        defaultLayer,
        mods,
        riskyAtoms,
    ]
}

@MemberwiseInit
package struct ExclusionsSettingsPane: View {
    @Bindable private var model: SettingsModel

    package var body: some View {
        ExclusionRuleSheetHost(
            addTitleKey: "settings.exclusionAddCustomRule",
            editTitleKey: "exclusion.editCustomRule",

            addTitleResolver: { rule in
                #localized(
                    rule.target == .fileType
                        ? "settings.rules.addFileTypeRule"
                        : "settings.exclusionAddCustomRule",
                )
            },
            tokens: Exclusions.warnings(
                rules: model.settings.exclusion.customRules,
                policy: model.settings.exclusionTokenPolicy,
            ),
            atoms: model.settings.exclusion.effectiveAtoms,
            rules: $model.settings.exclusion.customRules,
        ) { sheet in
            ExclusionsSettingsPaneContent(model: model, sheet: sheet)
        }
    }
}

@MemberwiseInit(access: "internal")
struct ExclusionsSettingsPaneContent: View {
    @Bindable private var model: SettingsModel
    @Bindable private var sheet: ExclusionRuleSheetState
    @Environment(\.settingsSectionHighlight) private var highlight
    @State private var scope: RuleScope = .paths
    @State private var sample: String = ""
    @State private var atomSample: String = ""
    @State private var isAddingAtom: Bool = false
    @State private var atomDraft: Rules.Atom = .init(name: "", pattern: "", mode: .regex)
    @State private var editingAtomID: UUID?

    private func restore(_ layer: DefaultLayer) -> SettingsRestore {
        let model = model
        return SettingsRestore(
            confirmTitleKey: layer.titleKey,
            confirmActionKey: "settings.reset",
            messageKey: layer.messageKey,
            identifier: "\(layer.identifier).reset",
        ) { layer.reset(model) }
    }

    var body: some View {
        SettingsPaneView {
            Form {
                Section {
                    Picker(#localized("settings.rules.scope"), selection: $scope) {
                        ForEach(RuleScope.all) { item in
                            Text(#localized(item.titleKey)).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.rules.scope")
                }

                if let target = scope.target {
                    sequenceSection(target: target)
                    tryItSection(target: target)
                    if scope == .paths {
                        defaultsSection
                    }
                } else {
                    atomSequenceSection
                    atomTrySection

                    riskyAtomsSection
                }
            }
            .groupedForm()
            .task(id: highlight?.token) {
                guard let paneScope = highlight?.paneScope,
                      let next = RuleScope.all.first(where: { $0.id == paneScope }),
                      scope != next
                else { return }

                scope = next
            }
            .sheet(isPresented: $isAddingAtom) {
                RuleAtomEditor(
                    atom: $atomDraft,
                    title: #localized(
                        editingAtomID == nil ? "settings.rules.addAtom" : "settings.rules.editAtom",
                    ),
                    reservedAtoms: reservedAtoms,
                    onSave: saveAtom,
                    onCancel: cancelAtom,
                )
            }
        }
    }

    @ContentBuilder
    private func sequenceSection(target: Exclusions.Rule.Target) -> some View {
        Section {
            let indices = visibleIndices(for: target)
            ForEach(indices, id: \.self) { index in
                let rule = model.settings.exclusion.customRules[index]
                let position = indices.firstIndex(of: index) ?? 0
                ExclusionRuleRow(
                    presentation: ExclusionRuleRowPresentation(rule: rule),
                    isEnabled: ruleEnabledBinding(for: rule.id),
                    identifier: "settings.exclusions.custom.\(rule.id)",
                    handler: .commands(rule.id, handleRuleAction),
                    canMoveUp: position > 0,
                    canMoveDown: position < indices.count - 1,
                )
            }
            .onMove { source, destination in
                moveRules(from: source, to: destination, target: target)
            }

            HStack(alignment: .firstTextBaseline) {
                Button(#localized(RuleScope.of(target).addKey)) {
                    presentNewRule(target: target)
                }
                .accessibilityIdentifier("settings.exclusions.custom.add")

                Spacer(minLength: Dimensions.Layout.compact)

                Text(#localized("settings.rules.sequenceFooter"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            SettingsSectionHeader(ExclusionSections.sequence(target))
        }

        if target == .exclusion, !model.modsRules.isEmpty {
            Section {
                ForEach(model.modsRules) { rule in
                    ExclusionRuleRow(
                        presentation: ExclusionRuleRowPresentation(rule: rule),
                        isEnabled: .constant(true),
                        showsToggle: false,
                        identifier: "settings.exclusions.mod.\(rule.id)",
                    )
                }
            } header: {
                SettingsSectionHeader(ExclusionSections.mods)
            } footer: {
                Text(#localized("settings.exclusions.mods.footer"))
            }
        }
    }

    private func tryItSection(target: Exclusions.Rule.Target) -> some View {
        Section {
            TextField(#localized("settings.rules.tryIt.prompt"), text: $sample)
                .accessibilityIdentifier("settings.rules.tryIt.input")

            if !sample.isEmpty {
                Text(tryResultText(for: target))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            SettingsSectionHeader(ExclusionSections.tryIt(target))
        }
    }

    private var defaultsSection: some View {
        Section {
            Toggle(
                #localized("settings.excludeMacosSystemMetadataFiles"),
                isOn: $model.settings.exclusion.isMacOSMetadataExclusionEnabled,
            )
            .accessibilityIdentifier("settings.exclusions.defaults.enabled")

            ForEach($model.settings.exclusion.defaultRules) { $rule in
                ExclusionRuleRow(
                    presentation: ExclusionRuleRowPresentation(
                        rule: rule,
                        name: localizedDefaultExclusionRuleName(rule),
                    ),
                    isEnabled: $rule.isEnabled,
                    identifier: "settings.exclusions.default.\(rule.id)",
                )
            }
            .disabled(!model.settings.exclusion.isMacOSMetadataExclusionEnabled)
        } header: {
            SettingsSectionHeader(ExclusionSections.defaultLayer, restore: restore(.paths))
        } footer: {
            Text(#localized("settings.enabledDefaultRulesBelowApplyArchive"))
        }
    }

    private var atomSequenceSection: some View {
        Section {
            ForEach(
                Array(model.settings.exclusion.customAtoms.enumerated()),
                id: \.element.id,
            ) { index, atom in
                ExclusionRuleRow(
                    presentation: ExclusionRuleRowPresentation(atom: atom),
                    isEnabled: atomEnabledBinding(for: atom.id),
                    identifier: "settings.rules.atom.custom.\(atom.id)",
                    handler: .commands(atom.id, handleAtomAction),
                    canMoveUp: index > 0,
                    canMoveDown: index < model.settings.exclusion.customAtoms.count - 1,
                )
            }
            .onMove { source, destination in
                moveAtoms(from: source, to: destination)
            }

            HStack(alignment: .firstTextBaseline) {
                Button(#localized(RuleScope.atoms.addKey)) {
                    presentNewAtom()
                }
                .accessibilityIdentifier("settings.rules.atom.add")

                Spacer(minLength: Dimensions.Layout.compact)

                Text(#localized("settings.rules.atomFooter"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            SettingsSectionHeader(ExclusionSections.atomSequence)
        }
    }

    private var riskyAtomsSection: some View {
        Section {
            Toggle(
                #localized("settings.exclusionTokensEnabled"),
                isOn: $model.settings.exclusionTokenPolicy.usesDefaults,
            )
            .accessibilityIdentifier("settings.rules.atom.warnings")

            ForEach($model.settings.exclusionTokenPolicy.defaults) { $token in
                Toggle(token.token, isOn: $token.isEnabled)
                    .font(.body.monospaced())
                    .accessibilityIdentifier("settings.exclusions.token.default.\(token.id)")
            }
            .disabled(!model.settings.exclusionTokenPolicy.usesDefaults)
        } header: {
            SettingsSectionHeader(ExclusionSections.riskyAtoms, restore: restore(.atoms))
        } footer: {
            Text(#localized("settings.exclusionTokensFooter"))
        }
    }

    private var atomTrySection: some View {
        Section {
            TextField(#localized("settings.rules.atomTryPrompt"), text: $atomSample)
                .accessibilityIdentifier("settings.rules.atom.try.input")

            if !atomSample.isEmpty {
                Text(atomTryResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            SettingsSectionHeader(ExclusionSections.atomTryIt)
        }
    }

    private var atomTryResult: String {
        let atoms = model.settings.exclusion.effectiveAtoms
        let mode = atoms.first { atom in
            atomSample.contains("\u{24}{\(atom.name)}")
        }?.mode ?? .regex
        do {
            return try Rules.expand(atomSample, mode: mode, atoms: atoms)
        } catch {
            return error.localizedDescription
        }
    }

    private func presentNewAtom() {
        atomDraft = Rules.Atom(name: "", pattern: "", mode: .regex)
        editingAtomID = nil
        isAddingAtom = true
    }

    private func presentAtom(_ atom: Rules.Atom) {
        atomDraft = atom
        editingAtomID = atom.id
        isAddingAtom = true
    }

    private func saveAtom() {
        var draft = atomDraft
        if let editingAtomID,
           let index = model.settings.exclusion.customAtoms.firstIndex(where: { $0.id == editingAtomID }) {
            draft.id = editingAtomID
            model.settings.exclusion.customAtoms[index] = draft
        } else {
            draft.id = UUID()
            model.settings.exclusion.customAtoms.append(draft)
        }
        cancelAtom()
    }

    private func cancelAtom() {
        isAddingAtom = false
        editingAtomID = nil
    }

    private var reservedAtoms: [Rules.Atom] {
        (model.settings.exclusion.defaultAtoms + model.settings.exclusion.customAtoms)
            .filter { $0.id != editingAtomID }
    }

    private func tryResultText(for target: Exclusions.Rule.Target) -> String {
        if target == .exclusion {
            let decision = Exclusions.evaluator(for: model.settings.exclusion.effectiveRules)
                .decide(path: sample)
            guard let winner = decision.winningRuleName else {
                return #localized("settings.rules.tryIt.untouched")
            }

            return decision.excluded
                ? LocalizationTable.format("settings.rules.tryIt.excluded", winner)
                : LocalizationTable.format("settings.rules.tryIt.kept", winner)
        }

        let classifier = EntryType.Classifier(rules: model.settings.exclusion.effectiveFileTypeRules)
        let categories = classifier.categories(of: sample)
        let names = EntryType.selectable
            .filter { categories.contains($0) }
            .compactMap { $0.nameKey.map { LocalizationTable.string($0) } }
        return names.isEmpty
            ? #localized("settings.rules.tryIt.untouched")
            : names.joined(separator: ", ")
    }

    private func visibleIndices(for target: Exclusions.Rule.Target) -> [Int] {
        model.settings.exclusion.customRules.matchingIndices {
            $0.target == target && $0.kind != .token
        }
    }

    private func ruleEnabledBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { model.settings.exclusion.customRules.first { $0.id == id }?.isEnabled ?? false },
            set: { newValue in
                guard let index = model.settings.exclusion.customRules.firstIndex(where: { $0.id == id })
                else { return }

                model.settings.exclusion.customRules[index].isEnabled = newValue
            },
        )
    }

    private func atomEnabledBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { model.settings.exclusion.customAtoms.first { $0.id == id }?.isEnabled ?? false },
            set: { newValue in
                guard let index = model.settings.exclusion.customAtoms.firstIndex(where: { $0.id == id })
                else { return }

                model.settings.exclusion.customAtoms[index].isEnabled = newValue
            },
        )
    }

    private func moveRules(from source: IndexSet, to destination: Int, target: Exclusions.Rule.Target) {
        guard let from = source.first else { return }

        var rules = model.settings.exclusion.customRules
        rules.moveMatching(
            { $0.target == target && $0.kind != .token },
            from: from,
            to: destination,
        )
        model.settings.exclusion.customRules = rules
    }

    private func moveAtoms(from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }

        var atoms = model.settings.exclusion.customAtoms
        atoms.moveMatching({ _ in true }, from: from, to: destination)
        model.settings.exclusion.customAtoms = atoms
    }

    private func presentNewRule(target: Exclusions.Rule.Target) {
        sheet.draftRule = Exclusions.Rule(
            name: "",
            pattern: "",
            target: target,
            category: target == .fileType ? .document : nil,
        )
        sheet.editingIndex = nil
        sheet.isAddingRule = true
    }

    private func handleRuleAction(_ action: ExclusionRuleAction) {
        switch action {
        case let .edit(id):
            guard let index = model.settings.exclusion.customRules.firstIndex(where: { $0.id == id }) else {
                return
            }

            sheet.draftRule = model.settings.exclusion.customRules[index]
            sheet.editingIndex = index
            sheet.isAddingRule = true

        case let .moveUp(id):
            stepRule(id, by: -1)

        case let .moveDown(id):
            stepRule(id, by: 1)

        case let .delete(id):
            guard let index = model.settings.exclusion.customRules.firstIndex(where: { $0.id == id }) else {
                return
            }

            model.settings.exclusion.customRules.remove(at: index)
        }
    }

    private func stepRule(_ id: UUID, by offset: Int) {
        guard let target = scope.target else { return }

        var rules = model.settings.exclusion.customRules
        rules.moveMatching(
            id: id,
            by: offset,
        ) { $0.target == target && $0.kind != .token }
        model.settings.exclusion.customRules = rules
    }

    private func handleAtomAction(_ action: ExclusionRuleAction) {
        switch action {
        case let .edit(id):
            guard let atom = model.settings.exclusion.customAtoms.first(where: { $0.id == id }) else {
                return
            }

            presentAtom(atom)

        case let .moveUp(id):
            stepAtom(id, by: -1)

        case let .moveDown(id):
            stepAtom(id, by: 1)

        case let .delete(id):
            model.settings.exclusion.customAtoms.removeAll { $0.id == id }
        }
    }

    private func stepAtom(_ id: UUID, by offset: Int) {
        var atoms = model.settings.exclusion.customAtoms
        atoms.moveMatching(id: id, by: offset) { _ in true }
        model.settings.exclusion.customAtoms = atoms
    }
}

private let defaultExclusionRuleNameKeys: [String: String] = [
    "DS_Store files": "exclusion.rule.dsStore",
    "macOS resource-fork directory": "exclusion.rule.resourceFork",
    "AppleDouble directory": "exclusion.rule.appleDouble",
    "Spotlight index": "exclusion.rule.spotlight",
    "Trash on volumes": "exclusion.rule.trashes",
    "FSEvents database": "exclusion.rule.fsevents",
    "Temporary items": "exclusion.rule.temporaryItems",
    "Document revisions": "exclusion.rule.documentRevisions",
    "APDisk metadata": "exclusion.rule.apdisk",
    "Volume icon": "exclusion.rule.volumeIcon",
    "Custom folder icon": "exclusion.rule.folderIcon",
]

private func localizedDefaultExclusionRuleName(_ rule: Exclusions.Rule) -> String {
    guard let key = defaultExclusionRuleNameKeys[rule.name] else { return rule.name }

    return #localized(key)
}
