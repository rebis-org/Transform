public import Foundation

#if canImport(MetricKit)
    public import MetricKit
    import Macros
    import Substrate

    @diagnose(
        DeprecatedDeclaration,
        as: ignored,
        reason: "MXMetricManagerSubscriber is required for macOS 13-26 until the MetricManager async-sequence API is universally available."
    )
    public final class MetricKitCollector: NSObject, MXMetricManagerSubscriber, Sendable {
        public static let shared = MetricKitCollector()

        private let gate = InstallGate()
        private let modernTask = Locked<Task<Void, Never>?>(nil)

        override private init() {
            super.init()
        }

        public func install(isEnabled: Bool) {
            Logs.emit(
                "diagnostics.metricKit.install",
                category: .diagnostics,
                level: .debug,
                message: "MetricKit collector install state set",
                fields: ["enabled": .integer(isEnabled ? 1 : 0)],
            )
            guard isEnabled else {
                uninstall()
                return
            }
            guard gate.claim() else { return }

            if #available(macOS 27.0, iOS 27.0, *) {
                let task = OwnedTask.run {
                    let manager = MetricManager()
                    for await report in manager.diagnosticReports {
                        Self.record(report)
                    }
                }
                modernTask.withLock { $0 = task }
            } else {
                MXMetricManager.shared.add(self)
            }
        }

        public func uninstall() {
            guard gate.release() else { return }

            modernTask.withLock { task in
                task?.cancel()
                task = nil
            }

            if #unavailable(macOS 27.0, iOS 27.0) {
                MXMetricManager.shared.remove(self)
            }
        }

        public func didReceive(_: [MXMetricPayload]) {}

        public func didReceive(_ payloads: [MXDiagnosticPayload]) {
            for payload in payloads where payload.hasDiagnostics {
                Self.record(
                    payload: payload.jsonRepresentation(),
                    summary: "MetricKit diagnostic payload",
                )
            }
        }

        static func record(payload: Data, summary: String) {
            var evidence = MetricEvidence()
            evidence.payloadJson = payload
            var body = ReportBody()
            body.metric = evidence
            _ = try? ReportCatalog.create(
                kind: .metric,
                source: "metrickit",
                summary: summary,
                body: body,
            )
        }

        @available(macOS 27.0, iOS 27.0, *)
        private static func record(_ report: DiagnosticReport) {
            guard report.isSupported,
                  let payload = try? payloadEncoder.encode(report)
            else { return }

            record(
                payload: payload,
                summary: "MetricKit \(String(describing: report.result))",
            )
        }

        private static let payloadEncoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return encoder
        }()
    }

    extension MXDiagnosticPayload {
        var hasDiagnostics: Bool {
            crashDiagnostics?.isEmpty == false
                || hangDiagnostics?.isEmpty == false
                || cpuExceptionDiagnostics?.isEmpty == false
                || diskWriteExceptionDiagnostics?.isEmpty == false
        }
    }

    @available(macOS 27.0, iOS 27.0, *)
    extension DiagnosticReport {
        var isSupported: Bool {
            switch result {
            case .cpuException, .crash, .diskWriteException, .hang:
                true

            default:
                false
            }
        }
    }
#endif
