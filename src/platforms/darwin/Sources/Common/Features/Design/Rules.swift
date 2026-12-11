public import Observation
package import SwiftUI
@_exported import Backend
import Foundation
@_exported import Macros
import Shared

extension Workflow {
    fileprivate var labelKey: String {
        switch self {
        case .archive:
            "operation.archive"

        case .browseArchive:
            "browser.title"

        case .unarchive:
            "operation.unarchive"

        case .compress:
            "operation.compress"

        case .decompress:
            "operation.decompress"
        }
    }
}

extension Disclosure {
    fileprivate var labelKey: String {
        switch self {
        case .fullWorkflow:
            "disclosure.standard"

        case .partialWorkflow:
            "disclosure.partial"

        case .decodeOnly:
            "design.decodeOnly"

        case .unsupported:
            "disclosure.unsupported"
        }
    }
}

extension Constraint {
    fileprivate var labelKey: String {
        switch self {
        case .utf8TextEntriesOnly:
            "constraint.utf8TextEntries"
        }
    }
}

@MemberwiseInit
package struct SupportedFormatsRows: View {
    let capabilities: Capabilities?

    package var body: some View {
        if let capabilities {
            ForEach(capabilities.formats, id: \.format) { capability in
                FormatCapabilityRow(capability: capability)
                    .accessibilityIdentifier("settings.archives.formats.\(capability.format.rawValue)")
            }
        } else {
            LoadingView(#localized("design.loadingSupportedFormats"))
        }
    }
}

private struct FormatCapabilityRow: View {
    let capability: FormatCapability

    private var formatIdentifier: String {
        capability.format.rawValue
    }

    private var formatName: String {
        formatIdentifier.uppercased()
    }

    private var disclosure: String {
        #localized(capability.disclosure.labelKey)
    }

    private var workflows: [String] {
        capability.workflows
            .sorted(using: KeyPathComparator(\.rawValue))
            .map { #localized($0.labelKey) }
    }

    private var constraint: String? {
        capability.createConstraint.map { #localized($0.labelKey) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Dimensions.Layout.compact) {
            HStack {
                Text(verbatim: formatName)
                    .font(.body)
                Spacer()
                Text(verbatim: disclosure)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !workflows.isEmpty {
                FlowLayout(badges: workflows)
            }

            if let constraint {
                Label(constraint, systemImage: "exclamationmark.triangle")
                    .captionText()
            }

            if !capability.notes.isEmpty {
                Text(#localized("capabilities.notes"))
                    .font(.caption.weight(.semibold))

                ForEach(Array(capability.notes.enumerated()), id: \.offset) { index, note in
                    Text(verbatim: "* \(note)")
                        .captionText()
                        .accessibilityIdentifier("capabilities.note.\(formatIdentifier).\(index)")
                }
            }
        }
    }
}

private struct FlowLayout: View {
    let badges: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Dimensions.Layout.small) { badgeViews }
            VStack(alignment: .leading, spacing: Dimensions.Layout.compact) { badgeViews }
        }
    }

    private var badgeViews: some View {
        ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
            Text(verbatim: badge)
                .font(.caption)
                .padding(.horizontal, Dimensions.Layout.base)
                .padding(.vertical, Dimensions.Layout.hairline)
                .background(.secondary.opacity(0.15), in: Capsule())
        }
    }
}

@Observable
@MainActor
public final class ExclusionRuleSheetState {
    public var isAddingRule = false
    public var draftRule = Exclusions.Rule(name: "", pattern: "")
    public var editingIndex: Int?

    public init() {}
}

private struct RuleDirection {
    let target: Exclusions.Rule.Target
    let negation: Bool
    let effect: String
    let polarity: String
}

private enum RuleDirections {
    static let table: [RuleDirection] = [
        RuleDirection(target: .exclusion, negation: false, effect: "settings.rules.effect.exclude", polarity: "settings.rules.positive"),
        RuleDirection(target: .exclusion, negation: true, effect: "settings.rules.effect.reinclude", polarity: "settings.rules.invert"),
        RuleDirection(target: .fileType, negation: false, effect: "settings.rules.effect.add", polarity: "settings.rules.add"),
        RuleDirection(target: .fileType, negation: true, effect: "settings.rules.effect.remove", polarity: "settings.rules.remove"),
    ]

    static func of(_ rule: Exclusions.Rule) -> RuleDirection {
        of(target: rule.target, negation: rule.negation)
    }

    static func of(target: Exclusions.Rule.Target, negation: Bool) -> RuleDirection {
        table.first { $0.target == target && $0.negation == negation } ?? table[0]
    }
}

private enum RuleKindLabel {
    static let table: [(kind: Rules.Rule.Kind, patternKey: String)] = [
        (.glob, "design.globPattern"),
        (.regex, "design.regexPattern"),
        (.token, "exclusion.kind.token"),
    ]

    static func row(_ kind: Rules.Rule.Kind) -> (kind: Rules.Rule.Kind, patternKey: String) {
        table.first { $0.kind == kind } ?? table[0]
    }
}

private struct RuleModeLabel {
    let mode: Rules.Rule.Mode
    let labelKey: String

    static let table: [Self] = [
        Self(mode: .regex, labelKey: "exclusion.mode.regex"),
        Self(mode: .glob, labelKey: "exclusion.mode.glob"),
    ]

    static func row(_ mode: Rules.Rule.Mode) -> Self {
        table.first { $0.mode == mode } ?? table[0]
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
        patternLabelKey = RuleKindLabel.row(rule.kind).patternKey
        effectKey = RuleDirections.of(rule).effect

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
}

@MemberwiseEquatable
package struct ExclusionRuleEditor: View, Equatable {
    @Binding var rule: Exclusions.Rule
    let title: String
    let tokens: [String]
    let atoms: [Rules.Atom]
    let allowsFileType: Bool
    @EqualityExcluded let onSave: () -> Void
    @EqualityExcluded let onCancel: () -> Void

    package init(
        rule: Binding<Exclusions.Rule>,
        title: String,
        tokens: [String] = [],
        atoms: [Rules.Atom] = [],
        allowsFileType: Bool = true,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void,
    ) {
        _rule = rule
        self.title = title
        self.tokens = tokens
        self.atoms = atoms
        self.allowsFileType = allowsFileType
        self.onSave = onSave
        self.onCancel = onCancel
    }

    package var body: some View {
        let validation = RuleValidation(rule: rule, tokens: tokens, atoms: atoms)
        return SheetFrame(
            title: title,
            primaryTitle: #localized("common.save"),
            isPrimaryEnabled: validation.canSave,
            sizing: .editor,
            onPrimary: onSave,
            onCancel: onCancel,
        ) {
            fields(validation)
        }
    }

    @ContentBuilder private func fields(_ validation: RuleValidation) -> some View {
        TextField(#localized("common.name"), text: $rule.name)

        RuleModePicker(selection: $rule.kind, regex: .regex, glob: .glob)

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
            .captionText()

        Toggle(#localized("common.enabled"), isOn: $rule.isEnabled)
    }

    private func polarityLabel(for value: Bool) -> String {
        #localized(RuleDirections.of(target: rule.target, negation: value).polarity)
    }
}

private struct RuleModePicker<Selection: Hashable>: View {
    @Binding var selection: Selection
    let regex: Selection
    let glob: Selection

    var body: some View {
        Picker(#localized("settings.rules.syntax"), selection: $selection) {
            ForEach(RuleModeLabel.table, id: \.mode) { row in
                Text(#localized(row.labelKey)).tag(row.mode == .regex ? regex : glob)
            }
        }
        .pickerStyle(.segmented)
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
                    onSave: {
                        sheet.isAddingRule = false
                        rules = Exclusions.applying(sheet.draftRule, editingIndex: sheet.editingIndex, to: rules)
                        sheet.editingIndex = nil
                    },
                    onCancel: {
                        sheet.isAddingRule = false
                        sheet.editingIndex = nil
                    },
                )
                .equatable()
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

        return SheetFrame(
            title: title,
            primaryTitle: #localized("common.save"),
            isPrimaryEnabled: canSave,
            sizing: .editor,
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

            RuleModePicker(selection: $atom.mode, regex: .regex, glob: .glob)

            Toggle(#localized("common.enabled"), isOn: $atom.isEnabled)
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

private struct RuleRowCommands {
    let edit: (() -> Void)?
    let delete: (() -> Void)?
    let onUp: (() -> Void)?
    let onDown: (() -> Void)?

    init(_ handler: RuleRowHandler) {
        switch handler {
        case .inert:
            edit = nil
            delete = nil
            onUp = nil
            onDown = nil

        case let .edit(action):
            edit = action
            delete = nil
            onUp = nil
            onDown = nil

        case let .commands(id, send):
            edit = { send(.edit(id)) }
            delete = { send(.delete(id)) }
            onUp = { send(.moveUp(id)) }
            onDown = { send(.moveDown(id)) }
        }
    }
}

package struct ExclusionRuleRowPresentation: Equatable {
    package let title: String
    package let caption: String

    package init(rule: Exclusions.Rule, name: String? = nil) {
        title = "\(Self.actionTitle(for: rule)) \(name ?? rule.name)"
        caption = rule.pattern
    }

    package init(atom: Rules.Atom) {
        let modeLabel = #localized(RuleModeLabel.row(atom.mode).labelKey)
        title = atom.name.isEmpty
            ? (atom.pattern.isEmpty ? modeLabel : atom.pattern)
            : atom.name
        caption = atom.pattern.isEmpty || atom.pattern == title
            ? modeLabel
            : #localized("exclusion.patternWithMode", atom.pattern, modeLabel)
    }

    private static func actionTitle(for rule: Exclusions.Rule) -> String {
        let direction = RuleDirections.of(rule)
        switch rule.target {
        case .fileType:
            let label = #localized(rule.category?.nameKey ?? "common.none")
            return "\(#localized(direction.polarity)) \(label)"

        case .exclusion:
            guard rule.kind == .token else { return #localized(direction.polarity) }

            return #localized("settings.exclusionToken")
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
        let commands = RuleRowCommands(handler)
        return ListRow(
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
                    if let onUp = commands.onUp, let onDown = commands.onDown {
                        RowReorderButtons(
                            canMoveUp: canMoveUp,
                            canMoveDown: canMoveDown,
                            onUp: onUp,
                            onDown: onDown,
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

                    if commands.edit != nil || commands.delete != nil {
                        Menu {
                            menuContent(commands)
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
            menuContent(commands)
        }
    }

    @ContentBuilder private func menuContent(_ commands: RuleRowCommands) -> some View {
        if let edit = commands.edit {
            Button(#localized("menu.edit")) {
                edit()
            }
            .accessibilityIdentifier(identifier.map { "\($0).edit" })
        }
        if commands.edit != nil, commands.delete != nil {
            Divider()
        }
        if let delete = commands.delete {
            Button(#localized("common.delete"), role: .destructive) {
                delete()
            }
            .accessibilityIdentifier(identifier.map { "\($0).delete" })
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
        button(up: true)
        button(up: false)
    }

    private func button(up: Bool) -> some View {
        let suffix = up ? "moveUp" : "moveDown"
        return Button(action: up ? onUp : onDown) {
            Image(systemName: up ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(.borderless)
        .disabled(up ? !canMoveUp : !canMoveDown)
        .accessibilityLabel(#localized(up ? "settings.shortcuts.moveUp" : "settings.shortcuts.moveDown"))
        .accessibilityIdentifier("\(identifierPrefix).\(suffix)")
    }
}
