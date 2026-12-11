#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

@MainActor
public enum AccessibilitySettings {
    private enum DisplayPreference: Sendable {
        case reducesMotion
        case increasesContrast
        case reducesTransparency
        case differentiatesWithoutColor
    }

    public static var reducesMotion: Bool {
        enabled(.reducesMotion)
    }

    public static var increasesContrast: Bool {
        enabled(.increasesContrast)
    }

    public static var reducesTransparency: Bool {
        enabled(.reducesTransparency)
    }

    public static var differentiatesWithoutColor: Bool {
        enabled(.differentiatesWithoutColor)
    }

    private static func enabled(_ preference: DisplayPreference) -> Bool {
        #if canImport(AppKit)
            switch preference {
            case .reducesMotion:
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

            case .increasesContrast:
                NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

            case .reducesTransparency:
                NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

            case .differentiatesWithoutColor:
                NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
            }
        #else
            switch preference {
            case .reducesMotion:
                unsafe UIAccessibility.isReduceMotionEnabled

            case .increasesContrast:
                unsafe UIAccessibility.isDarkerSystemColorsEnabled

            case .reducesTransparency:
                unsafe UIAccessibility.isReduceTransparencyEnabled

            case .differentiatesWithoutColor:
                unsafe UIAccessibility.shouldDifferentiateWithoutColor
            }
        #endif
    }
}
