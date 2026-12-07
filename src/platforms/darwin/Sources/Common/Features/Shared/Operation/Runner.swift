public import Backend
import Foundation
import Macros
import Substrate

public enum OperationRunner {
    public static func run(
        _ operation: ArchiveOperation,
        execution: StdKitExecutionPreferences,
        backend: ArchiveBackendClient,
        clock: ClockClient,
        pauseGate: PauseGate? = nil,
    ) -> TaskProgressStream<ArchiveOperationOutput> {
        TaskProgressStream { reportProgress in
            let throttle = ProgressReportThrottle(
                clock: clock,
                minimumBytesDelta: UInt64(clamping: execution.progressMinBytesDelta),
                minimumInterval: .milliseconds(max(0, execution.progressMinIntervalMilliseconds)),
            )
            let progressHandler: TaskProgressHandler = { report in
                guard throttle.shouldReport(report) else { return }

                reportProgress(report)
            }
            return try await backend.execute(operation, progressHandler, pauseGate)
        }
    }
}

@MemberwiseInit
private final class ProgressReportThrottle: Sendable {
    private static let renderCadence: Duration = .milliseconds(33)

    private let state: Locked<State> = Locked(State())
    private let clock: ClockClient
    private let minimumBytesDelta: UInt64
    private let minimumInterval: Duration

    private struct State: Sendable {
        var lastReport: TaskProgressReport?
        var lastReportTime: ClockInstant?
    }

    func shouldReport(_ report: TaskProgressReport) -> Bool {
        state.withLock { state in
            guard let lastReport = state.lastReport else {
                state.lastReport = report
                state.lastReportTime = clock.now()
                return true
            }

            let bytesDelta = report.bytesProcessed > lastReport.bytesProcessed
                ? report.bytesProcessed - lastReport.bytesProcessed
                : 0
            let now = clock.now()
            let interval = state.lastReportTime.map { $0.duration(to: now) } ?? .seconds(0)

            let shouldReport = interval >= Self.renderCadence
                && (bytesDelta >= minimumBytesDelta
                    || report.totalBytes != lastReport.totalBytes
                    || interval >= minimumInterval)

            if shouldReport {
                state.lastReport = report
                state.lastReportTime = now
            }
            return shouldReport
        }
    }
}
