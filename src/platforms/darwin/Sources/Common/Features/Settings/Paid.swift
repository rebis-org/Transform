public import SwiftUI
import Design
import Macros
import Shared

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
        self.control = control()
    }

    package var body: some View {
        if isPaid {
            control
                .accessibilityIdentifier(identifier)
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
            .accessibilityIdentifier(identifier)
        }
    }
}

package struct SettingsPaidPickerRow<Value: Hashable>: View {
    let label: String
    @Binding var value: Value
    let options: [Value]
    let identifier: String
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
        self.title = title
    }

    package var body: some View {
        SettingsPaidControl(
            isPaid: hasPaidAccess,
            label: #localized(label),
            value: #localized(title(value)),
            identifier: identifier,
        ) {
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
}
