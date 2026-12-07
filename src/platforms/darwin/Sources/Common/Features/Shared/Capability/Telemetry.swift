import Backend
import Foundation
import Macros

#if canImport(StateReporting)
    import StateReporting
#endif

@Client
public struct Telemetry: Sendable {
    public var report: @Sendable (Report) async -> Void
    public var updateVolatile: @Sendable (Volatile) async -> Void

    @MemberwiseInit
    public struct Report: Equatable, Sendable {
        public var label: String?
        public var stable: Stable = .init()
        public var volatile: Volatile = .init()
    }

    @MemberwiseInit
    public struct Stable: Equatable, Sendable {
        public var kind: String?
        public var format: String?
    }

    @MemberwiseInit
    public struct Volatile: Equatable, Sendable {
        public var phase: String?
        public var progress: Double?
    }
}

extension Telemetry {
    public static let liveValue = Telemetry(
        report: { report in
            #if canImport(StateReporting)
                if #available(macOS 27.0, iOS 27.0, *) {
                    StateReportBridge.report(report)
                }
            #endif
        },
        updateVolatile: { volatile in
            #if canImport(StateReporting)
                if #available(macOS 27.0, iOS 27.0, *) {
                    StateReportBridge.updateVolatile(volatile)
                }
            #endif
        },
    )
}

#if canImport(StateReporting)
    @available(macOS 27.0, iOS 27.0, *)
    private enum StateReportBridge {
        private static let reporter = StateReporter.reporter(
            for: "dev.rebis.transform.operations",
            stableMetadata: StableMetadata.self,
            volatileMetadata: VolatileMetadata.self,
        )

        static func report(_ report: Telemetry.Report) {
            reporter.reportTransition(
                to: report.label,
                stableMetadata: StableMetadata(report.stable),
                volatileMetadata: VolatileMetadata(report.volatile),
            )
        }

        static func updateVolatile(_ volatile: Telemetry.Volatile) {
            reporter.reportVolatileMetadataUpdate(VolatileMetadata(volatile))
        }
    }

    @available(macOS 27.0, iOS 27.0, *)
    private struct StableMetadata: ReportableMetadata {
        let kind: String?
        let format: String?

        init(_ stable: Telemetry.Stable) {
            kind = stable.kind
            format = stable.format
        }

        var metadataDictionary: [String: ReportableMetadataValue] {
            var values: [String: ReportableMetadataValue] = [:]
            if let kind {
                values["kind"] = .string(kind)
            }
            if let format {
                values["format"] = .string(format)
            }
            return values
        }
    }

    @available(macOS 27.0, iOS 27.0, *)
    private struct VolatileMetadata: ReportableMetadata {
        let phase: String?
        let progress: Double?

        init(_ volatile: Telemetry.Volatile) {
            phase = volatile.phase
            progress = volatile.progress
        }

        var metadataDictionary: [String: ReportableMetadataValue] {
            var values: [String: ReportableMetadataValue] = [:]
            if let phase {
                values["phase"] = .string(phase)
            }
            if let progress {
                values["progress"] = .floatingPoint(progress)
            }
            return values
        }
    }
#endif
