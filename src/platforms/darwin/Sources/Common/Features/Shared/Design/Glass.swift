public import SwiftUI
import Macros

#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

public enum GlassWeight {
    case regular
    case thin

    fileprivate var material: Material {
        switch self {
        case .regular:
            .regularMaterial

        case .thin:
            .ultraThinMaterial
        }
    }

    @available(anyAppleOS 26.0, *)
    fileprivate var effect: Glass {
        switch self {
        case .regular:
            .regular

        case .thin:
            .clear
        }
    }
}

@MemberwiseInit
public struct GlassSurface<S: Shape>: ViewModifier {
    public enum Backing {
        case weight(GlassWeight)
        case fill(Color)
    }

    let shape: S
    let backing: Backing

    public func body(content: Content) -> some View {
        let isOpaque = AccessibilitySettings.reducesTransparency
        if #available(anyAppleOS 26.0, *), !isOpaque {
            content.glassEffect(glass, in: shape)
        } else {
            content.background(surface(opaque: isOpaque), in: shape)
        }
    }

    private func surface(opaque: Bool) -> AnyShapeStyle {
        switch backing {
        case let .weight(weight):
            if opaque {
                AnyShapeStyle(.background)
            } else {
                AnyShapeStyle(weight.material)
            }

        case let .fill(fill):
            AnyShapeStyle(fill)
        }
    }

    @available(anyAppleOS 26.0, *)
    private var glass: Glass {
        switch backing {
        case let .weight(weight):
            weight.effect

        case .fill:
            .regular
        }
    }
}

extension View {
    public func glassSurface(in shape: some Shape, weight: GlassWeight = .regular) -> some View {
        modifier(GlassSurface(shape: shape, backing: .weight(weight)))
    }

    public func glassSurface(in shape: some Shape, fill: Color) -> some View {
        modifier(GlassSurface(shape: shape, backing: .fill(fill)))
    }
}

public struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    public init(spacing: CGFloat, @ContentBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(anyAppleOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

#if canImport(AppKit)

    public final class GlassBackdropView: NSView {
        public init(weight: GlassWeight = .regular, cornerRadius: CGFloat) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            install(weight: weight, cornerRadius: cornerRadius)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func install(weight: GlassWeight, cornerRadius: CGFloat) {
            if AccessibilitySettings.reducesTransparency {
                let fill = NSView()
                fill.wantsLayer = true
                fill.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                addPinned(fill)
                return
            }
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = weight.glassStyle
                glass.cornerRadius = cornerRadius
                if #available(macOS 27.0, *) {
                    glass.effectIsInteractive = true
                }
                addPinned(glass)
            } else {
                let material = NSVisualEffectView()
                material.material = weight.appKitMaterial
                material.blendingMode = .behindWindow
                material.state = .active
                addPinned(material)
            }
            addPinned(GlassScrimView())
        }

        private func addPinned(_ view: NSView) {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    extension GlassWeight {
        @available(macOS 26.0, *)
        fileprivate var glassStyle: NSGlassEffectView.Style {
            switch self {
            case .regular:
                .regular

            case .thin:
                .clear
            }
        }

        fileprivate var appKitMaterial: NSVisualEffectView.Material {
            switch self {
            case .regular:
                .popover

            case .thin:
                .menu
            }
        }
    }

    private final class GlassScrimView: NSView {
        private static let dark: CGFloat = 0.40
        private static let light: CGFloat = 0.55

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var wantsUpdateLayer: Bool {
            true
        }

        override func updateLayer() {
            guard let layer else { return }

            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer.backgroundColor = (dark ? NSColor.black : NSColor.white)
                .withAlphaComponent(dark ? Self.dark : Self.light)
                .cgColor
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }
    }
#endif
