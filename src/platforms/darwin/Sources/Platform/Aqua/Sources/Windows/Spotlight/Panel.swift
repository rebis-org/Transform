import AppKit
import Shared
import Substrate

@MainActor
final class AquaSpotlightPanel: NSPanel {
    var isActivatingResult = false
    var onDismiss: (() -> Void)?
    var onScopeKey: ((SpotlightScope?) -> Bool)?

    override var canBecomeKey: Bool {
        true
    }

    override func resignKey() {
        FireAndForget.onMain { [weak self] in
            guard let self, isVisible, !isKeyWindow else { return }

            orderOut(nil)
        }
    }

    override func cancelOperation(_: Any?) {
        orderOut(nil)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onScopeKey?(Self.scope(for: event)) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func orderOut(_ sender: Any?) {
        let wasVisible = isVisible
        super.orderOut(sender)
        if wasVisible, !isActivatingResult {
            onDismiss?()
        }
    }

    private static func scope(for event: NSEvent) -> SpotlightScope? {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control,
              let character = event.charactersIgnoringModifiers?.first,
              let digit = character.wholeNumberValue,
              digit >= 1, digit <= SpotlightScope.allCases.count
        else {
            return nil
        }

        return SpotlightScope(rawValue: digit - 1)
    }
}
