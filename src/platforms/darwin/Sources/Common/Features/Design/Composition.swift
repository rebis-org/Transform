public import SwiftUI

#if canImport(AppKit)
    import AppKit
#endif

extension View {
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

#if os(macOS)
    @MainActor
    enum Composition {
        static var isComposing: Bool {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        }
    }
#endif
