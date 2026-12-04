import Dx
import Foundation
import KSCrashRecording
import Substrate
import SwiftProtobuf

enum NativeCrashCapture {
    struct ImportResult {
        var crashes: [PendingFailure] = []
        var droppedDuplicates = 0
        var attributions: [TerminationAttribution] = []
    }

    private static let installRootName = "kscrash"
    private static let duplicateWindow: TimeInterval = 30

    private static let isInstalled = InstallGate()
    private static let hangToken = Locked<HangToken?>(nil)

    private final class HangToken: @unchecked Sendable {
        // periphery:ignore
        let value: Any?

        init(_ value: Any?) {
            self.value = value
        }
    }

    @discardableResult
    static func install(role: ProcessRole) -> Bool {
        guard isInstalled.claim() else { return false }

        let path = installRoot.appending(
            path: ProcessIdentity.current.directoryComponent,
            directoryHint: .isDirectory,
        )
        do {
            try DiagnosticsContainer.ensure(path)

            let configuration = KSCrashConfiguration()
            configuration.installPath = path.path(percentEncoded: false)
            configuration.monitors = monitors(for: role)
            configuration.enableHangReporting = false
            configuration.enableCPUExceptionReporting = true
            configuration.enableCompactBinaryImages = true
            configuration.enableMemoryIntrospection = false
            configuration.enableQueueNameSearch = false

            try KSCrash.shared.install(with: configuration)
        } catch {
            _ = isInstalled.release()
            Logs.emit(
                "diagnostics.nativeCapture.unavailable",
                category: .diagnostics,
                level: .error,
                message: "In-process crash capture is unavailable; reports rely on the system channel",
                error: error,
            )
            return false
        }

        Logs.emit(
            "diagnostics.nativeCapture.installed",
            category: .diagnostics,
            level: .debug,
            fields: [
                "role": .text(role.label),
                "ownsCrashChannel": .flag(ownsCrashChannel(role)),
            ],
        )
        observeHangs()
        return true
    }

    static func observeHangs() {
        guard isInstalled.isClaimed, hangToken.withLock({ $0 == nil }) else { return }

        let token = KSCrash.shared.addHangObserver { change, start, end in
            guard change == .ended, end > start else { return }

            let milliseconds = Int64((end - start) / 1_000_000)
            Logs.emit(
                "diagnostics.hang.resolved",
                category: .diagnostics,
                level: .warning,
                message: "The main thread stalled and recovered",
                fields: ["milliseconds": .integer(milliseconds)],
            )
        }
        let box = HangToken(token)
        hangToken.withLock { $0 = box }
    }

    static func ownsCrashChannel(_ role: ProcessRole) -> Bool {
        if #available(macOS 27.0, iOS 27.0, *) {
            return role == .appExtension
        }
        return true
    }

    static func monitors(for role: ProcessRole) -> MonitorType {
        var monitors: MonitorType = [.watchdog, .termination]
        if ownsCrashChannel(role) {
            monitors.formUnion([.machException, .signal, .nsException, .cppException])
        }
        return monitors
    }

    static func setReportContext(tailJSON: String) {
        guard isInstalled.isClaimed else { return }

        KSCrash.shared.setUserInfo(tailJSON, forKey: "tail")
    }

    static func importReports(
        tail: DiagnosticTail,
        knownCrashes: [CrashIdentity],
    ) -> ImportResult {
        var result = ImportResult()

        for directory in processDirectories() {
            let reports = directory.appending(path: "Reports", directoryHint: .isDirectory)
            for file in FileTree.files(in: reports, withExtension: "json") {
                guard let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else {
                    FileTree.remove(file)
                    continue
                }

                let document = NativeDocument(json)
                if document.isTermination {
                    if let attribution = document.attribution {
                        result.attributions.append(attribution)
                    }
                    FileTree.remove(file)
                    continue
                }

                guard let report = convert(json, tail: tail) else {
                    FileTree.remove(file)
                    continue
                }

                let identity = identity(of: report)
                if knownCrashes.contains(where: {
                    $0.matches(identity, within: duplicateWindow)
                }) {
                    result.droppedDuplicates += 1
                    FileTree.remove(file)
                    continue
                }

                result.crashes.append(report)
                FileTree.remove(file)
            }
        }

        if !result.crashes.isEmpty || result.droppedDuplicates > 0 {
            Logs.emit(
                "diagnostics.nativeCapture.imported",
                category: .diagnostics,
                fields: [
                    "imported": .integer(Int64(result.crashes.count)),
                    "duplicates": .integer(Int64(result.droppedDuplicates)),
                    "terminations": .integer(Int64(result.attributions.count)),
                ],
            )
        }
        return result
    }

    static func convert(_ json: [String: Any], tail: DiagnosticTail) -> PendingFailure? {
        let document = NativeDocument(json)
        guard !document.isTermination else { return nil }

        return PendingFailure(
            failure: document.failure,
            process: document.process,
            source: "native-reporter",
            capturedAt: document.date,
            tail: tail,
        )
    }

    private static var installRoot: URL {
        DiagnosticsContainer.directory(installRootName)
    }

    private static func processDirectories() -> [URL] {
        FileTree.directories(in: installRoot)
    }

    private static func identity(of report: PendingFailure) -> CrashIdentity {
        CrashIdentity(
            process: report.process.name,
            bundleID: report.process.bundleID,
            signal: report.failure.signalNumber,
            date: report.capturedAt.date,
        )
    }
}
