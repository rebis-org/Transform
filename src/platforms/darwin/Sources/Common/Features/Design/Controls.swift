public import Backend
public import SwiftUI
import Foundation
import Macros
import Shared

#if canImport(AppKit)
    import AppKit
#endif

extension View {
    public func debugRender() -> some View {
        #if DEBUG
            modifier(DebugRenderModifier())
        #else
            self
        #endif
    }

    public func onSubmitUnlessComposing(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
            onSubmit {
                guard !Composition.isComposing else { return }

                action()
            }
        #else
            onSubmit(action)
        #endif
    }
}

private struct FlashHighlight: ViewModifier {
    let token: Int?
    let isHighlighted: Bool
    @State private var opacity: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle.chip
                    .fill(Wash.active.opacity(opacity))
                    .animation(.easeInOut(duration: 0.25).respectingReduceMotion, value: opacity)
            }
            .task(id: token) {
                opacity = 0
                guard isHighlighted else { return }

                opacity = Wash.emphasis
                try? await Task.sleep(for: .seconds(1.4))
                opacity = 0
            }
    }
}

extension View {
    package func flashHighlight(token: Int?, isHighlighted: Bool) -> some View {
        modifier(FlashHighlight(token: token, isHighlighted: isHighlighted))
    }
}

#if os(macOS)
    @MainActor
    enum Composition {
        static var isComposing: Bool {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        }
    }
#endif

#if DEBUG
    private struct DebugRenderModifier: ViewModifier {
        func body(content: Content) -> some View {
            if ProcessInfo.processInfo.environment["TRANSFORM_DEBUG_RENDER"] != nil {
                content.background(DebugRenderTint())
            } else {
                content
            }
        }
    }

    private struct DebugRenderTint: View {
        var body: some View {
            Color(hue: .random(in: 0 ... 1), saturation: 0.85, brightness: 1)
                .opacity(0.18)
                .allowsHitTesting(false)
        }
    }
#endif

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

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .padding(.horizontal, Dimensions.Layout.compact)
            .padding(.vertical, Dimensions.Layout.hairline)
            .background {
                RoundedRectangle.chip
                    .strokeBorder(Wash.active.opacity(isFocused ? 1 : 0), lineWidth: 2)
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
        container.foregroundColor = Wash.active
        container.inlinePresentationIntent = .stronglyEmphasized
    }
}

package enum StepperStep {
    package static func count(in range: ClosedRange<Int>) -> Int {
        powerOfTwo(notExceeding: span(of: range))
    }

    package static func duration(in range: ClosedRange<Int>) -> Int {
        ladder(notExceeding: span(of: range))
    }

    private static func span(of range: ClosedRange<Int>) -> Int {
        max(1, (range.upperBound - range.lowerBound) / 16)
    }

    private static func powerOfTwo(notExceeding value: Int) -> Int {
        var step = 1
        while step * 2 <= value {
            step *= 2
        }
        return step
    }

    private static func ladder(notExceeding value: Int) -> Int {
        var best = 1
        var magnitude = 1
        while magnitude <= value {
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
                TextField("", value: $value, format: format)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel(title)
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

@MemberwiseInit
package struct ListRowModel: Equatable {
    package var title: String
    package var caption: String?
    package var trailingValue: String?
}

package struct Row<Icon: View, Label: View, Caption: View, Trailing: View>: View {
    let alignment: VerticalAlignment
    let iconSpacing: CGFloat
    let captionSpacing: CGFloat
    let contentSpacing: CGFloat
    let expands: Bool
    let hoverHighlight: Bool
    let insets: EdgeInsets?
    @ContentBuilder var icon: Icon
    @ContentBuilder var label: Label
    @ContentBuilder var caption: Caption
    @ContentBuilder var trailing: Trailing

    package init(
        iconSpacing: CGFloat = Dimensions.Row.iconSpacing,
        captionSpacing: CGFloat = Dimensions.Row.captionSpacing,
        contentSpacing: CGFloat = 0,
        expands: Bool = true,
        hoverHighlight: Bool = false,
        padding insets: EdgeInsets? = nil,
        alignment: VerticalAlignment = .center,
        @ContentBuilder icon: () -> Icon = { EmptyView() },
        @ContentBuilder title: () -> Label,
        @ContentBuilder caption: () -> Caption = { EmptyView() },
        @ContentBuilder trailing: () -> Trailing = { EmptyView() },
    ) {
        self.iconSpacing = iconSpacing
        self.captionSpacing = captionSpacing
        self.contentSpacing = contentSpacing
        self.expands = expands
        self.hoverHighlight = hoverHighlight
        self.insets = insets
        self.alignment = alignment
        self.icon = icon()
        label = title()
        self.caption = caption()
        self.trailing = trailing()
    }

    package var body: some View {
        HStack(alignment: alignment, spacing: iconSpacing) {
            icon

            HStack(spacing: contentSpacing) {
                VStack(alignment: .leading, spacing: captionSpacing) {
                    label
                    caption
                }

                if expands {
                    Spacer(minLength: Dimensions.Layout.base)
                }

                trailing
            }
        }
        .modifier(OptionalRowPadding(insets: insets))
        .modifier(ListRowHover(isEnabled: hoverHighlight))
    }
}

package typealias ListRow<Icon: View, Title: View, Caption: View, Trailing: View> = Row<Icon, Title, Caption, Trailing>
package typealias ValueRow<Label: View, Caption: View, Trailing: View> = Row<EmptyView, Label, Caption, Trailing>
package typealias ActionRow<Leading: View, Trailing: View> = Row<EmptyView, Leading, EmptyView, Trailing>

extension Row where Icon == EmptyView {
    package init(
        captionSpacing: CGFloat = Dimensions.Row.captionSpacing,
        @ContentBuilder label: () -> Label,
        @ContentBuilder caption: () -> Caption = { EmptyView() },
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(
            iconSpacing: 0,
            captionSpacing: captionSpacing,
            contentSpacing: Dimensions.Layout.base,
            expands: true,
            alignment: .firstTextBaseline,
            title: label,
            caption: caption,
            trailing: trailing,
        )
    }
}

extension Row where Icon == EmptyView, Caption == EmptyView {
    package init(
        @ContentBuilder leading: () -> Label,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(label: leading, trailing: trailing)
    }
}

extension Row where Icon == EmptyView, Label == Text {
    package init(
        _ title: String,
        @ContentBuilder trailing: () -> Trailing,
    ) where Caption == EmptyView {
        self.init(label: { Text(title) }, trailing: trailing)
    }

    package init(
        _ title: String,
        @ContentBuilder caption: () -> Caption,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(label: { Text(title) }, caption: caption, trailing: trailing)
    }
}

extension Row where Icon == EmptyView, Label == Text, Caption == EmptyView {
    package init(
        _ label: Text,
        @ContentBuilder trailing: () -> Trailing,
    ) {
        self.init(label: { label }, trailing: trailing)
    }
}

extension Row where Icon == EmptyView, Caption == EmptyView, Trailing == Text {
    package init(note: String, @ContentBuilder leading: () -> Label) {
        self.init(leading: leading) { Text(note).rowNote() }
    }
}

extension Text {
    package func rowNote() -> Text {
        font(.caption).foregroundStyle(.secondary)
    }
}

private struct OptionalRowPadding: ViewModifier {
    let insets: EdgeInsets?

    func body(content: Content) -> some View {
        if let insets {
            content.padding(insets)
        } else {
            content
        }
    }
}

private struct ListRowHover: ViewModifier {
    let isEnabled: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .animatableHighlight(
                isActive: isEnabled && isHovering,
                color: Wash.hover,
                opacity: Wash.opacity,
                shape: RoundedRectangle.chip,
            )
            .animation(Motion.highlight.respectingReduceMotion, value: isHovering)
            .onHover { hovering in
                guard isEnabled else { return }

                isHovering = hovering
            }
    }
}
