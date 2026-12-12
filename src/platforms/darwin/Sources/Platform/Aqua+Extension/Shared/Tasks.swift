import Foundation

enum Tasks {
    @discardableResult
    static func detached<Success: Sendable>(
        _ name: String,
        priority: TaskPriority? = nil,
        operation: @escaping @isolated(any) @Sendable () async throws -> Success,
    ) -> Task<Success, any Error> {
        if #available(macOS 26.0, *) {
            return Task.detached(name: name, priority: priority, operation: operation)
        }

        return Task.detached(priority: priority, operation: operation)
    }
}
