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

public final class TaskRegistry<Key: Hashable & Sendable>: Sendable {
    private struct Entry {
        let token: UInt64
        let task: Task<Void, Never>
    }

    private let tasks = Locked<[Key: Entry]>([:])
    private let tokens = Locked(UInt64(0))

    public init() {}

    public func spawn(
        _ key: Key,
        priority: TaskPriority = .utility,
        work: @escaping @Sendable () async -> Void,
    ) {
        enqueue(key, priority: priority, chainingAfterPrevious: false, work: work)
    }

    public func spawnOrdered(
        _ key: Key,
        priority: TaskPriority = .utility,
        work: @escaping @Sendable () async -> Void,
    ) {
        enqueue(key, priority: priority, chainingAfterPrevious: true, work: work)
    }

    public func cancel(_ key: Key) {
        tasks.withLock { $0.removeValue(forKey: key) }?.task.cancel()
    }

    public func contains(_ key: Key) -> Bool {
        tasks.withLock { $0[key] != nil }
    }

    public func worker(_ key: Key) -> Task<Void, Never>? {
        tasks.withLock { $0[key]?.task }
    }

    func cancelAll() {
        let running = tasks.withLock { tasks -> [Task<Void, Never>] in
            let values = tasks.values.map(\.task)
            tasks.removeAll()
            return values
        }
        for task in running {
            task.cancel()
        }
    }

    private func enqueue(
        _ key: Key,
        priority: TaskPriority,
        chainingAfterPrevious: Bool,
        work: @escaping @Sendable () async -> Void,
    ) {
        let token = tokens.withLock { current -> UInt64 in
            current &+= 1
            return current
        }
        tasks.withLock { tasks in
            let previous = tasks[key]?.task
            if !chainingAfterPrevious { previous?.cancel() }
            let task = Task.detached(priority: priority) { [weak self] in
                if chainingAfterPrevious {
                    _ = await previous?.value
                }
                await work()
                self?.remove(key, token: token)
            }
            tasks[key] = Entry(token: token, task: task)
        }
    }

    private func remove(_ key: Key, token: UInt64) {
        tasks.withLock { tasks in
            if tasks[key]?.token == token {
                tasks.removeValue(forKey: key)
            }
        }
    }

    deinit {
        cancelAll()
    }
}

public enum FireAndForget {
    public static func run(
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable () async -> Void,
    ) {
        _ = OwnedTask.run(priority: priority, work)
    }

    public static func onMain(_ work: @escaping @MainActor @Sendable () async -> Void) {
        onMain(priority: .utility, work)
    }

    public static func onMain(
        priority: TaskPriority,
        _ work: @escaping @MainActor @Sendable () async -> Void,
    ) {
        Task.detached(priority: priority) {
            await work()
        }
    }
}

public enum OwnedTask {
    @discardableResult
    public static func start<T: Sendable>(
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable () async throws -> T,
    ) -> Task<T, any Error> {
        Task.detached(priority: priority) {
            try await work()
        }
    }

    @discardableResult
    public static func run(
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable () async -> Void,
    ) -> Task<Void, Never> {
        Task.detached(priority: priority) {
            await work()
        }
    }

    public static func value<T: Sendable>(
        priority: TaskPriority = .utility,
        _ work: @escaping @Sendable () async -> T,
    ) async -> T {
        await Task.detached(priority: priority) {
            await work()
        }.value
    }
}

public func withTaskCancellationShield<T: Sendable>(
    operation: @escaping @Sendable () async throws -> T,
) async throws -> T {
    try await Task.detached(priority: .utility) {
        try await operation()
    }.value
}
