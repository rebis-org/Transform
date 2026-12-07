public import Backend
import Foundation
import Macros
import Substrate

public final class PauseGate: Sendable {
    private let state = Locked(false)

    private let wakeup = NSCondition()

    public init() {}

    public func pause() {
        state.withLock { $0 = true }
    }

    public func resume() {
        state.withLock { $0 = false }
        wakeup.lock()
        wakeup.broadcast()
        wakeup.unlock()
    }

    @discardableResult
    public func waitWhilePaused(isCancelled: @Sendable () -> Bool) -> Bool {
        guard !isCancelled() else { return false }

        wakeup.lock()

        while state.withLock({ $0 }) {
            wakeup.wait()
        }
        wakeup.unlock()
        return !isCancelled()
    }
}

private final class PauseGateRegistry: Sendable {
    private let gates = Locked<[TaskID: PauseGate]>([:])

    func makeGate(for id: TaskID) -> PauseGate {
        let gate = PauseGate()
        gates.withLock { $0[id] = gate }
        return gate
    }

    func gate(for id: TaskID) -> PauseGate? {
        gates.withLock { $0[id] }
    }

    func discard(_ id: TaskID) {
        gates.withLock { $0[id] = nil }
    }
}

private let livePauseGateRegistry = PauseGateRegistry()

@Client
public struct PauseGateClient: Sendable {
    public var makeGate: @Sendable (_ id: TaskID) -> PauseGate = { _ in PauseGate() }
    public var pause: @Sendable (_ id: TaskID) async -> Void
    public var resume: @Sendable (_ id: TaskID) async -> Void

    public var discard: @Sendable (_ id: TaskID) async -> Void
}

extension PauseGateClient {
    public static let liveValue = PauseGateClient(
        makeGate: { livePauseGateRegistry.makeGate(for: $0) },
        pause: { livePauseGateRegistry.gate(for: $0)?.pause() },
        resume: { livePauseGateRegistry.gate(for: $0)?.resume() },
        discard: { livePauseGateRegistry.discard($0) },
    )
}
