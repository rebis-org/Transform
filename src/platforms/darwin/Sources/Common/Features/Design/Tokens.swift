public import SwiftUI
import Backend
import Shared

#if canImport(AppKit)
    import AppKit

    private typealias SystemColor = NSColor
#elseif canImport(UIKit)
    import UIKit

    private typealias SystemColor = UIColor
#endif

extension Color {
    fileprivate init(system color: SystemColor) {
        #if canImport(AppKit)
            self.init(nsColor: color)
        #else
            self.init(uiColor: color)
        #endif
    }
}

public enum Palette {
    public static let destructive = Color(system: .systemRed)
    public static let success = Color(system: .systemGreen)
    public static let warning = Color(system: .systemOrange)
    public static let purple = Color(system: .systemPurple)

    private static let tagColors: [String: Color] = [
        "red": destructive,
        "orange": warning,
        "green": success,
        "blue": Wash.active,
        "purple": purple,
    ]

    public static func tag(_ name: String?) -> Color? {
        guard let name else { return nil }

        return tagColors[name]
    }
}

public enum Wash {
    public static let opacity: CGFloat = 0.10
    public static let emphasis: CGFloat = 0.22
    public static let hover: Color = .primary
    public static let active: Color = .accentColor
}

extension RoundedRectangle {
    static var chip: RoundedRectangle {
        RoundedRectangle(cornerRadius: Dimensions.Radius.chip, style: .continuous)
    }

    static var card: RoundedRectangle {
        RoundedRectangle(cornerRadius: Dimensions.Radius.card, style: .continuous)
    }
}

public enum Motion {
    public static var highlightDuration: CGFloat {
        tunable(\.motionHighlightDuration)
    }

    public static var standardDuration: CGFloat {
        tunable(\.motionStandardDuration)
    }

    public static var presentDuration: CGFloat {
        tunable(\.motionPresentDuration)
    }

    public static var pressScale: CGFloat {
        tunable(\.motionPressScale)
    }

    public static var pressDuration: CGFloat {
        tunable(\.motionPressDuration)
    }

    public static var modalShadowRadius: CGFloat {
        tunable(\.motionModalShadowRadius)
    }

    public static var modalShadowOpacity: CGFloat {
        tunable(\.motionModalShadowOpacity)
    }

    public static var bounceSpring: Animation {
        .spring(duration: presentDuration, bounce: 0.18)
    }

    public static var standard: Animation {
        .smooth(duration: standardDuration)
    }

    public static var highlight: Animation {
        .smooth(duration: highlightDuration)
    }

    public static var present: Animation {
        bounceSpring
    }

    public static var press: Animation {
        .spring(duration: pressDuration, bounce: 0.05)
    }

    public static func stagger(index: Int, step: CGFloat = 0.04, cap: CGFloat = 0.4) -> Animation {
        .smooth(duration: standardDuration).delay(min(CGFloat(index) * step, cap))
    }

    private static func tunable(_ keyPath: KeyPath<TunablePreferences, Double>) -> CGFloat {
        CGFloat(DesignMetrics.current[keyPath: keyPath])
    }
}

@MainActor
extension Animation {
    public var respectingReduceMotion: Animation? {
        if AccessibilitySettings.reducesMotion { nil } else { self }
    }
}

extension UnitLength {
    public static let points = UnitLength(
        symbol: #localized("settings.unit.points"),
        converter: UnitConverterLinear(coefficient: 25.4 / 72_000),
    )
}

public func measurementInPoints(_ value: Double) -> Text {
    Text(
        Measurement(value: value, unit: UnitLength.points)
            .formatted(
                .measurement(
                    width: .abbreviated,
                    usage: .asProvided,
                    numberFormatStyle: .number.precision(.fractionLength(0 ... 2)),
                )
                .locale(Formatting.presentationLocale),
            ),
    )
}

extension EnvironmentValues {
    @Entry public var hiddenItemDimmingOpacity: Double = 0.7
}

extension View {
    package func animatableHighlight(
        isActive: Bool,
        color: Color,
        opacity: CGFloat,
        shape: some Shape,
    ) -> some View {
        background(
            color.opacity(isActive ? opacity : 0),
            in: shape,
        )
    }

    public func hiddenDimmed(_ isHidden: Bool, opacity: Double) -> some View {
        self.opacity(isHidden ? opacity : 1.0)
    }

    package func captionText() -> some View {
        font(.caption).foregroundStyle(.secondary)
    }

    public func symbolEffectBounceIfAllowed(value: some Equatable) -> some View {
        motionGated { $0.symbolEffect(.bounce, value: value) }
    }

    public func symbolEffectAppearIfAllowed(isActive: Bool) -> some View {
        motionGated { $0.symbolEffect(.appear, isActive: isActive) }
    }

    public func symbolEffectWiggleIfAllowed(value: some Equatable) -> some View {
        motionGated { view in
            if #available(macOS 15.0, iOS 18.0, *) {
                view.symbolEffect(.wiggle, value: value)
            } else {
                view
            }
        }
    }

    public func symbolReplaceTransitionIfAllowed() -> some View {
        motionGated { view in
            if #available(macOS 15.0, iOS 18.0, *) {
                view.contentTransition(.symbolEffect(.replace.magic(fallback: .replace)))
            } else {
                view.contentTransition(.symbolEffect(.replace))
            }
        }
    }

    public func numericTextTransitionIfAllowed() -> some View {
        motionGated { $0.contentTransition(.numericText()) }
    }

    @ContentBuilder
    private func motionGated(@ContentBuilder _ effect: (Self) -> some View) -> some View {
        if AccessibilitySettings.reducesMotion {
            self
        } else {
            effect(self)
        }
    }
}
