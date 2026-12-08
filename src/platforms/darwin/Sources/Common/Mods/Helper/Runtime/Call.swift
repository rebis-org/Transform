import Macros
import Synchronization

@MemberwiseInit(access: "package")
package final class ModsCall: Sendable {
    private struct State: Sendable {
        var tripped = false
        var stopped = false
        var observers: [UInt64: @Sendable () -> Void] = [:]
        var nextObserver: UInt64 = 1
    }

    package let id: Int
    package let deadline: Double
    private let state: Mutex<State> = Mutex(State())

    package var isTripped: Bool {
        state.withLock { $0.tripped }
    }

    package func observe(_ observer: @escaping @Sendable () -> Void) -> (id: UInt64, tripped: Bool) {
        state.withLock { state in
            let id = state.nextObserver
            state.nextObserver += 1
            state.observers[id] = observer
            return (id, state.tripped)
        }
    }

    package func takeStopped() -> Bool {
        state.withLock { state in
            guard state.stopped else { return false }

            state.stopped = false
            return true
        }
    }

    package func unobserve(_ id: UInt64) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }

    package func stop() -> [@Sendable () -> Void] {
        state.withLock { state in
            guard !state.stopped else { return [] }

            state.stopped = true
            state.tripped = true
            return Array(state.observers.values)
        }
    }
}
