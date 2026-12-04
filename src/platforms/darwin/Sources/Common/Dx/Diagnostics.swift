public import Substrate

public enum ProcessDiagnostics {
    public static func startLogSink(policy: LogFiles.Policy = LogFiles.Policy()) {
        LogSink.install(policy: policy)
    }
}
