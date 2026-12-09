import Foundation
import Macros
import ModsABI
import Synchronization
@_spi(Fuzzing) import WasmKit

enum WasmFault: Error {
    case deadline
    case terminated
    case allocation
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
