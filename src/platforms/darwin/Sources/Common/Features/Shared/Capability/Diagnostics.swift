public import Backend
public import Foundation
import Macros

@Client
public struct DiagnosticsClient: Sendable {
    public var hasArchivedCrashReport: @Sendable () -> Bool = { false }
    public var prepareSupportReport: @Sendable () async throws -> SupportReport
    public var exportBundle:
        @Sendable (_ destination: URL, _ options: DiagnosticBundleOptions) async throws -> Void
    public var installCollectors: @Sendable (_ preferences: DiagnosticsPreferences) -> Void
}

extension DiagnosticsClient {
    public static let liveValue = Self(
        hasArchivedCrashReport: {
            !ReportCatalog.all().isEmpty
        },
        prepareSupportReport: {
            try await SupportReportBuilder.build()
        },
        exportBundle: { destination, options in
            try await DiagnosticBundle.exportBundle(to: destination, options: options)
        },
        installCollectors: { preferences in
            LogPersistence.install()
            CrashCollector.shared.install(isEnabled: preferences.collectCrashReports)
            #if canImport(MetricKit)

                MetricKitCollector.shared.install(
                    isEnabled: preferences.collectCrashReports,
                )
            #endif
        },
    )
}

extension DiagnosticsClient {
    public static let testValue = Self(
        prepareSupportReport: {
            SupportReport(
                url: URL(filePath: "/tmp/report.html", directoryHint: .notDirectory),
                subject: "Test",
                recipients: ["support@example.com"],
                body: "Test",
            )
        },
        exportBundle: { _, _ in },
        installCollectors: { _ in },
    )
}
