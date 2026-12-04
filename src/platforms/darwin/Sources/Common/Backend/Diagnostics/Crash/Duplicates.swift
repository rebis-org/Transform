import Foundation

enum CrashDuplicates {
    static let duplicateWindow: TimeInterval = 300

    private struct Kept {
        let entry: ReportEntry
        let identity: CrashIdentity
        let quality: Int
    }

    static func collapse() {
        var kept: [Kept] = []

        for entry in ReportCatalog.reports(of: [.crash]).sorted(by: { $0.date < $1.date }) {
            let evidence = failureEvidence(of: entry)
            let identity = CrashIdentity(
                process: entry.document.process.name,
                bundleID: entry.document.process.bundleID,
                signal: evidence?.signalNumber,
                date: entry.date,
            )
            let quality = evidence?.quality ?? 0

            if let index = kept.firstIndex(where: {
                $0.identity.matches(identity, within: duplicateWindow)
            }) {
                if quality > kept[index].quality {
                    ReportCatalog.delete(kept[index].entry)
                    kept[index] = Kept(entry: entry, identity: identity, quality: quality)
                } else {
                    ReportCatalog.delete(entry)
                }
            } else {
                kept.append(Kept(entry: entry, identity: identity, quality: quality))
            }
        }
    }

    private static func failureEvidence(of entry: ReportEntry) -> FailureEvidence? {
        guard let body = entry.body(), case let .failure(failure)? = body.body else { return nil }

        return failure
    }
}
