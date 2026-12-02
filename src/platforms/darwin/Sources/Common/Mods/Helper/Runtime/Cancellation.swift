import Foundation
import Macros
import ModsABI
import Synchronization
@_spi(Fuzzing) import WasmKit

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

extension ModsCancellation {
    func cancel(frame payload: [UInt8]) {
        guard let tree = ModsCodec.parse(payload), let frame = ModsCancel(tree) else { return }

        cancel(frame.id)
    }
}

@MemberwiseInit(access: "fileprivate")
private final class WasmCallWatchdog: Sendable {
    private struct State: Sendable {
        var started = false
        var cancelled = false
        var interrupted = false
        var fired = false
    }

    private let state: Mutex<State> = Mutex(State())
    private let condition: NSCondition = .init()
    private let ticker: EpochTicker
    private let deadline: TimeInterval

    func cancel() {
        state.withLock { $0.cancelled = true }
        signal()
    }

    var didFire: Bool {
        state.withLock { $0.fired }
    }

    func interrupt() {
        state.withLock { $0.interrupted = true }
        signal()
    }

    func start() {
        let first = state.withLock { state -> Bool in
            guard !state.started else { return false }

            state.started = true
            return true
        }
        guard first else { return }

        let thread = Thread { [self] in waitAndFire() }
        thread.name = "mods.wasm.watchdog"
        thread.start()
    }

    private func fire() {
        let fire = state.withLock { state -> Bool in
            guard !state.cancelled else { return false }

            state.fired = true
            return true
        }
        if fire {
            ticker.increment()
        }
    }

    private func signal() {
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }

    private func waitAndFire() {
        condition.lock()
        while !state.withLock({ $0.cancelled || $0.interrupted }) {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if deadline.isInfinite {
                condition.wait()
                continue
            }
            guard remaining > 0 else { break }

            if !condition.wait(until: Date(timeIntervalSinceNow: remaining)) { break }
        }
        let cancelled = state.withLock { $0.cancelled }
        condition.unlock()
        if cancelled { return }

        fire()
    }
}

final class WasmCallGate {
    private let store: Store
    private let call: ModsCall
    private let watchdog: WasmCallWatchdog
    private let observation: UInt64
    private var started = false

    init(store: Store, call: ModsCall) {
        self.store = store
        self.call = call
        let watchdog = WasmCallWatchdog(ticker: store.engine.epochTicker, deadline: call.deadline)
        self.watchdog = watchdog
        let (token, tripped) = call.observe { [watchdog] in watchdog.interrupt() }
        observation = token
        if tripped { watchdog.interrupt() }
    }

    deinit {
        call.unobserve(observation)
        watchdog.cancel()
    }

    func run<T>(_ body: () throws -> T) throws -> T {
        if call.isTripped || watchdog.didFire { throw WasmFault.deadline }
        if !started {
            started = true
            watchdog.start()
        }
        store.setEpochDeadline(ticksBeyondCurrent: 1)
        if call.isTripped || watchdog.didFire { throw WasmFault.deadline }
        do {
            let value = try body()
            if call.isTripped || watchdog.didFire { throw WasmFault.deadline }
            return value
        } catch {
            if call.isTripped || watchdog.didFire { throw WasmFault.deadline }
            throw error
        }
    }
}
