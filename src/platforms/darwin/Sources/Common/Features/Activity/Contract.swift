public import ActivityKit
import Macros

public struct TaskActivityAttributes: ActivityAttributes {
    @MemberwiseInit
    public struct ContentState: Codable, Hashable {
        public var title: String
        public var status: String
        public var progress: Double?
        public var runningCount: Int
        public var isFinished: Bool = false
    }

    public init() {}
}
