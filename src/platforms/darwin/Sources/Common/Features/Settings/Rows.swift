public import Backend
public import Shared
public import SwiftUI
import Design
import Foundation
import Macros

package struct SettingsRow: Sendable, Identifiable {
    package let key: String
    package let identifier: String
    package let scope: SettingsScope
    private let availability: (@MainActor @Sendable (AppSettingsModel) -> Bool)?

    package var id: String {
        identifier
    }

    package var label: String {
        #localized(key)
    }

    package init(
        _ key: String,
        id identifier: String,
        scope: SettingsScope = .streamlined,
        isAvailable: (@MainActor @Sendable (AppSettingsModel) -> Bool)? = nil,
    ) {
        self.key = key
        self.identifier = identifier
        self.scope = scope
        availability = isAvailable
    }

    @MainActor
    package func isAvailable(in settings: AppSettingsModel) -> Bool {
        availability?(settings) ?? true
    }
}

@MemberwiseInit(access: "package")
package struct SettingsSectionDeclaration: Sendable {
    package var key: String?
    package var rows: [SettingsRow] = []
    package var terms: [String] = []
    package var keywords: [String] = []
    package var scope: SettingsScope = .streamlined
}

@MemberwiseInit(access: "package")
package struct SettingsSection: Sendable {
    package let pane: SettingsPane
    package let declaration: SettingsSectionDeclaration

    package let id: String

    package let keyNames: @MainActor @Sendable () -> [String]
    package let domain: Defaults

    package var key: String {
        declaration.key ?? id
    }
}

extension SettingsSection {
    package init(
        pane: SettingsPane,
        key: String,
        id: String? = nil,
        rows: [SettingsRow] = [],
        terms: [String] = [],
        keywords: [String] = [],
        scope: SettingsScope = .streamlined,
        keyNames: [String] = [],
        domain: Defaults = .standard,
    ) {
        self.init(
            pane: pane,
            key: key,
            id: id,
            rows: rows,
            terms: terms,
            keywords: keywords,
            scope: scope,
            keyNames: { keyNames },
            domain: domain,
        )
    }

    package init(
        pane: SettingsPane,
        key: String,
        id: String? = nil,
        rows: [SettingsRow] = [],
        terms: [String] = [],
        keywords: [String] = [],
        scope: SettingsScope = .streamlined,
        keyNames: @escaping @MainActor @Sendable () -> [String],
        domain: Defaults = .standard,
    ) {
        self.init(
            pane: pane,
            declaration: SettingsSectionDeclaration(
                key: key,
                rows: rows,
                terms: terms,
                keywords: keywords,
                scope: scope,
            ),
            id: id ?? key,
            keyNames: keyNames,
            domain: domain,
        )
    }
}

package struct SettingsSectionHighlight: Equatable, Sendable {
    package var sectionID: String
    package var rowID: String?
    package var token: Int
}

extension EnvironmentValues {
    @Entry package var settingsSectionHighlight: SettingsSectionHighlight?
}

package struct SettingsRestore: Sendable {
    package let titleKey: String
    package let confirmTitleKey: String
    package let confirmActionKey: String
    package let messageKey: String?
    package let identifier: String
    package let isDisabled: Bool
    package let action: @MainActor @Sendable () -> Void

    package init(
        titleKey: String = "settings.restoreDefaults",
        confirmTitleKey: String? = nil,
        confirmActionKey: String = "settings.restore",
        messageKey: String? = nil,
        identifier: String,
        isDisabled: Bool = false,
        action: @escaping @MainActor @Sendable () -> Void,
    ) {
        self.titleKey = titleKey
        self.confirmTitleKey = confirmTitleKey ?? titleKey
        self.confirmActionKey = confirmActionKey
        self.messageKey = messageKey
        self.identifier = identifier
        self.isDisabled = isDisabled
        self.action = action
    }
}

@MainActor
package struct SettingsRestoreButton: View {
    let restore: SettingsRestore
    @State private var confirms = false

    package var body: some View {
        Button(#localized(restore.titleKey)) { confirms = true }
            .buttonStyle(.borderless)
            .font(.caption)
            .disabled(restore.isDisabled)
            .accessibilityIdentifier(restore.identifier)
            .alert(#localized(restore.confirmTitleKey), isPresented: $confirms) {
                Button(#localized(restore.confirmActionKey), role: .destructive) { restore.action() }
                    .accessibilityIdentifier("\(restore.identifier).confirm")
                Button(#localized("common.cancel"), role: .cancel) {}
                    .accessibilityIdentifier("\(restore.identifier).cancel")
            } message: {
                if let messageKey = restore.messageKey {
                    Text(#localized(messageKey))
                }
            }
    }
}

@MainActor
package struct SettingsSectionHeader<Trailing: View>: View {
    let section: SettingsSection

    let showsRestore: Bool
    let restore: SettingsRestore?
    @ContentBuilder var trailing: Trailing

    package init(
        _ section: SettingsSection,
        showsRestore: Bool = true,
        restore: SettingsRestore? = nil,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.section = section
        self.showsRestore = showsRestore
        self.restore = restore
        self.trailing = trailing()
    }

    package var body: some View {
        let keyNames = section.keyNames()
        return HStack(spacing: Dimensions.Layout.compact) {
            Text(#localized(section.key))
            #if os(iOS)

                .font(.subheadline)
                .textCase(.uppercase)
                .foregroundStyle(Color.primary.opacity(0.65))
            #elseif canImport(AppKit)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            #endif
            Spacer()

            accessory(keyNames)
                .layoutPriority(1)
        }
        .padding(.horizontal, Dimensions.Layout.compact)
        .accessibilityIdentifier(accessibilityIdentifierPrefix)
        .background {
            RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous)
                .fill(Wash.active.opacity(flashOpacity))
                .animation(.easeInOut(duration: 0.25).respectingReduceMotion, value: flashOpacity)
        }
        .task(id: highlight?.token) {
            flashOpacity = 0
            guard isHighlighted else { return }

            flashOpacity = Wash.emphasis
            try? await Task.sleep(for: .seconds(1.4))
            flashOpacity = 0
        }
    }

    @ContentBuilder private func accessory(_ keyNames: [String]) -> some View {
        trailing
        #if canImport(AppKit)
            if showsRestore, let restore = effectiveRestore(keyNames) {
                SettingsRestoreButton(restore: restore)
            }
        #endif
    }

    private func effectiveRestore(_ keyNames: [String]) -> SettingsRestore? {
        if let restore { return restore }

        guard !keyNames.isEmpty else { return nil }

        let domain = section.domain
        return SettingsRestore(
            identifier: "\(accessibilityIdentifierPrefix).restoreDefaults",
            isDisabled: keyNames.contains { domain.isForced($0) },
        ) { domain.removeValues(forKeyNames: keyNames) }
    }

    @Environment(\.settingsSectionHighlight)
    private var highlight
    @State private var flashOpacity: CGFloat = 0

    private var isHighlighted: Bool {
        guard let highlight else { return false }

        return section.id == highlight.sectionID
    }

    private var accessibilityIdentifierPrefix: String {
        var key = Substring(section.id)
        for prefix in ["settings.", "common."] where key.hasPrefix(prefix) {
            key = key.dropFirst(prefix.count)
        }
        if key.hasSuffix(".section") {
            key = key.dropLast(".section".count)
        }
        let panePrefix = "\(section.pane.rawValue)."
        if key.hasPrefix(panePrefix) {
            key = key.dropFirst(panePrefix.count)
        }

        return "settings.\(section.pane.rawValue).\(key)"
    }
}

extension SettingsSectionHeader where Trailing == EmptyView {
    package init(_ section: SettingsSection) {
        self.init(section) { EmptyView() }
    }

    package init(_ section: SettingsSection, restore: SettingsRestore?) {
        self.init(section, restore: restore) { EmptyView() }
    }
}

private struct SettingsRowDecoration: ViewModifier {
    let row: SettingsRow
    @Environment(\.settingsSectionHighlight) private var highlight
    @State private var flashOpacity: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .id(row.identifier)
            .accessibilityIdentifier(row.identifier)
            .background {
                RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous)
                    .fill(Wash.active.opacity(flashOpacity))
                    .animation(.easeInOut(duration: 0.25).respectingReduceMotion, value: flashOpacity)
            }
            .task(id: highlight?.token) {
                flashOpacity = 0
                guard highlight?.rowID == row.identifier else { return }

                flashOpacity = Wash.emphasis
                try? await Task.sleep(for: .seconds(1.4))
                flashOpacity = 0
            }
    }
}

@MemberwiseInit(access: "package")
package struct SettingsRowAttachment: ViewModifier {
    package let row: SettingsRow?
    package let identifier: String

    package func body(content: Content) -> some View {
        if let row {
            content.settingsRow(row)
        } else {
            content.accessibilityIdentifier(identifier)
        }
    }
}

extension View {
    package func settingsRow(_ row: SettingsRow) -> some View {
        modifier(SettingsRowDecoration(row: row))
    }
}

extension View {
    package func disabledIfForced(_ key: String, in domain: Defaults = .shared) -> some View {
        disabled(domain.isForced(key))
    }
}

package struct SettingsToggleRow: View {
    let titleKey: String
    @Binding var isOn: Bool
    let forcedKey: String?
    let domain: Defaults
    let isDisabled: Bool
    let identifier: String
    let row: SettingsRow?

    package init(
        _ row: SettingsRow,
        isOn: Binding<Bool>,
        forcedKey: String? = nil,
        domain: Defaults = .standard,
        isDisabled: Bool = false,
    ) {
        self.init(
            titleKey: row.key,
            isOn: isOn,
            forcedKey: forcedKey,
            domain: domain,
            isDisabled: isDisabled,
            identifier: row.identifier,
            row: row,
        )
    }

    private init(
        titleKey: String,
        isOn: Binding<Bool>,
        forcedKey: String?,
        domain: Defaults,
        isDisabled: Bool,
        identifier: String,
        row: SettingsRow?,
    ) {
        self.titleKey = titleKey
        _isOn = isOn
        self.forcedKey = forcedKey
        self.domain = domain
        self.isDisabled = isDisabled
        self.identifier = identifier
        self.row = row
    }

    package var body: some View {
        toggle
            .disabled(isDisabled)
            .modifier(SettingsRowAttachment(row: row, identifier: identifier))
    }

    @ContentBuilder private var toggle: some View {
        if let forcedKey {
            Toggle(#localized(titleKey), isOn: $isOn)
                .disabledIfForced(forcedKey, in: domain)
        } else {
            Toggle(#localized(titleKey), isOn: $isOn)
        }
    }
}

package struct SettingsByteCountRow: View {
    let title: String
    @Binding var bytes: UInt64
    var isForced = false
    var zeroMeaning: Text?

    package init(
        _ title: String, bytes: Binding<UInt64>, isForced: Bool = false,
        zeroMeaning: Text? = nil,
    ) {
        self.title = title
        _bytes = bytes
        self.isForced = isForced
        self.zeroMeaning = zeroMeaning
    }

    package var body: some View {
        SettingsNumberRow(
            title,
            value: $bytes,
            format: .number,
            meaning: bytes == 0 ? zeroMeaning : Text(Formatting.byteCount(bytes)),
            isForced: isForced,
        )
    }
}

package struct SettingsOctalRow: View {
    let title: String
    @Binding var mode: UInt32
    var isForced = false
    @State private var text: String

    package init(_ title: String, mode: Binding<UInt32>, isForced: Bool = false) {
        self.title = title
        _mode = mode
        self.isForced = isForced
        text = String(mode.wrappedValue, radix: 8)
    }

    private var parsed: UInt32? {
        guard !text.isEmpty, let value = UInt32(text, radix: 8), value <= 0o7777 else {
            return nil
        }

        return value
    }

    package var body: some View {
        ValueRow(
            title,
            caption: {
                if parsed == nil {
                    Text(#localized("settings.enterMode00007777"))
                        .font(.caption)
                        .foregroundStyle(Palette.destructive)
                }
            },
            trailing: {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(
                        parsed == nil ? AnyShapeStyle(Palette.destructive) : AnyShapeStyle(.primary),
                    )
                    .invalidShake(value: text, isEnabled: parsed == nil)
                    .accessibilityLabel(title)
                    .onChange(of: text) {
                        guard let value = parsed, value != mode else { return }

                        mode = value
                    }
                    .onChange(of: mode) { _, newValue in
                        guard parsed != newValue else { return }

                        text = String(newValue, radix: 8)
                    }
                    .fieldFocusRing()
            },
        )
        .disabled(isForced)
    }
}

extension Array where Element: Identifiable {
    func matchingIndices(_ predicate: (Element) -> Bool) -> [Int] {
        indices.filter { predicate(self[$0]) }
    }

    mutating func moveMatching(_ predicate: (Element) -> Bool, from: Int, to: Int) {
        let positions = matchingIndices(predicate)
        guard positions.indices.contains(from), to >= 0, to <= positions.count else { return }

        var values = positions.map { self[$0] }
        let item = values.remove(at: from)
        let insertion = Swift.min(Swift.max(to > from ? to - 1 : to, 0), values.count)
        values.insert(item, at: insertion)

        var cursor = 0
        for index in indices where predicate(self[index]) {
            self[index] = values[cursor]
            cursor += 1
        }
    }

    mutating func moveMatching(id: Element.ID, by offset: Int, where predicate: (Element) -> Bool) {
        let positions = matchingIndices(predicate)
        guard let from = positions.firstIndex(where: { self[$0].id == id }) else { return }

        let destination = offset < 0 ? from - 1 : from + 2
        guard destination >= 0, destination <= positions.count else { return }

        moveMatching(predicate, from: from, to: destination)
    }
}

@MemberwiseInit
package struct ItemOrderEditor: View {
    let items: [String]
    let itemsBinding: Binding<[String]>
    let candidates: [String]
    let label: (String) -> String
    var addItemTitle: LocalizedStringResource = "settings.shortcuts.addItem"
    var isForced: Bool = false
    var emptyFootnote: LocalizedStringResource?
    let identifierPrefix: String

    package var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { index, token in
            ItemOrderRow(
                title: label(token),
                index: index,
                token: token,
                identifier: "\(identifierPrefix).\(token)",
                items: itemsBinding,
                isForced: isForced,
            )
        }

        if !candidates.isEmpty {
            Menu {
                ForEach(candidates, id: \.self) { token in
                    Button(label(token)) {
                        var current = itemsBinding.wrappedValue
                        current.append(token)
                        itemsBinding.wrappedValue = current
                    }
                    .accessibilityIdentifier("\(identifierPrefix).add.\(token)")
                }
            } label: {
                Label {
                    Text(Localization.resource(addItemTitle))
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .disabled(isForced)
            .accessibilityIdentifier("\(identifierPrefix).add")
        }

        if let emptyFootnote, items.isEmpty {
            Text(Localization.resource(emptyFootnote))
                .font(.caption)
        }
    }
}

private struct ItemOrderRow: View {
    let title: String
    let index: Int
    let token: String
    let identifier: String
    @Binding var items: [String]
    var isForced = false

    private var currentIndex: Int? {
        guard items.indices.contains(index), items[index] == token else { return nil }

        return index
    }

    private func move(by offset: Int) {
        guard let current = currentIndex, items.indices.contains(current + offset) else { return }

        items.swapAt(current, current + offset)
    }

    private func remove() {
        guard let current = currentIndex else { return }

        items.remove(at: current)
    }

    var body: some View {
        ValueRow(Text(verbatim: title)) {
            HStack(alignment: .firstTextBaseline, spacing: Dimensions.Layout.base) {
                RowReorderButtons(
                    canMoveUp: !isForced && (currentIndex.map { $0 > 0 } ?? false),
                    canMoveDown: !isForced && (currentIndex.map { $0 < items.count - 1 } ?? false),
                    onUp: { move(by: -1) },
                    onDown: { move(by: 1) },
                    identifierPrefix: identifier,
                )

                Button(action: remove) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .disabled(isForced)
                .accessibilityLabel(#localized("settings.shortcuts.remove"))
                .accessibilityIdentifier("\(identifier).remove")
            }
        }
    }
}

package struct PaidScopeLock<Content: View>: View {
    @Environment(\.hasPaidAccess) private var hasPaidAccess
    @Environment(\.onShowPaidPane) private var onShowPaidPane
    let isStandardScope: Bool
    @ContentBuilder var content: Content

    package init(isStandardScope: Bool, @ContentBuilder content: () -> Content) {
        self.isStandardScope = isStandardScope
        self.content = content()
    }

    package var body: some View {
        if isStandardScope, !hasPaidAccess {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    HStack(spacing: Dimensions.Layout.compact) {
                        Text(#localized("settings.standardScopePaidOnly"))
                            .rowNote()
                        Spacer(minLength: Dimensions.Layout.compact)
                        Button(#localized("settings.paid.badge")) { onShowPaidPane?() }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("settings.standardScope.paid")
                    }
                    .padding(.horizontal, Dimensions.Layout.sheet)
                    .padding(.vertical, Dimensions.Layout.base)
                }
                .accessibilityIdentifier("settings.standardScope.locked")
        } else {
            content
        }
    }
}

package struct SettingsPaidControl<Control: View>: View {
    let isPaid: Bool
    let label: String
    let value: String
    let identifier: String
    let row: SettingsRow?
    @ContentBuilder var control: Control
    @Environment(\.onShowPaidPane) private var onShowPaidPane

    package init(
        isPaid: Bool,
        label: String,
        value: String,
        identifier: String,
        @ContentBuilder control: () -> Control,
    ) {
        self.isPaid = isPaid
        self.label = label
        self.value = value
        self.identifier = identifier
        row = nil
        self.control = control()
    }

    package init(
        isPaid: Bool,
        label: String,
        value: String,
        row: SettingsRow,
        @ContentBuilder control: () -> Control,
    ) {
        self.isPaid = isPaid
        self.label = label
        self.value = value
        identifier = row.identifier
        self.row = row
        self.control = control()
    }

    package var body: some View {
        Group {
            if isPaid {
                control
            } else {
                Button {
                    onShowPaidPane?()
                } label: {
                    LabeledContent {
                        Text(value)
                    } label: {
                        Text(label)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text(#localized("settings.engine.paidHint")))
            }
        }
        .modifier(SettingsRowAttachment(row: row, identifier: identifier))
    }
}

package struct SettingsPaidPickerRow<Value: Hashable>: View {
    let label: String
    @Binding var value: Value
    let options: [Value]
    let identifier: String
    let row: SettingsRow?
    let title: (Value) -> String
    @Environment(\.hasPaidAccess) private var hasPaidAccess

    package init(
        label: String,
        value: Binding<Value>,
        options: [Value],
        identifier: String,
        title: @escaping (Value) -> String,
    ) {
        self.label = label
        _value = value
        self.options = options
        self.identifier = identifier
        row = nil
        self.title = title
    }

    package init(
        _ row: SettingsRow,
        value: Binding<Value>,
        options: [Value],
        title: @escaping (Value) -> String,
    ) {
        label = row.key
        _value = value
        self.options = options
        identifier = row.identifier
        self.row = row
        self.title = title
    }

    package var body: some View {
        if let row {
            SettingsPaidControl(
                isPaid: hasPaidAccess,
                label: #localized(label),
                value: #localized(title(value)),
                row: row,
            ) {
                picker
            }
        } else {
            SettingsPaidControl(
                isPaid: hasPaidAccess,
                label: #localized(label),
                value: #localized(title(value)),
                identifier: identifier,
            ) {
                picker
            }
        }
    }

    private var picker: some View {
        Picker(selection: $value) {
            ForEach(options, id: \.self) { option in
                Text(#localized(title(option))).tag(option)
            }
        } label: {
            Text(#localized(label))
        }
        .pickerStyle(.menu)
    }
}
