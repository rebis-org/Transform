import Backend
import Foundation
import Substrate

extension TaskCenter {
    private struct TerminalReport {
        let titleKey: String
        let body: String
        let phase: String
        let isFailure: Bool
    }

    func completionEffects(
        snapshot: TaskProgressSnapshot,
        output: ArchiveOperationOutput,
        notificationTitle: String = "notification.taskCompleted",
        stateReportPhase: String = "completed",
    ) {
        terminalEffects(
            snapshot: snapshot,
            output: output,
            report: TerminalReport(
                titleKey: notificationTitle,
                body: snapshot.detail ?? "",
                phase: stateReportPhase,
                isFailure: false,
            ),
        )
    }

    func failureEffects(snapshot: TaskProgressSnapshot) {
        terminalEffects(
            snapshot: snapshot,
            output: nil,
            report: TerminalReport(
                titleKey: "notification.taskFailed",
                body: snapshot.detail ?? "",
                phase: "failed",
                isFailure: true,
            ),
        )
    }

    private func terminalEffects(
        snapshot: TaskProgressSnapshot,
        output: ArchiveOperationOutput?,
        report: TerminalReport,
    ) {
        guard let operation = snapshot.operation else { return }

        let input = output.map { output in
            CompletionInput(
                kind: operation.kind,
                revealURLs: output.revealURLs,
                source: operation.sourceURL,
                extraction: settings.extraction.value,
                revealsInFinderAfterCompletion: settings.revealInFinderAfterCompletion,
            )
        }
        let workspace = workspace
        let clock = clock
        let stateReport = stateReport
        let stable = Self.terminalStable(for: operation)
        let notification = Self.terminalNotification(
            for: snapshot,
            operation: operation,
            title: LocalizationTable.string(report.titleKey),
            body: report.body,
            outputURL: output?.destination,
        )
        let postNotification = notificationPost(
            enabled: settings.notifications.sendCompletionNotifications,
            notification: notification,
            isFailure: report.isFailure,
        )

        registry.spawn(.sideEffect(snapshot.id), priority: .utility) {
            if let input {
                await OperationCompletionEffect.run(input, workspace: workspace, clock: clock)
            }
            await postNotification()
            await stateReport.report(Telemetry.Report(
                label: "idle",
                stable: stable,
                volatile: Telemetry.Volatile(phase: report.phase),
            ))
        }
    }

    private func notificationPost(
        enabled: Bool,
        notification: TaskNotification,
        isFailure: Bool,
    ) -> @Sendable () async -> Void {
        guard enabled else { return {} }

        let client = self.notification
        return {
            if isFailure {
                await client.postFailure(notification)
            } else {
                await client.postCompletion(notification)
            }
        }
    }
}
