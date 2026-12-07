import Backend
import Macros

@Client
public struct Limits: Sendable {
    public var terminalLimit: @Sendable () -> Int
    public var pendingLimit: @Sendable () -> Int
}

extension Limits {
    public static let liveValue = Self(
        terminalLimit: { max(0, Int(DesignMetrics.current.taskCenterTerminalLimit)) },
        pendingLimit: { max(0, Int(DesignMetrics.current.taskCenterPendingLimit)) },
    )
    public static let testValue = Self(
        terminalLimit: { 50 },
        pendingLimit: { 50 },
    )
}
