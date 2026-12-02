import AppKit
import Backend
import Foundation
import Macros

enum HandoffError: Error, DescribedError, ErrorChain {
    case handOffFailed
}

@Client
struct Handoff: Sendable {
    var open: @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var discard: @MainActor @Sendable (URL) -> Void = Transport.discardRequest(for:)
    var logFailure: @MainActor @Sendable (ActionRequest, any Error, LogCategory) -> Void = { action, error, category in
        Logs.emit(
            "ipc.handoff.failed",
            category: category,
            level: .error,
            message: failure("hand off action \(action.rawValue)"),
            fields: ["action": .text(action.rawValue)],
            error: error,
        )
        Transport.recordHandoffFailure(error)
    }

    @MainActor
    func perform(_ request: ActionExtensionRequest, category: LogCategory) -> Bool {
        do {
            let url = try Transport.launchURL(for: request)
            guard open(url) else {
                discard(url)
                throw HandoffError.handOffFailed
            }

            return true
        } catch {
            logFailure(request.action, error, category)
            return false
        }
    }
}
