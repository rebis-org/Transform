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
