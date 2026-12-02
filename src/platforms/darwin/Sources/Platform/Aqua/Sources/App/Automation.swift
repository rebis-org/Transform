public import Foundation
import Backend

public enum AutomationOutcome: Sendable {
    case completed([URL])
    case blocked
    case failed(String)
}

enum AutomationStep {
    case completed(URL)
    case blocked
    case failed(String)
}

@MainActor
final class AutomationDeclaration {
    private var answer: TaskID??
    private var waiter: CheckedContinuation<TaskID?, Never>?

    func declare(_ id: TaskID) {
        settle(id)
    }

    func block() {
        settle(nil)
    }

    func waitForTask() async -> TaskID? {
        if let answer { return answer }

        return await withCheckedContinuation { continuation in
            if let answer {
                continuation.resume(returning: answer)
                return
            }
            waiter = continuation
        }
    }

    private func settle(_ id: TaskID?) {
        guard answer == nil else { return }

        answer = .some(id)
        waiter?.resume(returning: id)
        waiter = nil
    }
}
