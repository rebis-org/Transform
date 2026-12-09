public import SwiftUI
import Foundation
import Shared

public struct PressableButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? Motion.pressScale : 1.0)
            .animation(Motion.press.respectingReduceMotion, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    public static var pressable: PressableButtonStyle {
        PressableButtonStyle()
    }
}

extension View {
    package func fieldFocusRing() -> some View {
        modifier(FieldFocusRing())
    }
}

private struct FieldFocusRing: ViewModifier {
    @FocusState private var isFocused: Bool

    package func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .padding(.horizontal, Dimensions.Layout.compact)
            .padding(.vertical, Dimensions.Layout.hairline)
            .background {
                RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isFocused ? 1 : 0), lineWidth: 2)
            }
            .animation(Motion.highlight.respectingReduceMotion, value: isFocused)
    }
}

package struct ExpandableSection<Label: View, Content: View>: View {
    @Binding package var isExpanded: Bool
    @ContentBuilder package let label: () -> Label
    @ContentBuilder package let content: () -> Content

    package init(
        isExpanded: Binding<Bool>,
        @ContentBuilder label: @escaping () -> Label,
        @ContentBuilder content: @escaping () -> Content,
    ) {
        _isExpanded = isExpanded
        self.label = label
        self.content = content
    }

    package var body: some View {
        Section(isExpanded: $isExpanded) {
            content()
        } header: {
            label()
        }
    }
}

package enum SearchMatchStyle {
    package static func apply(to container: inout AttributeContainer) {
        container.foregroundColor = .accentColor
        container.inlinePresentationIntent = .stronglyEmphasized
    }
}

package enum StepperStep {
    package static func count(in range: ClosedRange<Int>) -> Int {
        roundPowerOfTwo((range.upperBound - range.lowerBound) / 16)
    }

    package static func duration(in range: ClosedRange<Int>) -> Int {
        roundLadder((range.upperBound - range.lowerBound) / 16)
    }

    private static func roundPowerOfTwo(_ value: Int) -> Int {
        var step = 1
        while step * 2 <= max(1, value) {
            step *= 2
        }
        return step
    }

    private static func roundLadder(_ value: Int) -> Int {
        var best = 1
        var magnitude = 1
        while magnitude <= max(1, value) {
            for factor in [1, 2, 5] where magnitude * factor <= value {
                best = magnitude * factor
            }
            magnitude *= 10
        }
        return best
    }
}

package struct StepperValueRow<Value: Strideable, ValueView: View>: View {
    let title: String
    @Binding var value: Value
    let bounds: ClosedRange<Value>
    let step: Value.Stride
    let valueView: (Value) -> ValueView

    package init(
        _ title: String,
        value: Binding<Value>,
        in bounds: ClosedRange<Value>,
        step: Value.Stride,
        @ContentBuilder valueView: @escaping (Value) -> ValueView,
    ) {
        self.title = title
        _value = value
        self.bounds = bounds
        self.step = step
        self.valueView = valueView
    }

    package var body: some View {
        Stepper(value: $value, in: bounds, step: step) {
            ValueRow(title) {
                valueView(value)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension StepperValueRow where ValueView == Text {
    package init(
        _ title: String,
        value: Binding<Value>,
        in bounds: ClosedRange<Value>,
        step: Value.Stride,
    ) {
        self.init(title, value: value, in: bounds, step: step) {
            Text(verbatim: String(describing: $0))
        }
    }
}

private struct PlainValueField<Format: ParseableFormatStyle>: View
    where Format.FormatOutput == String {
    @Binding var value: Format.FormatInput
    let format: Format
    let accessibilityTitle: String

    var body: some View {
        TextField("", value: $value, format: format)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(accessibilityTitle)
    }
}

public struct SettingsNumberRow<Format: ParseableFormatStyle>: View
    where Format.FormatInput: Equatable, Format.FormatOutput == String {
    let title: String
    @Binding private var value: Format.FormatInput
    let format: Format
    var meaning: Text?
    var isForced = false

    public init(
        _ title: String,
        value: Binding<Format.FormatInput>,
        format: Format,
        meaning: Text? = nil,
        isForced: Bool = false,
    ) {
        self.title = title
        _value = value
        self.format = format
        self.meaning = meaning
        self.isForced = isForced
    }

    public var body: some View {
        ValueRow(title) {
            HStack(alignment: .firstTextBaseline, spacing: Dimensions.Layout.small) {
                PlainValueField(value: $value, format: format, accessibilityTitle: title)
                    .fieldFocusRing()
                if let meaning {
                    meaning.foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isForced)
    }
}

extension View {
    public func groupedForm() -> some View {
        formStyle(.grouped)
    }
}
