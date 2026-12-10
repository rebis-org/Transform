public import Observation
public import Shared
public import SwiftUI
import Design
import Foundation
import Macros
import Markup

@MemberwiseInit
public struct ChangelogListView: View {
    let releases: [ChangelogRelease]

    public var body: some View {
        Form {
            ForEach(releases) { release in
                Section {
                    ForEach(Array(release.entries.enumerated()), id: \.offset) { _, entry in
                        ChangelogEntryRow(entry: entry)
                    }
                } header: {
                    Text(changelogHeadingText(release))
                }
            }
        }
        .groupedForm()
    }
}

struct ChangelogEntryRow: View {
    let entry: ChangelogEntry

    var body: some View {
        ListRow(
            iconSpacing: Dimensions.Layout.base,
            captionSpacing: Dimensions.Layout.hairline,
            icon: {
                Image(systemName: entry.icon)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            },
            title: {
                Text(verbatim: entry.title)
                    .font(.body)
            },
            caption: {
                if !entry.subtitle.isEmpty {
                    Text(verbatim: entry.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let body = entry.body, !body.isEmpty {
                    Text(verbatim: body)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            },
        )
        .accessibilityElement(children: .combine)
    }
}

func changelogHeadingText(_ release: ChangelogRelease) -> String {
    switch release.heading {
    case let .released(version):
        #localized("changelog.version", version)

    case .unreleased:
        #localized("changelog.unreleased")
    }
}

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
        guard state != .loading, !isLoaded else { return }

        state = .loading
        guard let url = Bundle.module.url(forResource: "NEWS", withExtension: "md") else {
            state = .failed(.missingResource)
            return
        }

        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let parsed = try ChangelogOutline.releases(from: text)
            state = .loaded(parsed)
        } catch let error as ChangelogError {
            state = .failed(error)
        } catch {
            state = .failed(.parsingFailed)
        }
    }

    private var isLoaded: Bool {
        if case .loaded = state { return true }

        return false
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
                var entries: [ChangelogEntry] = []
                for entry in section.entries {
                    entries.append(ChangelogEntry(from: entry, category: nil))
                }
                for subsection in section.subsections where subsection.level == 3 {
                    let category = Category(rawName: subsection.title)
                    for entry in subsection.entries {
                        entries.append(ChangelogEntry(from: entry, category: category))
                    }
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

    var key: String {
        rawName.lowercased()
    }

    var icon: String {
        switch key {
        case "added":
            "plus.circle.fill"

        case "changed":
            "arrow.triangle.2.circlepath"

        case "deprecated":
            "exclamationmark.triangle.fill"

        case "removed":
            "trash.fill"

        case "fixed":
            "wrench.fill"

        case "security":
            "lock.shield.fill"

        default:
            "tag.fill"
        }
    }

    var subtitle: String {
        switch key {
        case "added":
            #localized("changelog.category.added")

        case "changed":
            #localized("changelog.category.changed")

        case "deprecated":
            #localized("changelog.category.deprecated")

        case "removed":
            #localized("changelog.category.removed")

        case "fixed":
            #localized("changelog.category.fixed")

        case "security":
            #localized("changelog.category.security")

        default:
            rawName
        }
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
