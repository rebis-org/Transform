import Dx
import Extension
import Foundation
import Substrate
import SwiftProtobuf

private func handleUncaughtException(_ exception: NSException) {
    CrashCollector.shared.recordUncaughtException(
        name: exception.name.rawValue,
        reason: exception.reason,
        stackTrace: exception.callStackSymbols.joined(separator: "\n"),
    )
}

public final class CrashCollector: Sendable {
    public static let shared = CrashCollector()

    private static let heartbeatInterval: TimeInterval = 5
    private static let heartbeatTolerance: TimeInterval = 10
    private static let heartbeatFileName = "heartbeat"

    private let gate = InstallGate()
    private let heartbeatSource = Locked<Task<Void, Never>?>(nil)
    private let recordGate = Locked(())
    let reportWriteGate = Locked(false)

    private var container: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appending(path: "CrashReports", directoryHint: .isDirectory)
            ?? Temporary.directory().appending(path: "CrashReports", directoryHint: .isDirectory)
    }

    private init() {}

    public func install(isEnabled: Bool, role: ProcessRole = .application) {
        DiagnosticsCollection.shared.setEnabled(isEnabled)

        guard isEnabled else {
            MemoryDraftStore.discardDrafts()
            uninstall()
            return
        }
        guard gate.claim() else { return }

        installExceptionHandler()
        if !NativeCrashCapture.install(role: role) {
            SignalRecorder.install(container: container)
        }

        let imported = NativeCrashCapture.importReports(
            tail: readPersistedTail(),
            knownCrashes: knownCrashes(),
        )
        for report in imported.crashes {
            persist(report)
        }
        MemoryRecorder.promoteDrafts(
            currentBuild: ProcessIdentity.current.buildVersion,
            attributions: imported.attributions,
        )
        MemoryRecorder.shared.install(
            MemoryRecorder.Configuration(role: role, isEnabled: true),
        )

        archivePendingReport()
        ingestExtensionReports()
        CrashDuplicates.collapse()
        checkHeartbeat()
        writeHeartbeat()
        startHeartbeat()
    }

    public func uninstall() {
        heartbeatSource.withLock { source in
            source?.cancel()
            source = nil
        }
        SignalRecorder.uninstall()
        MemoryRecorder.shared.uninstall()
        reportWriteGate.withLock { $0 = false }
        _ = gate.release()
    }

    public func recordLaunch() {
        ingestSignalRecords()
    }

    var isInstalledForTesting: Bool {
        gate.isClaimed
    }

    var isReportGateOpenForTesting: Bool {
        reportWriteGate.withLock { $0 }
    }

    var isHeartbeatSourceActiveForTesting: Bool {
        heartbeatSource.withLock { $0 != nil }
    }

    private func installExceptionHandler() {
        NSSetUncaughtExceptionHandler(handleUncaughtException)
        reportWriteGate.withLock { $0 = true }
    }

    func recordUncaughtException(name: String, reason: String?, stackTrace: String) {
        guard reportWriteGate.withLock({ $0 }) else { return }

        record(
            .stack(name, reason: reason.map(Redactor.scrub), trace: Redactor.scrub(stackTrace)),
            source: "handler",
            date: Date(),
        )
    }

    func record(
        _ failure: FailureReport,
        source: String,
        process: ProcessIdentity = .current,
        date: Date = Date(),
    ) {
        recordGate.withLock { _ in
            do {
                try ensureContainer()
                let pending = PendingFailure(
                    failure: failure,
                    process: process,
                    source: source,
                    capturedAt: date,
                    tail: Log.shared.diagnosticTail(),
                )
                try pending.writeAtomically(to: pendingReportURL)
                Logs.emit(
                    "diagnostics.crash.recorded",
                    category: .diagnostics,
                    level: .error,
                    fields: ["exception": .text(failure.name)],
                )
            } catch {
                Logs.emit(
                    "diagnostics.crash.recordFailed",
                    category: .diagnostics,
                    level: .error,
                    message: "A crash report could not be written",
                    error: error,
                )
            }
        }
    }

    private func readPersistedTail() -> DiagnosticTail {
        guard let tail = try? DiagnosticTail(serializedBytesAt: tailURL) else { return DiagnosticTail() }

        return tail
    }

    private func knownCrashes() -> [CrashIdentity] {
        CrashInbox.scan().compactMap { _, envelope in
            envelope.map {
                CrashIdentity(process: nil, bundleID: nil, signal: $0.exception, date: $0.timestamp)
            }
        }
    }

    private func checkHeartbeat() {
        let elapsed = heartbeatInstant().map { $0.duration(to: ContinuousClock().now).secondsValue }
        guard let elapsed, elapsed >= 0, elapsed < Self.heartbeatTolerance else { return }

        Logs.emit(
            "diagnostics.crash.suspected",
            category: .diagnostics,
            level: .error,
            message: "Suspected crash: previous session heartbeat was fresh",
        )
    }

    private func startHeartbeat() {
        let task = OwnedTask.run {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.heartbeatInterval))
                guard !Task.isCancelled else { break }

                self.writeHeartbeat()
            }
        }
        heartbeatSource.withLock { current in
            current?.cancel()
            current = task
        }
    }

    private func writeHeartbeat() {
        do {
            try ensureContainer()
            let instant = try JSONEncoder().encode(ContinuousClock().now)
            try instant.write(to: heartbeatURL, options: .atomic)
            let tail = Log.shared.diagnosticTail()
            try tail.writeAtomically(to: tailURL)
            if let text = try? tail.jsonString() {
                NativeCrashCapture.setReportContext(tailJSON: text)
            }
        } catch {}
    }

    private func heartbeatInstant() -> ContinuousClock.Instant? {
        guard let data = try? Data(contentsOf: heartbeatURL) else { return nil }

        return try? JSONDecoder().decode(ContinuousClock.Instant.self, from: data)
    }

    var tailURL: URL {
        container.appending(path: SignalRecorder.tailFileName, directoryHint: .notDirectory)
    }

    var signalRecordURL: URL {
        container.appending(path: SignalRecorder.recordFileName, directoryHint: .notDirectory)
    }

    var heartbeatURL: URL {
        container.appending(path: Self.heartbeatFileName, directoryHint: .notDirectory)
    }

    var pendingReportURL: URL {
        container.appending(path: "pending.binpb", directoryHint: .notDirectory)
    }

    func archivePendingReport() {
        guard let pending = try? PendingFailure(serializedBytesAt: pendingReportURL),
              persist(pending)
        else { return }

        FileTree.remove(pendingReportURL)
    }

    @discardableResult
    private func persist(_ pending: PendingFailure) -> Bool {
        var body = ReportBody()
        body.failure = pending.failure
        do {
            _ = try ReportCatalog.create(
                kind: pending.failure.kind,
                source: pending.source,
                summary: pending.failure.summary,
                process: pending.process,
                capturedAt: pending.capturedAt.date,
                body: body,
            )
            return true
        } catch {
            return false
        }
    }

    private func ensureContainer() throws {
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    }
}
