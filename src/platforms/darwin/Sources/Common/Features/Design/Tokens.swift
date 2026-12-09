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

    public static func tag(_ name: String?) -> Color? {
        switch Tag(rawValue: name ?? "") {
        case .red:
            destructive

        case .orange:
            warning

        case .green:
            success

        case .blue:
            .accentColor

        case .purple:
            purple

        case nil:
            nil
        }
    }

    private enum Tag: String {
        case red = "red"
        case orange = "orange"
        case green = "green"
        case blue = "blue"
        case purple = "purple"
    }
}

public enum Wash {
    public static let opacity: CGFloat = 0.10
    public static let emphasis: CGFloat = 0.22
    public static let hover: Color = .primary
    public static let active: Color = .accentColor
}

public enum Motion {
    public static var highlightDuration: CGFloat {
        DesignMetrics.current.motionHighlightDuration
    }

    public static var standardDuration: CGFloat {
        DesignMetrics.current.motionStandardDuration
    }

    public static var presentDuration: CGFloat {
        DesignMetrics.current.motionPresentDuration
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

    public static var pressScale: CGFloat {
        DesignMetrics.current.motionPressScale
    }

    public static var pressDuration: CGFloat {
        DesignMetrics.current.motionPressDuration
    }

    public static var press: Animation {
        .spring(duration: pressDuration, bounce: 0.05)
    }

    public static var modalShadowRadius: CGFloat {
        DesignMetrics.current.motionModalShadowRadius
    }

    public static var modalShadowOpacity: CGFloat {
        DesignMetrics.current.motionModalShadowOpacity
    }

    public static func stagger(index: Int, step: CGFloat = 0.04, cap: CGFloat = 0.4) -> Animation {
        .smooth(duration: standardDuration).delay(min(CGFloat(index) * step, cap))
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

    @ContentBuilder
    public func symbolEffectBounceIfAllowed(value: some Equatable) -> some View {
        if AccessibilitySettings.reducesMotion {
            self
        } else {
            symbolEffect(.bounce, value: value)
        }
    }

    @ContentBuilder
    public func symbolEffectAppearIfAllowed(isActive: Bool) -> some View {
        if AccessibilitySettings.reducesMotion {
            self
        } else {
            symbolEffect(.appear, isActive: isActive)
        }
    }

    @ContentBuilder
    public func symbolEffectWiggleIfAllowed(value: some Equatable) -> some View {
        if #available(macOS 15.0, iOS 18.0, *), !AccessibilitySettings.reducesMotion {
            symbolEffect(.wiggle, value: value)
        } else {
            self
        }
    }

    @ContentBuilder
    public func symbolReplaceTransitionIfAllowed() -> some View {
        if #available(macOS 15.0, iOS 18.0, *), !AccessibilitySettings.reducesMotion {
            contentTransition(.symbolEffect(.replace.magic(fallback: .replace)))
        } else if !AccessibilitySettings.reducesMotion {
            contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }

    @ContentBuilder
    public func numericTextTransitionIfAllowed() -> some View {
        if AccessibilitySettings.reducesMotion {
            self
        } else {
            contentTransition(.numericText())
        }
    }
}
