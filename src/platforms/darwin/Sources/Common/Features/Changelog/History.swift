public import Observation
public import Shared
import Design
import Foundation
import Markup

public enum ChangelogError: Error, Equatable, Sendable {
    case missingResource
    case parsingFailed
}

public typealias ChangelogState = Loadable<[ChangelogRelease], ChangelogError>

@Observable
@MainActor
public final class ChangelogLoader {
    public private(set) var state: ChangelogState = .idle

    public init() {}

    public func load() {
        switch state {
        case .loaded, .loading:
            return

        case .failed, .idle:
            break
        }

        state = .loading
        guard let url = Bundle.module.url(forResource: "NEWS", withExtension: "md") else {
            state = .failed(.missingResource)
            return
        }

        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            state = try .loaded(ChangelogOutline.releases(from: text))
        } catch let error as ChangelogError {
            state = .failed(error)
        } catch {
            state = .failed(.parsingFailed)
        }
    }
}

enum ChangelogOutline {
    static func releases(from markdown: String) throws(ChangelogError) -> [ChangelogRelease] {
        let outline = Markup(markdown).outline
        var releases: [ChangelogRelease] = []
        collectReleases(from: outline.sections, into: &releases)
        guard releases.contains(where: \.isReleased) else { throw ChangelogError.parsingFailed }

        return releases
    }

    private static func collectReleases(from sections: [Outline.Section], into releases: inout [ChangelogRelease]) {
        for section in sections {
            if section.level == 2, let heading = releaseHeading(section.title) {
                var entries = section.entries.map { ChangelogEntry(from: $0, category: nil) }
                for subsection in section.subsections where subsection.level == 3 {
                    let category = Category(rawName: subsection.title)
                    entries += subsection.entries.map { ChangelogEntry(from: $0, category: category) }
                }
                releases.append(ChangelogRelease(heading: heading, entries: entries))
            }
            collectReleases(from: section.subsections, into: &releases)
        }
    }

    private static func releaseHeading(_ title: String) -> ChangelogHeading? {
        var text = title
        if text.hasPrefix("[") { text.removeFirst() }
        let tokenEnd = text.firstIndex { $0 == "]" || $0 == " " || $0 == "-" } ?? text.endIndex
        let token = String(text[..<tokenEnd])
        if token.lowercased() == "unreleased" { return .unreleased }
        var version = token
        if version.hasPrefix("v") || version.hasPrefix("V") { version = String(version.dropFirst()) }
        guard version.first?.isNumber == true else { return nil }

        return .released(version: version)
    }
}

private struct Category {
    var rawName: String

    private struct Row {
        let key: String
        let icon: String
        let messageKey: String
    }

    private static let rows: [Row] = [
        Row(key: "added", icon: "plus.circle.fill", messageKey: "changelog.category.added"),
        Row(key: "changed", icon: "arrow.triangle.2.circlepath", messageKey: "changelog.category.changed"),
        Row(key: "deprecated", icon: "exclamationmark.triangle.fill", messageKey: "changelog.category.deprecated"),
        Row(key: "fixed", icon: "wrench.fill", messageKey: "changelog.category.fixed"),
        Row(key: "removed", icon: "trash.fill", messageKey: "changelog.category.removed"),
        Row(key: "security", icon: "lock.shield.fill", messageKey: "changelog.category.security"),
    ]

    var icon: String {
        row?.icon ?? "tag.fill"
    }

    var subtitle: String {
        row.map { #localized($0.messageKey) } ?? rawName
    }

    private var row: Row? {
        Self.rows.first { $0.key == rawName.lowercased() }
    }
}

extension ChangelogEntry {
    fileprivate init(from entry: Outline.Entry, category: Category?) {
        let detail = entry.detail.map(Self.strippingLeadingColon)

        if let emphasis = entry.emphasis {
            title = emphasis
            body = detail
        } else {
            title = detail ?? ""
            body = nil
        }

        icon = category?.icon ?? "checkmark.circle.fill"
        subtitle = category?.subtitle ?? ""
    }

    private static func strippingLeadingColon(_ text: String) -> String {
        var remainder = text
        while let first = remainder.first, first == ":" || first == "：" {
            remainder.removeFirst()
        }
        return remainder.trimmingCharacters(in: .whitespaces)
    }
}

public struct ChangelogEntry: Hashable, Sendable {
    public var icon: String
    public var title: String
    public var subtitle: String
    public var body: String?
}

public enum ChangelogHeading: Hashable, Sendable {
    case released(version: String)
    case unreleased
}

public struct ChangelogRelease: Hashable, Identifiable, Sendable {
    public var heading: ChangelogHeading
    public var entries: [ChangelogEntry]

    public var isReleased: Bool {
        if case .released = heading { true } else { false }
    }

    public var id: ChangelogHeading {
        heading
    }
}
