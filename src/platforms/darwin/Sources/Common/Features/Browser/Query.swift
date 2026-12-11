import Backend
import Design
import Foundation
import Shared
import SwiftUI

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

struct QueryInput: Equatable {
    var text: String
    var assistant: ArchiveFilterSpec?
    var mode: BrowserSearchMatchMode
    var tuning: SearchTuning
}

struct HighlightTable {
    var matcher: BrowserSearchMatcher?
    var values: [String: AttributedString?] = [:]
}

extension BrowserModel {
    var activeQuery: BrowserQuery {
        let input = QueryInput(
            text: state.searchQuery,
            assistant: state.assistantFilter,
            mode: preferences.searchMatcher,
            tuning: settings.searchTuning,
        )
        return queryCache.value(for: input) { input in
            BrowserQuery(
                text: input.text,
                assistant: input.assistant,
                mode: input.mode,
                tuning: input.tuning,
            )
        }
    }

    public func setSearchQuery(_ query: String) {
        assistantFilterGeneration += 1
        BrowserTransition.setSearchQuery(query, &state)
        discardPreview()
        treePresentationRevision += 1
        rescanRanks()
    }

    public func applyNaturalLanguageFilter(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        assistantFilterGeneration += 1
        guard !trimmed.isEmpty else {
            BrowserTransition.setAssistantFilter(nil, &state)
            discardPreview()
            return
        }

        let assistant = assistant
        let generation = assistantFilterGeneration
        registry.spawn(.assistantFilter, priority: .userInitiated) { [weak self] in
            do {
                let spec = try await assistant.extractFilter(trimmed, Locale.current.identifier)
                await self?.receiveAssistantFilter(spec, generation: generation)
            } catch {
                await self?.receiveAssistantFilter(nil, generation: generation)
            }
        }
    }

    @MainActor
    private func receiveAssistantFilter(_ spec: ArchiveFilterSpec?, generation: Int) {
        guard generation == assistantFilterGeneration else {
            Log.shared.meters.counter("browser.assistantFilter.superseded").increment()
            return
        }

        let clearsText = spec != nil && !state.searchQuery.isEmpty
        if spec != nil {
            BrowserTransition.setSearchQuery("", &state)
        }
        BrowserTransition.setAssistantFilter(spec, &state)
        discardPreview()
        if clearsText {
            treePresentationRevision += 1
        }
        if spec == nil {
            state.notice = #localized("browser.assistantCouldTurnFilter")
        }
    }

    public func clearAssistantFilter() {
        assistantFilterGeneration += 1
        BrowserTransition.setAssistantFilter(nil, &state)
        discardPreview()
    }

    func highlightedName(_ name: String) -> AttributedString? {
        let matcher = activeQuery.matcher
        guard !matcher.isEmpty else { return nil }

        if highlightTable.matcher != matcher {
            highlightTable = HighlightTable(matcher: matcher)
        }
        if let cached = highlightTable.values[name] { return cached }

        let styled = matcher.highlight(name, applying: SearchMatchStyle.apply)
        highlightTable.values[name] = styled
        return styled
    }

    private func uniqueNames() -> [String] {
        if let table = nameTable, table.revision == listingRevision {
            return table.value
        }
        var seen = Set<String>()
        var names: [String] = []
        names.reserveCapacity(state.allEntries.count)
        for entry in state.allEntries {
            let name = ArchivePath.name(of: entry.name)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }

            names.append(name)
        }
        nameTable = Revisioned(revision: listingRevision, value: names)
        return names
    }

    func rescanRanks() {
        let query = activeQuery
        let matcher = query.matcher
        let names = uniqueNames()
        guard !matcher.isEmpty, names.count >= BrowserSearchMatcher.concurrentThreshold else {
            ranks = RankTable(revision: ranks.revision + 1)
            return
        }

        let revision = listingRevision
        registry.spawn(.searchRanks, priority: .utility) { [weak self] in
            let scores = await matcher.scoresConcurrently(for: names)
            await self?.receiveRanks(
                matcher: matcher,
                listingRevision: revision,
                names: names,
                scores: scores,
            )
        }
    }

    private func receiveRanks(
        matcher: BrowserSearchMatcher,
        listingRevision: Int,
        names: [String],
        scores: [Double?],
    ) {
        guard matcher == activeQuery.matcher,
              listingRevision == self.listingRevision,
              scores.count == names.count
        else { return }

        var table: [String: Double] = [:]
        table.reserveCapacity(names.count)
        for (index, score) in scores.enumerated() {
            table[names[index]] = score
        }
        ranks = RankTable(
            matcher: matcher,
            listingRevision: listingRevision,
            scores: table,
            revision: ranks.revision + 1,
        )
    }
}

struct TypeSelectBuffer {
    private var prefix = ""
    private var lastStroke = ContinuousClock.now
    private static let window = Duration.milliseconds(700)

    mutating func accept(_ press: KeyPress) -> String? {
        accept(character: press.characters.first, modifiers: press.modifiers)
    }

    mutating func accept(character: Character?, modifiers: EventModifiers) -> String? {
        guard modifiers.isDisjoint(with: [.command, .control, .option]),
              let character,
              Self.isTitleText(character)
        else { return nil }

        let now = ContinuousClock.now
        if now - lastStroke > Self.window { prefix.removeAll() }

        lastStroke = now
        prefix.append(character)
        return prefix
    }

    static func isTitleText(_ character: Character) -> Bool {
        !character.isWhitespace
            && character.unicodeScalars.allSatisfy { scalar in
                let category = scalar.properties.generalCategory
                return category != .control && category != .format && category != .privateUse
            }
    }
}

struct BrowserSelectionKeys: ViewModifier {
    let model: BrowserModel
    @State private var typeSelect = TypeSelectBuffer()

    func body(content: Content) -> some View {
        content
            .onKeyPress("a", phases: .down) { press in
                guard press.modifiers.contains(.command) else { return .ignored }

                model.selectAll()
                return .handled
            }
            .onKeyPress { press in
                guard let prefix = typeSelect.accept(press) else { return .ignored }

                return model.selectNextTitle(matching: prefix) ? .handled : .ignored
            }
    }
}

extension View {
    func browserSelectionKeys(model: BrowserModel) -> some View {
        modifier(BrowserSelectionKeys(model: model))
    }
}
