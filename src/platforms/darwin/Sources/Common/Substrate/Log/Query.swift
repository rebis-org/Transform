public import Foundation
import Macros

@MemberwiseInit
public struct Record: Sendable {
    public let timestamp: TimeInterval
    public let identity: Identity
    public let event: Event
}

public struct Query: Sendable {
    public let identity: Identity?
    public let level: Level?
    public let startEpochSeconds: Double?
    public let endEpochSeconds: Double?

    public var maximumEntries: Int {
        didSet { maximumEntries = max(0, maximumEntries) }
    }

    public init(
        identity: Identity? = nil,
        level: Level? = nil,
        startEpochSeconds: Double? = nil,
        endEpochSeconds: Double? = nil,
        maximumEntries: Int = 1_000,
    ) {
        self.identity = identity
        self.level = level
        self.startEpochSeconds = startEpochSeconds
        self.endEpochSeconds = endEpochSeconds
        self.maximumEntries = max(0, maximumEntries)
    }

    public func matches(_ record: Record) -> Bool {
        matches(Subject(
            identity: record.identity,
            bucket: record.event.level.messageType,
            timestamp: record.timestamp,
        ))
    }

    public func matches(_ entry: LogEntry) -> Bool {
        matches(Subject(
            identity: entry.identity,
            bucket: entry.level?.messageType,
            timestamp: entry.epochSeconds,
        ))
    }

    private struct Subject {
        let identity: Identity
        let bucket: String?
        let timestamp: TimeInterval
    }

    private func matches(_ subject: Subject) -> Bool {
        if let identity {
            if !identity.subsystem.isEmpty, subject.identity.subsystem != identity.subsystem {
                return false
            }
            if !identity.category.isEmpty, subject.identity.category != identity.category {
                return false
            }
        }
        if let level, subject.bucket != level.messageType {
            return false
        }
        if let start = startEpochSeconds, subject.timestamp < start {
            return false
        }
        if let end = endEpochSeconds, subject.timestamp > end {
            return false
        }
        return true
    }
}

@MemberwiseInit
public struct LogEntry: Sendable {
    public let epochSeconds: Double
    public let identity: Identity
    public let level: Level?
    public let message: String
    public let process: String?
    public let pid: Int?
    public let event: String?
    public let fields: Fields?
    public let span: String?
    public let file: String?
    public let function: String?
    public let line: UInt32?
}
