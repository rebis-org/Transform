import Macros
import Substrate

public func boundedConcurrentMap<Element: Sendable, Output: Sendable>(
    _ elements: [Element],
    maxConcurrentTasks: Int,
    transform: @escaping @Sendable (Element) async throws -> Output,
) async throws -> [Output] {
    guard !elements.isEmpty else { return [] }

    let limit = max(1, maxConcurrentTasks)
    let count = elements.count

    return try await withThrowingTaskGroup(of: (Int, Output).self) { group in
        var next = 0
        while next < min(limit, count) {
            let index = next
            next += 1
            group.addTask { try await (index, transform(elements[index])) }
        }

        var results: [(Int, Output)] = []
        results.reserveCapacity(count)
        while let result = try await group.next() {
            results.append(result)

            if next < count {
                let index = next
                next += 1
                group.addTask { try await (index, transform(elements[index])) }
            }
        }

        results.sort { $0.0 < $1.0 }
        return results.map(\.1)
    }
}

@MemberwiseInit
public struct TaskProgressReport: Sendable {
    public var bytesProcessed: UInt64
    public var totalBytes: UInt64?
    public var entryName: String?
}

public typealias TaskProgressHandler = @Sendable (TaskProgressReport) -> Void

public struct TaskProgressStream<T: Sendable>: AsyncSequence, Sendable {
    public typealias Element = TaskProgressReport
    public typealias AsyncIterator = AsyncStream<TaskProgressReport>.Iterator

    public let result: Task<T, any Error>
    private let stream: AsyncStream<TaskProgressReport>

    public init(
        operation: @escaping @Sendable (
            _ reportProgress: @escaping TaskProgressHandler,
        ) async throws -> T,
    ) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: TaskProgressReport.self,
            bufferingPolicy: .unbounded,
        )
        self.stream = stream
        let task = OwnedTask.start {
            defer { continuation.finish() }
            return try await operation { report in
                continuation.yield(report)
            }
        }
        result = task
        continuation.onTermination = { @Sendable _ in
            task.cancel()
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        stream.makeAsyncIterator()
    }
}
