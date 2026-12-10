public import Backend
public import Observation
package import SwiftUI
import Foundation
import Macros
import Shared

@Observable
@MainActor
public final class ExclusionRuleSheetState {
    public var isAddingRule = false
    public var draftRule = Exclusions.Rule(name: "", pattern: "")
    public var editingIndex: Int?

    public init() {}
}

@MemberwiseInit(access: "fileprivate")
private struct RuleEditorDismissAction: Sendable {
    private let action: @Sendable @MainActor (Bool) -> Void

    @MainActor
    func callAsFunction(_ confirmed: Bool) {
        action(confirmed)
    }
}

extension EnvironmentValues {
    @Entry fileprivate var ruleEditorDismiss: RuleEditorDismissAction?
}

private struct RuleEditorDismissPresenter: ViewModifier {
    @Binding var isAddingRule: Bool
    @Binding var editingIndex: Int?
    @Binding var draftRule: Exclusions.Rule
    @Binding var rules: [Exclusions.Rule]

    init(
        isAddingRule: Binding<Bool>,
        editingIndex: Binding<Int?>,
        draftRule: Binding<Exclusions.Rule>,
        rules: Binding<[Exclusions.Rule]>,
    ) {
        _isAddingRule = isAddingRule
        _editingIndex = editingIndex
        _draftRule = draftRule
        _rules = rules
    }

    func body(content: Content) -> some View {
        content.transformEnvironment(\.ruleEditorDismiss) { dismiss in
            guard dismiss == nil else { return }

            dismiss = RuleEditorDismissAction { [self] confirmed in
                isAddingRule = false
                guard confirmed else {
                    editingIndex = nil
                    return
                }

                rules = Exclusions.applying(draftRule, editingIndex: editingIndex, to: rules)
                editingIndex = nil
            }
        }
    }
}

private struct RuleValidation {
    let severity: Exclusions.Severity?
    let canSave: Bool
    let patternLabelKey: String
    let effectKey: String
    let message: String?

    init(rule: Exclusions.Rule, tokens: [String], atoms: [Rules.Atom]) {
        let failure = Exclusions.validate(rule.pattern, kind: rule.kind, tokens: tokens, atoms: atoms)
        let severity = failure.map { Exclusions.severity(of: $0) }
        self.severity = severity
        canSave = !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !rule.pattern.isEmpty
            && severity != .blocking
            && (rule.target == .exclusion || rule.category != nil)
        patternLabelKey = switch rule.kind {
        case .glob:
            "design.globPattern"

        case .regex:
            "design.regexPattern"

        case .token:
            "exclusion.kind.token"
        }
        effectKey = Self.effectKey(for: rule)

        if let failure {
            if rule.kind == .glob,
               let patternError = failure as? PatternError,
               case .invalidPattern = patternError {
                message = #localized("design.invalidGlob")
            } else {
                message = failure.localizedDescription
            }
        } else {
            message = nil
        }
    }

    var messageStyle: AnyShapeStyle {
        switch severity {
        case .advisory:
            AnyShapeStyle(.secondary)

        case .warning:
            AnyShapeStyle(Palette.warning)

        case .blocking, nil:
            AnyShapeStyle(Palette.destructive)
        }
    }

    private static func effectKey(for rule: Exclusions.Rule) -> String {
        switch (rule.target, rule.negation) {
        case (.exclusion, false):
            "settings.rules.effect.exclude"

        case (.exclusion, true):
            "settings.rules.effect.reinclude"

        case (.fileType, false):
            "settings.rules.effect.add"

        case (.fileType, true):
            "settings.rules.effect.remove"
        }
    }
}

@MemberwiseEquatable
package struct ExclusionRuleEditor: View, Equatable {
    @Binding var rule: Exclusions.Rule
    let title: String
    let tokens: [String]
    let atoms: [Rules.Atom]
    let allowsFileType: Bool
    @Environment(\.ruleEditorDismiss)
    private var onComplete

    package init(
        rule: Binding<Exclusions.Rule>,
        title: String,
        tokens: [String] = [],
        atoms: [Rules.Atom] = [],
        allowsFileType: Bool = true,
    ) {
        _rule = rule
        self.title = title
        self.tokens = tokens
        self.atoms = atoms
        self.allowsFileType = allowsFileType
    }

    package var body: some View {
        let validation = RuleValidation(rule: rule, tokens: tokens, atoms: atoms)
        return FormSheet(
            title: title,
            primaryTitle: #localized("common.save"),
            isPrimaryEnabled: validation.canSave,
            onPrimary: { onComplete?(true) },
            onCancel: { onComplete?(false) },
        ) {
            fields(validation)
        }
    }

    @ContentBuilder private func fields(_ validation: RuleValidation) -> some View {
        TextField(#localized("common.name"), text: $rule.name)

        RuleSyntaxPicker(selection: $rule.kind, regex: .regex, glob: .glob)

        if allowsFileType, rule.target == .fileType {
            Picker(#localized("settings.rules.category"), selection: $rule.category) {
                ForEach(EntryType.selectable, id: \.self) { category in
                    Text(#localized(category.nameKey ?? "common.none"))
                        .tag(EntryType?.some(category))
                }
            }
        }

        Picker(#localized("settings.rules.polarity"), selection: $rule.negation) {
            ForEach([false, true], id: \.self) { value in
                Text(polarityLabel(for: value)).tag(value)
            }
        }
        .pickerStyle(.segmented)

        TextField(#localized(validation.patternLabelKey), text: $rule.pattern)
            .font(.body.monospaced())

        if !rule.pattern.isEmpty, let message = validation.message {
            Text(message)
                .font(.caption)
                .foregroundStyle(validation.messageStyle)
        }

        Text(#localized(validation.effectKey))
            .font(.caption)
            .foregroundStyle(.secondary)

        EnabledToggle(isEnabled: $rule.isEnabled)
    }

    private func polarityLabel(for value: Bool) -> String {
        if rule.target == .fileType {
            return #localized(value ? "settings.rules.remove" : "settings.rules.add")
        }

        return #localized(value ? "settings.rules.invert" : "settings.rules.positive")
    }
}

private struct RuleSyntaxPicker<Selection: Hashable>: View {
    @Binding var selection: Selection
    let regex: Selection
    let glob: Selection

    var body: some View {
        Picker(#localized("settings.rules.syntax"), selection: $selection) {
            Text(#localized("exclusion.mode.regex")).tag(regex)
            Text(#localized("exclusion.mode.glob")).tag(glob)
        }
        .pickerStyle(.segmented)
    }
}

private struct EnabledToggle: View {
    @Binding var isEnabled: Bool

    var body: some View {
        Toggle(#localized("common.enabled"), isOn: $isEnabled)
    }
}

package struct ExclusionRuleSheetHost<Content: View>: View {
    @State private var sheet = ExclusionRuleSheetState()

    let addTitleKey: String
    let editTitleKey: String
    let addTitleResolver: ((Exclusions.Rule) -> String)?
    let tokens: [String]
    let atoms: [Rules.Atom]
    let allowsFileType: Bool
    @Binding var rules: [Exclusions.Rule]
    @ContentBuilder var content: (ExclusionRuleSheetState) -> Content

    package init(
        addTitleKey: String,
        editTitleKey: String,
        addTitleResolver: ((Exclusions.Rule) -> String)? = nil,
        tokens: [String] = [],
        atoms: [Rules.Atom] = [],
        allowsFileType: Bool = true,
        rules: Binding<[Exclusions.Rule]>,
        @ContentBuilder content: @escaping (ExclusionRuleSheetState) -> Content,
    ) {
        self.addTitleKey = addTitleKey
        self.editTitleKey = editTitleKey
        self.addTitleResolver = addTitleResolver
        self.tokens = tokens
        self.atoms = atoms
        self.allowsFileType = allowsFileType
        _rules = rules
        self.content = content
    }

    private func editorTitle(for sheet: ExclusionRuleSheetState) -> String {
        if sheet.editingIndex == nil, let addTitleResolver {
            return addTitleResolver(sheet.draftRule)
        }
        return #localized(sheet.editingIndex == nil ? addTitleKey : editTitleKey)
    }

    package var body: some View {
        content(sheet)
            .sheet(isPresented: $sheet.isAddingRule) {
                ExclusionRuleEditor(
                    rule: $sheet.draftRule,
                    title: editorTitle(for: sheet),
                    tokens: tokens,
                    atoms: atoms,
                    allowsFileType: allowsFileType,
                )
                .equatable()
                .modifier(RuleEditorDismissPresenter(
                    isAddingRule: $sheet.isAddingRule,
                    editingIndex: $sheet.editingIndex,
                    draftRule: $sheet.draftRule,
                    rules: $rules,
                ))
            }
    }
}

package struct RuleAtomEditor: View {
    @Binding var atom: Rules.Atom
    let title: String
    let reservedAtoms: [Rules.Atom]
    let onSave: () -> Void
    let onCancel: () -> Void

    package init(
        atom: Binding<Rules.Atom>,
        title: String,
        reservedAtoms: [Rules.Atom] = [],
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void,
    ) {
        _atom = atom
        self.title = title
        self.reservedAtoms = reservedAtoms
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private func duplicateName(for name: String) -> String? {
        let key = name.lowercased()
        guard !key.isEmpty else { return nil }

        return reservedAtoms.first {
            $0.id != atom.id
                && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
        }?.name
    }

    package var body: some View {
        let name = atom.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = duplicateName(for: name)
        let canSave = !name.isEmpty && name == atom.name && !atom.pattern.isEmpty && duplicate == nil

        return FormSheet(
            title: title,
            primaryTitle: #localized("common.save"),
            isPrimaryEnabled: canSave,
            onPrimary: { onSave() },
            onCancel: { onCancel() },
        ) {
            TextField(#localized("settings.rules.atomName"), text: $atom.name)

            if let duplicate {
                Text(#localized("exclusion.error.duplicateAtom", duplicate))
                    .font(.caption)
                    .foregroundStyle(Palette.destructive)
            }

            TextField(#localized("settings.rules.atomFragment"), text: $atom.pattern)
                .font(.body.monospaced())

            RuleSyntaxPicker(selection: $atom.mode, regex: .regex, glob: .glob)

            EnabledToggle(isEnabled: $atom.isEnabled)
        }
    }
}

package enum ExclusionRuleAction: Equatable {
    case edit(Exclusions.Rule.ID)
    case delete(Exclusions.Rule.ID)
    case moveUp(Exclusions.Rule.ID)
    case moveDown(Exclusions.Rule.ID)
}

package enum RuleRowHandler {
    case inert
    case edit(() -> Void)
    case commands(Exclusions.Rule.ID, (ExclusionRuleAction) -> Void)
}

package struct ExclusionRuleRowPresentation: Equatable {
    package let title: String
    package let caption: String

    package init(rule: Exclusions.Rule, name: String? = nil) {
        title = "\(Self.actionTitle(for: rule)) \(name ?? rule.name)"
        caption = rule.pattern
    }

    package init(atom: Rules.Atom) {
        let modeLabel = atom.mode == .glob
            ? #localized("exclusion.mode.glob")
            : #localized("exclusion.mode.regex")
        title = atom.name.isEmpty
            ? (atom.pattern.isEmpty ? modeLabel : atom.pattern)
            : atom.name
        caption = atom.pattern.isEmpty || atom.pattern == title
            ? modeLabel
            : #localized("exclusion.patternWithMode", atom.pattern, modeLabel)
    }

    private static func actionTitle(for rule: Exclusions.Rule) -> String {
        switch rule.target {
        case .fileType:
            let action = #localized(rule.negation ? "settings.rules.remove" : "settings.rules.add")
            let label = #localized(rule.category?.nameKey ?? "common.none")
            return "\(action) \(label)"

        case .exclusion:
            switch rule.kind {
            case .token:
                return #localized("settings.exclusionToken")

            case .glob, .regex:
                return #localized(rule.negation ? "settings.rules.invert" : "settings.rules.positive")
            }
        }
    }
}

package struct ExclusionRuleRow: View {
    let presentation: ExclusionRuleRowPresentation
    @Binding var isEnabled: Bool
    let showsToggle: Bool
    let identifier: String?
    let handler: RuleRowHandler
    let canMoveUp: Bool
    let canMoveDown: Bool

    package init(
        presentation: ExclusionRuleRowPresentation,
        isEnabled: Binding<Bool>,
        showsToggle: Bool = true,
        identifier: String? = nil,
        handler: RuleRowHandler = .inert,
        canMoveUp: Bool = true,
        canMoveDown: Bool = true,
    ) {
        self.presentation = presentation
        _isEnabled = isEnabled
        self.showsToggle = showsToggle
        self.identifier = identifier
        self.handler = handler
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
    }

    package var body: some View {
        ListRow(
            title: {
                Text(verbatim: presentation.title)
            },
            caption: {
                Text(verbatim: presentation.caption)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            },
            trailing: {
                HStack(spacing: Dimensions.Layout.base) {
                    if let reorder = reorderActions {
                        RowReorderButtons(
                            canMoveUp: canMoveUp,
                            canMoveDown: canMoveDown,
                            onUp: reorder.up,
                            onDown: reorder.down,
                            identifierPrefix: identifier ?? "settings.exclusions.reorder",
                        )
                    }

                    if showsToggle {
                        Toggle(isOn: $isEnabled) {
                            EmptyView()
                        }
                        .labelsHidden()
                        .padding(.leading, Dimensions.Layout.compact)
                        .accessibilityLabel(Text(verbatim: presentation.title))
                        .accessibilityIdentifier(identifier.map { "\($0).enabled" })
                    }

                    if showsMenu {
                        Menu {
                            menuContent
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel(#localized("accessibility.ruleActions"))
                        .accessibilityIdentifier(identifier.map { "\($0).actions" })
                    }
                }
            },
        )
        .contextMenu {
            menuContent
        }
    }

    private var reorderActions: (up: () -> Void, down: () -> Void)? {
        guard case let .commands(id, send) = handler else { return nil }

        return ({ send(.moveUp(id)) }, { send(.moveDown(id)) })
    }

    private var editAction: (() -> Void)? {
        switch handler {
        case .inert:
            nil

        case let .edit(action):
            action

        case let .commands(id, send):
            { send(.edit(id)) }
        }
    }

    private var deleteAction: (() -> Void)? {
        guard case let .commands(id, send) = handler else { return nil }

        return { send(.delete(id)) }
    }

    private var showsMenu: Bool {
        editAction != nil || deleteAction != nil
    }

    @ContentBuilder private var menuContent: some View {
        if let editAction {
            Button(#localized("menu.edit")) {
                editAction()
            }
            .accessibilityIdentifier(identifier.map { "\($0).edit" })
        }
        if editAction != nil, deleteAction != nil {
            Divider()
        }
        if let deleteAction {
            Button(#localized("common.delete"), role: .destructive) {
                deleteAction()
            }
            .accessibilityIdentifier(identifier.map { "\($0).delete" })
        }
    }
}

extension View {
    @ContentBuilder
    package func accessibilityIdentifier(_ identifier: String?) -> some View {
        if let identifier {
            accessibilityIdentifier(identifier)
        } else {
            self
        }
    }
}

@MemberwiseInit
package struct RowReorderButtons: View {
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onUp: () -> Void
    let onDown: () -> Void
    let identifierPrefix: String

    package var body: some View {
        Button(action: onUp) {
            Image(systemName: "chevron.up")
        }
        .buttonStyle(.borderless)
        .disabled(!canMoveUp)
        .accessibilityLabel(#localized("settings.shortcuts.moveUp"))
        .accessibilityIdentifier("\(identifierPrefix).moveUp")

        Button(action: onDown) {
            Image(systemName: "chevron.down")
        }
        .buttonStyle(.borderless)
        .disabled(!canMoveDown)
        .accessibilityLabel(#localized("settings.shortcuts.moveDown"))
        .accessibilityIdentifier("\(identifierPrefix).moveDown")
    }
}
