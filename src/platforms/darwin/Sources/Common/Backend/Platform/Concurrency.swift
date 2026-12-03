public import Foundation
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

public enum DirectoryMonitor {
    @MemberwiseInit(access: "internal")
    public struct Change: Sendable, Equatable {
        public var added: [String]
        public var removed: [String]
        public var modified: [String]

        public var isEmpty: Bool { added.isEmpty && removed.isEmpty && modified.isEmpty }
    }

    private struct Stamp: Equatable, Sendable {
        var size: Int64
        var modified: Date?
    }

    public static func changes(at directory: URL, interval: Duration = .seconds(1)) -> AsyncStream<Change> {
        AsyncStream { continuation in
            let task = OwnedTask.run {
                let period = max(.milliseconds(1), interval)
                var previous = sample(directory)
                while !Task.isCancelled {
                    try? await Task.sleep(for: period)
                    guard !Task.isCancelled else { break }

                    let current = sample(directory)
                    if let change = difference(from: previous, to: current) {
                        continuation.yield(change)
                    }
                    previous = current
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func sample(_ directory: URL) -> [String: Stamp] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [],
        ) else { return [:] }

        var stamps: [String: Stamp] = [:]
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            stamps[entry.lastPathComponent] = Stamp(
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate,
            )
        }
        return stamps
    }

    private static func difference(from previous: [String: Stamp], to current: [String: Stamp]) -> Change? {
        let added = current.keys.filter { previous[$0] == nil }.sorted()
        let removed = previous.keys.filter { current[$0] == nil }.sorted()
        let modified = current.keys
            .filter { previous[$0] != nil && previous[$0] != current[$0] }
            .sorted()
        let change = Change(added: added, removed: removed, modified: modified)
        return change.isEmpty ? nil : change
    }
}
