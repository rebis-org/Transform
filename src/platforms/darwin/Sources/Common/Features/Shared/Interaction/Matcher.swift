package import Backend
package import Foundation
import FuzzyMatch
import Macros

@MemberwiseEquatable
package struct BrowserSearchMatcher: Equatable, Sendable {
    package let query: String
    package let mode: BrowserSearchMatchMode
    package let tuning: SearchTuning

    private static let typoTolerantLength = 4

    package static let concurrentThreshold = 256

    private static let minimumConcurrentChunks = 4

    private static let cancellationCheckInterval = 256

    @EqualityExcluded private let engine: Engine?

    package init(query: String, mode: BrowserSearchMatchMode = .automatic, tuning: SearchTuning = .standard) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        self.query = trimmed
        self.mode = mode
        self.tuning = tuning
        engine = trimmed.isEmpty ? nil : Engine(query: trimmed, mode: mode, tuning: tuning)
    }

    package var isEmpty: Bool { engine == nil }

    package func score(_ name: String) -> Double? {
        guard let engine else { return 1.0 }

        return engine.score(name)
    }

    package func scores(for names: [String]) -> [Double?] {
        guard let engine else { return [Double?](repeating: 1.0, count: names.count) }

        var buffer = engine.matcher.makeBuffer()
        return names.map { engine.matcher.score($0, against: engine.prepared, buffer: &buffer)?.score }
    }

    package func scoresConcurrently(for names: [String]) async -> [Double?] {
        guard let engine, names.count >= Self.concurrentThreshold else { return scores(for: names) }

        let chunks = max(Self.minimumConcurrentChunks, ProcessInfo.processInfo.activeProcessorCount)
        let chunkSize = (names.count + chunks - 1) / chunks
        let parts = await withTaskGroup(of: (offset: Int, scores: [Double?]).self) { group in
            for offset in stride(from: 0, to: names.count, by: chunkSize) {
                let chunk = names[offset ..< min(offset + chunkSize, names.count)]
                group.addTask {
                    var buffer = engine.matcher.makeBuffer()
                    var scores: [Double?] = []
                    scores.reserveCapacity(chunk.count)
                    var untilCheck = Self.cancellationCheckInterval
                    for name in chunk {
                        if untilCheck == 0 {
                            guard !Task.isCancelled else { break }

                            untilCheck = Self.cancellationCheckInterval
                        }
                        untilCheck -= 1

                        scores.append(engine.matcher.score(name, against: engine.prepared, buffer: &buffer)?.score)
                    }
                    return (offset, scores)
                }
            }

            var collected: [(offset: Int, scores: [Double?])] = []
            for await part in group {
                collected.append(part)
            }
            return collected
        }

        guard !Task.isCancelled else { return [] }

        var merged = [Double?](repeating: nil, count: names.count)
        for part in parts {
            merged.replaceSubrange(part.offset ..< part.offset + part.scores.count, with: part.scores)
        }
        return merged
    }

    package func scoreTable(for names: [String]) -> [String: Double] {
        let scores = scores(for: names)
        var table: [String: Double] = [:]
        table.reserveCapacity(names.count)
        for (index, score) in scores.enumerated() {
            table[names[index]] = score
        }
        return table
    }

    package func highlight(
        _ name: String,
        applying style: (inout AttributeContainer) -> Void,
    ) -> AttributedString? {
        guard let engine else { return AttributedString(name) }

        return engine.matcher.attributedHighlight(name, against: engine.prepared, applying: style)
    }

    package static func ranked<Element>(_ elements: [Element], scores: [Double?]) -> [Element] {
        let ordered = elements.indices.sorted { lhs, rhs in
            let left = scores[lhs] ?? 0
            let right = scores[rhs] ?? 0
            return left == right ? lhs < rhs : left > right
        }
        return ordered.map { elements[$0] }
    }

    private static func configuration(
        for mode: BrowserSearchMatchMode,
        query: String,
        tuning: SearchTuning,
    ) -> MatchConfig {
        switch mode {
        case .contains:
            literalConfiguration

        case .automatic:
            query.utf8.count < typoTolerantLength
                ? literalConfiguration
                : rankedConfiguration(tuning)

        case .fuzzy:
            MatchConfig(minScore: tuning.strictness.minScore, algorithm: .smithWaterman(alignment(for: tuning.emphasis)))
        }
    }

    private static let literalConfiguration = MatchConfig(
        minScore: 0,
        algorithm: .editDistance(EditDistanceConfig(
            maxEditDistance: 0,
            longQueryMaxEditDistance: 0,
            prefixWeight: 1,
            substringWeight: 1,
            wordBoundaryBonus: 0,
            consecutiveBonus: 0,
            gapPenalty: .none,
            firstMatchBonus: 0,
            lengthPenalty: 0,
            acronymWeight: 0,
            isSubsequenceMatchingEnabled: false,
        )),
    )

    private static func rankedConfiguration(_ tuning: SearchTuning) -> MatchConfig {
        MatchConfig(
            minScore: tuning.strictness.minScore,
            algorithm: .editDistance(EditDistanceConfig(
                maxEditDistance: tuning.typos.edits,
                longQueryMaxEditDistance: tuning.typos.longQueryEdits,
                wordBoundaryBonus: tuning.emphasis.wordBoundaryBonus,
                consecutiveBonus: tuning.emphasis.consecutiveBonus,
                gapPenalty: .default,
                firstMatchBonus: tuning.emphasis.firstMatchBonus,
                lengthPenalty: 0.001,
            )),
        )
    }

    private static func alignment(for emphasis: SearchEmphasis) -> SmithWatermanConfig {
        var config = SmithWatermanConfig.default
        switch emphasis {
        case .wordBoundary:
            config.bonusBoundary = 12
            config.bonusConsecutive = 4

        case .balanced:
            config.bonusBoundary = 8
            config.bonusConsecutive = 4

        case .contiguous:
            config.bonusBoundary = 6
            config.bonusConsecutive = 8

        case .early:
            config.bonusBoundary = 6
            config.bonusConsecutive = 4
            config.bonusFirstCharMultiplier = 3
        }
        return config
    }

    private struct Engine: Sendable {
        let matcher: FuzzyMatcher
        let prepared: FuzzyQuery

        init(query: String, mode: BrowserSearchMatchMode, tuning: SearchTuning) {
            let matcher = FuzzyMatcher(config: BrowserSearchMatcher.configuration(for: mode, query: query, tuning: tuning))
            self.matcher = matcher
            prepared = matcher.prepare(query)
        }

        func score(_ name: String) -> Double? {
            var buffer = matcher.makeBuffer()
            return matcher.score(name, against: prepared, buffer: &buffer)?.score
        }
    }
}
