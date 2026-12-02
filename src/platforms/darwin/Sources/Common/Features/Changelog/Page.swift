public import SwiftUI
import Design
import Macros
import Shared

public struct ChangelogBrowser: View {
    @State private var loader = ChangelogLoader()

    public init() {}

    public var body: some View {
        LoadableContent(
            loader.state,
            retryTitleKey: "changelog.retry",
            retryIdentifier: "changelog.retry",
            failureTitle: { _ in #localized("changelog.loadFailed") },
            onRetry: { loader.load() },
        ) { releases in
            ChangelogListView(releases: releases)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            loader.load()
        }
    }
}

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
                    Text(verbatim: release.heading.title)
                }
            }
        }
        .groupedForm()
    }
}

extension ChangelogHeading {
    fileprivate var title: String {
        switch self {
        case let .released(version):
            #localized("changelog.version", version)

        case .unreleased:
            #localized("changelog.unreleased")
        }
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
