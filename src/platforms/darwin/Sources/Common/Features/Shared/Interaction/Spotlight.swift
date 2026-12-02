public import Foundation
import Backend
import Macros
import Substrate

public enum SpotlightScope: Int, CaseIterable, Sendable {
    case all = 0
    case commands = 1
    case archives = 2
    case entries = 3

    private var kind: SpotlightKind? {
        switch self {
        case .all:
            nil

        case .commands:
            .command

        case .archives:
            .archive

        case .entries:
            .entry
        }
    }

    public var titleKey: String {
        if let kind {
            kind.sectionKey
        } else {
            "spotlight.scope.all"
        }
    }

    public var digit: Character {
        Character(String(rawValue + 1))
    }

    public func includes(_ kind: SpotlightKind) -> Bool {
        self.kind.map { $0 == kind } ?? true
    }
}

public enum SpotlightKind: Int, CaseIterable, Sendable {
    case command = 0
    case archive = 1
    case entry = 2

    private struct Descriptor {
        let labelKey: String
        let sectionKey: String
        let actionKey: String
    }

    private var descriptor: Descriptor {
        switch self {
        case .command:
            Descriptor(labelKey: "spotlight.kind.command", sectionKey: "spotlight.scope.commands", actionKey: "command.run")

        case .archive:
            Descriptor(labelKey: "spotlight.kind.archive", sectionKey: "spotlight.scope.archives", actionKey: "common.open")

        case .entry:
            Descriptor(labelKey: "spotlight.kind.entry", sectionKey: "spotlight.scope.entries", actionKey: "spotlight.action.show")
        }
    }

    public var labelKey: String {
        descriptor.labelKey
    }

    public var sectionKey: String {
        descriptor.sectionKey
    }

    public var actionKey: String {
        descriptor.actionKey
    }
}

public enum SpotlightSubject: Equatable, Sendable {
    case command(WorkbenchCommand)
    case archive(URL)

    case entry(path: String)
}

@MemberwiseInit
public struct SpotlightRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: SpotlightKind
    public var title: String
    public var subtitle: String
    public var symbol: String

    public var shortcut: String?
    public var terms: [String]
    public var subject: SpotlightSubject
}

public struct SpotlightUsage: @unchecked Sendable {
    public static let shared = Self(defaults: Transport.sharedDefaults)

    private static let key = "dev.rebis.transform.spotlight.usage"
    private static let decay = 0.9
    private static let prune = 0.01

    private let defaults: UserDefaults?
    private let scores: Locked<[String: Double]>

    public init(defaults: UserDefaults?) {
        let defaults = defaults ?? Transport.sharedDefaults
        self.defaults = defaults
        let stored = (defaults?.dictionary(forKey: Self.key) as? [String: Double]) ?? [:]
        scores = Locked(stored.filter { $0.value.isFinite && $0.value > 0 })
    }

    public func snapshot() -> [String: Double] {
        scores.withLock { $0 }
    }

    public func record(_ id: String) {
        guard !id.isEmpty else { return }

        let updated = scores.withLock { held -> [String: Double] in
            var next = held.mapValues { $0 * Self.decay }.filter { $0.value > Self.prune }
            next[id, default: 0] += 1
            held = next
            return next
        }
        defaults?.set(updated, forKey: Self.key)
    }
}

package enum SpotlightGrouping {
    @MemberwiseInit(access: "package")
    package struct Run: Equatable, Sendable {
        package var kind: SpotlightKind
        package var rows: [SpotlightRow]
    }

    package static func runs(_ rows: [SpotlightRow]) -> [Run] {
        var runs: [Run] = []
        for row in rows {
            if let last = runs.last, last.kind == row.kind {
                runs[runs.count - 1].rows.append(row)
            } else {
                runs.append(Run(kind: row.kind, rows: [row]))
            }
        }
        return runs
    }
}

package enum SpotlightRanking {
    package static let blankQueryDocumentLimit = 5

    package static func rank(
        _ rows: [SpotlightRow],
        scope: SpotlightScope,
        matcher: BrowserSearchMatcher,
        boosts: [String: Double] = [:],
    ) -> [SpotlightRow] {
        let visible = scoped(rows, scope: scope)
        guard !matcher.isEmpty else { return blankList(visible.map(\.element), scope: scope) }

        return assemble(visible, table: matcher.scores(for: visible.flatMap(\.element.terms)), boosts: boosts)
    }

    package static func rank(
        _ rows: [SpotlightRow],
        scope: SpotlightScope,
        matcher: BrowserSearchMatcher,
        boosts: [String: Double] = [:],
    ) async -> [SpotlightRow] {
        let visible = scoped(rows, scope: scope)
        guard !matcher.isEmpty else { return blankList(visible.map(\.element), scope: scope) }

        let table = await matcher.scoresConcurrently(for: visible.flatMap(\.element.terms))

        guard !table.isEmpty else { return [] }

        return assemble(visible, table: table, boosts: boosts)
    }

    private static func scoped(
        _ rows: [SpotlightRow],
        scope: SpotlightScope,
    ) -> [(offset: Int, element: SpotlightRow)] {
        rows.enumerated().filter { scope.includes($0.element.kind) }
    }

    private static func assemble(
        _ visible: [(offset: Int, element: SpotlightRow)],
        table: [Double?],
        boosts: [String: Double],
    ) -> [SpotlightRow] {
        var offset = 0
        var ranked: [Ranked] = []
        ranked.reserveCapacity(visible.count)
        for (order, entry) in visible.enumerated() {
            let slice = table[offset ..< offset + entry.element.terms.count]
            offset += entry.element.terms.count

            var best: Double?
            for score in slice {
                guard let score, score > (best ?? -.infinity) else { continue }

                best = score
            }
            guard let score = best else { continue }

            let usage = entry.element.kind == .command ? (boosts[entry.element.id] ?? 0) : 0
            let normalized = usage / (usage + 1)
            ranked.append(Ranked(
                order: order,
                kind: entry.element.kind,
                score: score * (1 + 0.5 * normalized),
            ))
        }

        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
            return lhs.order < rhs.order
        }
        return ranked.map { visible[$0.order].element }
    }

    private struct Ranked {
        let order: Int
        let kind: SpotlightKind
        let score: Double
    }

    private static func blankList(_ rows: [SpotlightRow], scope: SpotlightScope) -> [SpotlightRow] {
        guard scope == .all else { return rows }

        var archives = 0
        var entries = 0
        return rows.filter { row in
            switch row.kind {
            case .command:
                return true

            case .archive:
                archives += 1
                return archives <= blankQueryDocumentLimit

            case .entry:
                entries += 1
                return entries <= blankQueryDocumentLimit
            }
        }
    }
}
