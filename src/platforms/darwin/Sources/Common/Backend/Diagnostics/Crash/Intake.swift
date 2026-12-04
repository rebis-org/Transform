import Extension
import Foundation
import Substrate

extension CrashCollector {
    func ingestSignalRecords() {
        let url = signalRecordURL
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let text = String(data: data, encoding: .utf8)
        else { return }

        for line in text.split(separator: "\n").suffix(DiagnosticTail.maximumRecords) {
            Logs.emit(
                "diagnostics.signal.recorded",
                category: .diagnostics,
                level: .error,
                fields: ["record": .text(String(line))],
            )
        }
        if SignalRecorder.isInstalled {
            SignalRecorder.truncateStore()
        } else {
            FileTree.remove(url)
        }
    }

    func ingestExtensionReports() {
        guard reportWriteGate.withLock({ $0 }) else { return }

        var ingested = 0
        for (url, envelope) in CrashInbox.scan() {
            guard let envelope else {
                CrashInbox.remove(url)
                continue
            }

            let images = envelope.binaryImages.map { image in
                FailureEvidence.Image(
                    uuid: image.uuid?.uuidString,
                    path: image.path,
                    baseAddress: image.baseAddress,
                    size: image.size,
                )
            }
            let threads = envelope.threads?.map { thread in
                FailureEvidence.Thread(
                    triggered: thread.triggered,
                    name: thread.name,
                    frames: thread.frames.map {
                        FailureEvidence.Frame(
                            symbol: $0.symbol,
                            file: $0.file,
                            line: $0.line.map(Int32.init),
                            offset: $0.offset,
                        )
                    },
                )
            }
            let failure = FailureReport(
                type: "signal",
                name: SignalNumber.label(envelope.exception),
                reason: "codes \(envelope.codes.map(String.init).joined(separator: ","))",
                stackTrace: threads.map(\.stackText) ?? images.text,
                threads: threads,
                images: images,
            )
            let current = ProcessIdentity.current
            let process = ProcessIdentity(
                bundleID: current.bundleID,
                name: current.name,
                version: envelope.appVersion ?? current.version,
                buildVersion: envelope.appBuild ?? current.buildVersion,
                osVersion: current.osVersion,
            )
            record(
                failure,
                source: "extension-envelope",
                process: process,
                date: envelope.timestamp ?? Date(),
            )
            archivePendingReport()
            CrashInbox.remove(url)
            ingested += 1
        }

        if ingested > 0 {
            Logs.emit(
                "diagnostics.crash.ingested",
                category: .diagnostics,
                fields: ["count": .integer(Int64(ingested))],
            )
        }
    }
}
