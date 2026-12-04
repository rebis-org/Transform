public import Foundation
public import Substrate

public enum LogSink {
    public static var directory: URL {
        DiagnosticsContainer.directory("logs")
    }

    public static func install(policy: LogFiles.Policy = LogFiles.Policy()) {
        LogFiles.attach(directory: directory, policy: policy)
    }
}
