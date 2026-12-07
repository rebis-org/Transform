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
            if preference == .reducesMotion { return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
            if preference == .increasesContrast { return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
            if preference == .reducesTransparency { return NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
            if preference == .differentiatesWithoutColor { return NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor }
            return false
        #else

            if preference == .reducesMotion { return unsafe UIAccessibility.isReduceMotionEnabled }
            if preference == .increasesContrast { return unsafe UIAccessibility.isDarkerSystemColorsEnabled }
            if preference == .reducesTransparency { return unsafe UIAccessibility.isReduceTransparencyEnabled }
            if preference == .differentiatesWithoutColor { return unsafe UIAccessibility.shouldDifferentiateWithoutColor }
            return false
        #endif
    }
}
