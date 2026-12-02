import AppKit
import Backend
import Shared
import Substrate

@MainActor
final class AlertQueue {
    private struct Pending {
        let error: OperationError
        let dismiss: @MainActor () -> Void
    }

    private var pending: [Pending] = []
    private var isPresenting = false

    func present(_ error: OperationError, dismiss: @MainActor @escaping () -> Void = {}) {
        pending.append(Pending(error: error, dismiss: dismiss))
        presentNext()
    }

    func presentLater(_ error: OperationError) {
        FireAndForget.onMain { [weak self] in
            self?.present(error)
        }
    }

    private func presentNext() {
        guard !isPresenting, let next = pending.first else { return }

        isPresenting = true
        guard NSAlert.present(next.error, onDismiss: { [weak self] in
            self?.isPresenting = false
            self?.presentNext()
        }) else {
            isPresenting = false
            return
        }

        pending.removeFirst()
        next.dismiss()
    }
}

@MainActor
extension NSAlert {
    static func present(
        _ error: OperationError,
        onDismiss: @MainActor @escaping () -> Void,
    ) -> Bool {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible)
        else { return false }

        let alert = NSAlert()
        alert.messageText = error.title
        alert.informativeText = error.message
        alert.alertStyle = .warning
        alert.addButton(withTitle: #localized("menu.ok"))
        alert.beginSheetModal(for: window) { _ in onDismiss() }
        return true
    }
}
