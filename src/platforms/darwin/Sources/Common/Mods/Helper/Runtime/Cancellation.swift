import Synchronization

package final class ModsCancellation: Sendable {
    private struct State: Sendable {
        var active: [Int: ModsCall] = [:]
        var early: [Int] = []
        var lastAccepted = -1
    }

    private static let earlyLimit = 64

    private let state = Mutex(State())

    package func begin(_ id: Int, deadline: Double = .infinity) -> ModsCall? {
        let call = ModsCall(id: id, deadline: deadline)
        var accepted = false
        state.withLock { state in
            guard id > state.lastAccepted else { return }

            accepted = true
            let early = state.early.contains(id)
            state.lastAccepted = id
            state.early.removeAll { $0 <= id }
            state.active[id] = call
            if early { _ = call.stop() }
        }
        return accepted ? call : nil
    }

    package func cancel(_ id: Int) {
        let observers = state.withLock { state -> [@Sendable () -> Void]? in
            if let call = state.active[id] {
                return call.stop()
            }
            guard id > state.lastAccepted, !state.early.contains(id) else { return nil }

            state.early.append(id)
            if state.early.count > Self.earlyLimit {
                state.early.removeFirst()
            }
            return nil
        }
        for observer in observers ?? [] {
            observer()
        }
    }

    package func finish(_ call: ModsCall) -> Bool {
        state.withLock { state in
            let stopped = call.takeStopped()
            if state.active[call.id] === call {
                state.active.removeValue(forKey: call.id)
            }
            return stopped
        }
    }
}
