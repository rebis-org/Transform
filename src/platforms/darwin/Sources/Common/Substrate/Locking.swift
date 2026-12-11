public import Foundation
import os
import Synchronization

public struct Locked<Value: Sendable>: Sendable {
    private let box: any LockBox<Value>

    public init(_ value: Value) {
        if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, macCatalyst 18, *) {
            box = MutexBox(value)
            return
        }
        box = UnfairLockBox(value)
    }

    public func withLock<R: Sendable>(_ body: @Sendable (inout Value) throws -> R) rethrows -> R {
        try box.withLock(body)
    }
}

extension Locked {
    public func cached<K: Hashable, V: Sendable>(
        _ key: K, make: @Sendable (K) -> V,
    ) -> V where Value == [K: V] {
        withLock { cache in
            if let value = cache[key] {
                return value
            }
            let value = make(key)
            cache[key] = value
            return value
        }
    }
}

private protocol LockBox<Value>: Sendable {
    associatedtype Value: Sendable
    func withLock<R: Sendable>(_ body: @Sendable (inout Value) throws -> R) rethrows -> R
}

private final class UnfairLockBox<Value: Sendable>: LockBox {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ value: Value) {
        lock = OSAllocatedUnfairLock(initialState: value)
    }

    func withLock<R: Sendable>(_ body: @Sendable (inout Value) throws -> R) rethrows -> R {
        try lock.withLock(body)
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, macCatalyst 18, *)
private final class MutexBox<Value: Sendable>: LockBox {
    private let mutex: Mutex<Value>

    init(_ value: Value) {
        mutex = Mutex(value)
    }

    func withLock<R: Sendable>(_ body: @Sendable (inout Value) throws -> R) rethrows -> R {
        try mutex.withLock { state in
            try body(&state)
        }
    }
}

public final class AsyncMutex: Sendable {
    private struct State: Sendable {
        var isLocked = false
        var parked: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Locked(State())

    public init() {}

    public func withLock<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await work()
    }

    private func acquire() async {
        let free = state.withLock { state -> Bool in
            if state.isLocked { return false }
            state.isLocked = true
            return true
        }
        if free { return }

        await withCheckedContinuation { continuation in
            let acquired = state.withLock { state -> Bool in
                if state.isLocked {
                    state.parked.append(continuation)
                    return false
                }
                state.isLocked = true
                return true
            }
            if acquired { continuation.resume() }
        }
    }

    private func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard let first = state.parked.first else {
                state.isLocked = false
                return nil
            }

            state.parked.removeFirst()
            return first
        }
        next?.resume()
    }
}

public final class BlockingGate: Sendable {
    private let condition = NSCondition()
    private let count: Locked<Int>

    public init(count: Int = 0) {
        self.count = Locked(max(0, count))
    }

    public func signal() {
        count.withLock { $0 += 1 }
        condition.lock()
        condition.signal()
        condition.unlock()
    }

    public func wait() {
        condition.lock()
        defer { condition.unlock() }
        while count.withLock({ $0 == 0 }) {
            condition.wait()
        }
        count.withLock { $0 -= 1 }
    }

    @discardableResult
    public func wait(until limit: Date) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while count.withLock({ $0 == 0 }) {
            guard condition.wait(until: limit) else { return false }
        }
        count.withLock { $0 -= 1 }
        return true
    }
}
