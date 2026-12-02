import Macros
import Observation

@MemberwiseInit(access: "fileprivate")
public final class ModelObservation: Sendable {
    private let task: Task<Void, Never>

    public func cancel() {
        task.cancel()
    }

    deinit {
        task.cancel()
    }
}

@MainActor
public func observeModel(_ apply: @escaping @MainActor () -> Void) -> ModelObservation {
    if #available(anyAppleOS 26.0, *) {
        observeModelTransactions(apply)
    } else {
        observeModelTracking(apply)
    }
}

@available(anyAppleOS 26.0, *)
private func observeModelTransactions(_ apply: @escaping @MainActor () -> Void) -> ModelObservation {
    ModelObservation(task: Task { @MainActor in
        for await _ in Observations(apply) {}
    })
}

@MainActor
private func observeModelTracking(_ apply: @escaping @MainActor () -> Void) -> ModelObservation {
    ModelObservation(task: Task { @MainActor in
        while !Task.isCancelled {
            let gate = ContinuationGate()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if gate.install(continuation) {
                        withObservationTracking {
                            apply()
                        } onChange: {
                            gate.resume()
                        }
                    } else {
                        continuation.resume()
                    }
                }
            } onCancel: {
                gate.resume()
            }
        }
    })
}

private final class ContinuationGate: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<Void, Never>?
        var released = false
    }

    private let state = Locked(State())

    func install(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        state.withLock { state in
            guard !state.released else { return false }

            state.continuation = continuation
            return true
        }
    }

    func resume() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.released else { return nil }

            state.released = true
            let waiting = state.continuation
            state.continuation = nil
            return waiting
        }
        waiting?.resume()
    }
}

@MemberwiseInit
public struct TransitionTable<Phase: Hashable & Sendable, Event: Hashable & Sendable>: Sendable {
    private let lookup: @Sendable (Phase, Event) -> Phase?
    private var report: @Sendable (String) -> Void = Violation.defaultReport

    public func next(for phase: Phase, event: Event) -> Phase? {
        lookup(phase, event)
    }

    public func require(for phase: Phase, event: Event) -> Phase {
        if let next = lookup(phase, event) {
            return next
        }
        report("Undefined transition: \(phase) × \(event)")
        return phase
    }
}

public enum Violation {
    public typealias Report = @Sendable (String) -> Void

    public static let defaultReport: Report = { message in
        #if DEBUG
            fatalError(message)
        #else
            Log.shared.emit(
                "contract.violation",
                category: .contract,
                level: .error,
                message: "Contract violation: \(message)",
            )
        #endif
    }
}
