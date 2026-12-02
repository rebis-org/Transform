import CrashReportExtension
import Extension

@available(macOS 27.0, *)
@main
struct Reporter: CrashReporterExtension {
    func processCrashReport(process: CrashedProcess) {
        CrashReporting.submit(process: process)
    }
}
