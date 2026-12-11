import AppKit
import Backend
import Shared
import Substrate

@MainActor
final class AlertQueue {
    private var pending: [OperationError] = []
    private var isPresenting = false

    func present(_ error: OperationError, dismiss: @MainActor () -> Void = {}) {
        if isPresenting {
            pending.append(error)
            dismiss()
            return
        }

        isPresenting = true
        NSAlert.present(error)
        dismiss()
        isPresenting = false
        drain()
    }

    func presentLater(_ error: OperationError) {
        FireAndForget.onMain { [weak self] in
            self?.present(error)
        }
    }

    private func drain() {
        guard !pending.isEmpty else { return }

        let next = pending.removeFirst()
        FireAndForget.onMain { [weak self] in
            self?.present(next)
        }
    }
}

@MainActor
extension NSAlert {
    static func present(_ error: OperationError) {
        let alert = NSAlert()
        alert.messageText = error.title
        alert.informativeText = error.message
        alert.alertStyle = .warning
        alert.addButton(withTitle: #localized("menu.ok"))
        _ = alert.runModal()
    }
}
