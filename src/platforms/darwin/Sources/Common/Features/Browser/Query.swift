import Backend
import Foundation
import Shared

struct BrowserQuery: Equatable, Sendable {
    let text: String
    let assistant: ArchiveFilterSpec?
    let parsed: ArchiveFilterQuery.Parsed
    let matcher: BrowserSearchMatcher
    let filter: ArchiveFilterSpec

    init(
        text: String,
        assistant: ArchiveFilterSpec?,
        mode: BrowserSearchMatchMode,
        tuning: SearchTuning,
    ) {
        let assistant = assistant?.isEmpty == true ? nil : assistant
        let parsed = ArchiveFilterQuery.parse(text)
        self.text = text
        self.assistant = assistant
        self.parsed = parsed
        matcher = BrowserSearchMatcher(query: parsed.plainText, mode: mode, tuning: tuning)
        filter = parsed.spec.merging(assistant ?? ArchiveFilterSpec())
    }

    func admits(_ entry: borrowing Entry, scores: [String: Double], now: Date) -> Bool {
        guard matcher.admits(entry.name, scores: scores) else { return false }

        return filter.isEmpty || filter.matches(
            name: entry.name,
            size: Int64(clamping: entry.size ?? 0),
            isDirectory: entry.isDirectory,
            modificationDate: entry.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            now: now,
        )
    }
}

struct RankTable: Equatable, Sendable {
    var matcher: BrowserSearchMatcher?
    var listingRevision = -1
    var scores: [String: Double] = [:]
    var revision = 0

    func scores(for matcher: BrowserSearchMatcher, listingRevision: Int) -> [String: Double]? {
        guard self.matcher == matcher, self.listingRevision == listingRevision, !scores.isEmpty else { return nil }

        return scores
    }
}

extension BrowserSearchMatcher {
    func admits(_ name: String, scores: [String: Double]) -> Bool {
        isEmpty || scores[name] != nil
    }
}
