import Backend
import Design
import Foundation
import Shared

struct QueryInput: Equatable {
    var text: String
    var assistant: ArchiveFilterSpec?
    var mode: BrowserSearchMatchMode
    var tuning: SearchTuning
}

struct TreeInput: Equatable {
    var revision: Int
    var showsHiddenFiles: Bool
    var matcher: BrowserSearchMatcher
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
        if let nameTable, nameTable.revision == listingRevision {
            return nameTable.names
        }
        let table = NameTable.make(from: state.allEntries, revision: listingRevision)
        nameTable = table
        return table.names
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
