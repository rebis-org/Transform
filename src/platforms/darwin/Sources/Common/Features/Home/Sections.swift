public import SwiftUI
package import Backend
package import Shared
import Design
import Macros
import UniformTypeIdentifiers

#if canImport(AppKit)
    import AppKit
#endif

package struct DropZoneSection: View {
    @State private var isTargeted = false
    @State private var showSuccessCheckmark = false
    let onOpenURLs: ([URL]) -> Void
    var onTap: (() -> Void)?

    package init(
        onOpenURLs: @escaping ([URL]) -> Void,
        onTap: (() -> Void)? = nil,
    ) {
        self.onOpenURLs = onOpenURLs
        self.onTap = onTap
    }

    package var body: some View {
        WorkbenchCard {
            VStack(spacing: Dimensions.Layout.small) {
                Image(systemName: showSuccessCheckmark ? "checkmark" : "arrow.down.to.line")
                    .accessibilityHidden(true)
                    .font(.body)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
                    .symbolEffectBounceIfAllowed(value: isTargeted)
                    .symbolReplaceTransitionIfAllowed()

                Text(#localized(prompt))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(isTargeted ? Color.accentColor : .primary)
            }
            #if !canImport(AppKit)
            .contentShape(Rectangle())
            .onTapGesture {
                onTap?()
            }
            .accessibilityAddTraits(.isButton)
            #endif
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, Dimensions.Layout.spacious)
            .background(
                RoundedRectangle(cornerRadius: Dimensions.Radius.card, style: .continuous)
                    .fill(isTargeted ? Wash.active.opacity(Wash.opacity) : .clear),
            )
            .contentShape(Rectangle())
        }
        .overlay(
            RoundedRectangle(cornerRadius: Dimensions.Radius.card, style: .continuous)
                .strokeBorder(
                    Color.secondary.opacity(0.5),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]),
                ),
        )
        .animation(Motion.present.respectingReduceMotion, value: isTargeted)
        .modifier(FileDropHandler(
            isTargeted: $isTargeted,
            onOpenURLs: onOpenURLs,
            onDropBegan: { showSuccessCheckmark = false },
            onResolved: {
                showSuccessCheckmark = true
                try? await Task.sleep(for: .seconds(0.3))
                showSuccessCheckmark = false
            },
        ))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.dropZone")
        .accessibilityLabel(#localized(prompt))
    }

    private var prompt: String {
        #if canImport(AppKit)
            "home.dropFiles"
        #else
            "home.tapChooseFiles"
        #endif
    }
}

package struct ArchiveSearchSection: View {
    static let displayLimit = 50
    static let fetchLimit = 100

    let scope: EntrySearchScope
    let scopeArchives: [URL]
    let tuning: SearchTuning
    let archiveCount: @Sendable () async -> Int
    let scopedSearch: @Sendable (String, Int, [String]?) async -> EntryIndex.SearchOutcome
    let onOpen: (URL) -> Void
    @State private var query = ""
    @State private var results: [EntryIndex.Hit] = []
    @State private var indexedArchiveCount = 0
    @State private var invalidQuery = false

    package init(
        scope: EntrySearchScope,
        scopeArchives: [URL],
        tuning: SearchTuning,
        archiveCount: @escaping @Sendable () async -> Int,
        scopedSearch: @escaping @Sendable (String, Int, [String]?) async -> EntryIndex.SearchOutcome,
        onOpen: @escaping (URL) -> Void,
    ) {
        self.scope = scope
        self.scopeArchives = scopeArchives
        self.tuning = tuning
        self.archiveCount = archiveCount
        self.scopedSearch = scopedSearch
        self.onOpen = onOpen
    }

    private var activeArchivePaths: [String]? {
        switch scope {
        case .allIndexed:
            nil

        case .recentsOnly:
            scopeArchives.map(\.path)
        }
    }

    private var searchedArchiveCount: Int {
        switch scope {
        case .allIndexed:
            indexedArchiveCount

        case .recentsOnly:
            scopeArchives.count
        }
    }

    private var groupedResults: [SearchHitGroup] {
        var groups: [SearchHitGroup] = []
        for hit in results {
            if let index = groups.lastIndex(where: { $0.archive == hit.archive }) {
                groups[index].hits.append(hit)
            } else {
                groups.append(SearchHitGroup(archive: hit.archive, hits: [hit]))
            }
        }
        return groups
    }

    struct SearchHitGroup: Sendable {
        var archive: URL
        var hits: [EntryIndex.Hit]
    }

    package var body: some View {
        WorkbenchCard {
            VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
                CardHeader(#localized("home.searchArchives"), systemImage: "magnifyingglass")

                TextField(#localized("home.searchArchivesPrompt"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("home.archiveSearch")

                if !query.isEmpty {
                    if invalidQuery {
                        EmptyState(
                            title: #localized("home.searchInvalidQuery"),
                            explanation: #localized("home.searchInvalidQueryHint"),
                        )
                        .padding(.vertical, Dimensions.Layout.section)
                    } else if results.isEmpty {
                        EmptyState(
                            title: #localized("home.searchNoResults", query),
                            explanation: #localized("home.searchNoResultsHint"),
                        )
                        .padding(.vertical, Dimensions.Layout.section)
                    } else {
                        LazyVStack(spacing: Dimensions.Layout.medium) {
                            ForEach(groupedResults, id: \.archive) { group in
                                VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
                                    Text(group.archive.lastPathComponent)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .help(Text(verbatim: group.archive.fileSystemPath))
                                        .padding(.leading, Dimensions.Layout.base)
                                    LazyVStack(spacing: 0) {
                                        ForEach(group.hits) { hit in
                                            Button {
                                                onOpen(hit.archive)
                                            } label: {
                                                ListRow(
                                                    hoverHighlight: true,
                                                    padding: EdgeInsets(
                                                        top: Dimensions.Row.verticalInset,
                                                        leading: Dimensions.Layout.base,
                                                        bottom: Dimensions.Row.verticalInset,
                                                        trailing: Dimensions.Layout.base,
                                                    ),
                                                    icon: {
                                                        Image(systemName: hit.isDirectory ? "folder" : "doc")
                                                            .accessibilityHidden(true)
                                                            .frame(width: Dimensions.Row.iconColumn, height: Dimensions.Row.iconColumn)
                                                    },
                                                    title: {
                                                        Text(ArchivePath.name(of: hit.entryPath))
                                                            .foregroundStyle(.primary)
                                                            .lineLimit(1)
                                                    },
                                                    caption: {
                                                        Text(Self.parentPath(hit))
                                                            .font(.caption)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    },
                                                )
                                            }
                                            .buttonStyle(.pressable)
                                            .accessibilityIdentifier("home.archiveSearchResult")
                                            .help(Text(verbatim: hit.entryPath))
                                        }
                                    }
                                    .padding(Dimensions.Layout.small)
                                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
                    }
                }

                Text(#localized("home.searchScopeLld", Int64(searchedArchiveCount)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: QueryKey(query: query, tuning: tuning)) {
            let term = query
            indexedArchiveCount = await archiveCount()
            guard !term.isEmpty else {
                results = []
                return
            }

            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }

            switch await scopedSearch(term, Self.fetchLimit, activeArchivePaths) {
            case let .hits(hits):
                guard !Task.isCancelled else { return }

                invalidQuery = false
                results = Array(
                    ArchiveSearchRanking.ranked(hits, query: term, tuning: tuning).prefix(Self.displayLimit),
                )

            case .invalidQuery:
                guard !Task.isCancelled else { return }

                invalidQuery = true
                results = []
            }
        }
    }

    private struct QueryKey: Equatable {
        let query: String
        let tuning: SearchTuning
    }

    private static func parentPath(_ hit: EntryIndex.Hit) -> String {
        let components = hit.entryPath.split(separator: "/").dropLast()
        return components.isEmpty ? hit.entryPath : components.joined(separator: "/")
    }
}

enum ArchiveSearchRanking {
    static func ranked(
        _ hits: [EntryIndex.Hit],
        query: String,
        tuning: SearchTuning = .standard,
    ) -> [EntryIndex.Hit] {
        let matcher = BrowserSearchMatcher(query: query, mode: .fuzzy, tuning: tuning)
        guard !matcher.isEmpty, hits.count > 1 else { return hits }

        let names = hits.map { ArchivePath.name(of: $0.entryPath) }
        let raw = matcher.scores(for: names + hits.map(\.entryPath))

        let penalty = tuning.depth.coefficient
        let scores: [Double?] = hits.indices.map { index in
            guard let score = raw[index] ?? raw[hits.count + index] else { return nil }

            return max(0, score - penalty * Double(separatorCount(of: hits[index])))
        }
        return BrowserSearchMatcher.ranked(hits, scores: scores)
    }

    private static func separatorCount(of hit: EntryIndex.Hit) -> Int {
        hit.entryPath.reduce(0) { $1 == "/" ? $0 + 1 : $0 }
    }
}

@MemberwiseInit(access: "package")
package struct RecentArchivesSection: View {
    package let recents: KeyedArray<RecentArchive>
    let metadata: [URL: RecentArchiveMetadata]
    let onOpen: (URL) -> Void
    let onClear: () -> Void
    var onCreateSample: (() -> Void)?

    @State private var confirmsClear: Bool = false

    package var body: some View {
        WorkbenchCard {
            VStack(alignment: .leading, spacing: Dimensions.Layout.spacious) {
                CardHeader(#localized("home.recent"), systemImage: "clock.arrow.circlepath") {
                    if !recents.isEmpty {
                        Button(#localized("common.clear")) {
                            confirmsClear = true
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("home.clearRecents")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                .alert(#localized("home.clearRecentArchives"), isPresented: $confirmsClear) {
                    Button(#localized("common.clear"), role: .destructive) { onClear() }
                        .accessibilityIdentifier("home.clearRecentArchives.confirm")
                    Button(#localized("common.cancel"), role: .cancel) {}
                        .accessibilityIdentifier("home.clearRecentArchives.cancel")
                }

                if recents.isEmpty {
                    Spacer(minLength: 0)

                    EmptyState(title: #localized("home.recentArchives"), explanation: #localized("home.archivesOpenAppearQuickAccess"), actionTitle: onCreateSample == nil ? nil : #localized("home.createSampleArchive"), action: onCreateSample)

                    Spacer(minLength: 0)
                } else {
                    VStack(spacing: 0) {
                        ForEach(recents) { recent in
                            RecentArchiveRow(
                                url: recent.url,
                                metadata: metadata[recent.url],
                                onOpen: onOpen,
                            )
                            .equatable()

                            if recent.id != recents.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

@MemberwiseEquatable
package struct RecentArchiveRow: View, Equatable {
    let url: URL
    let metadata: RecentArchiveMetadata?
    @EqualityExcluded let onOpen: (URL) -> Void

    package var body: some View {
        let content = Self.chromeContent(url: url, metadata: metadata)

        Button {
            onOpen(url)
        } label: {
            ListRow(
                hoverHighlight: true,
                padding: EdgeInsets(
                    top: Dimensions.Row.verticalInset,
                    leading: Dimensions.Layout.base,
                    bottom: Dimensions.Row.verticalInset,
                    trailing: Dimensions.Layout.base,
                ),
                icon: {
                    Image(systemName: "doc.zipper")
                        .accessibilityHidden(true)
                        .frame(width: Dimensions.Row.iconColumn, height: Dimensions.Row.iconColumn)
                },
                title: {
                    Text(content.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                },
                caption: {
                    if let caption = content.caption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                },
                trailing: {
                    if let value = content.trailingValue {
                        Text(value)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                },
            )
        }
        .buttonStyle(.pressable)
        .help(Text(verbatim: url.fileSystemPath))
        .accessibilityIdentifier("home.recentArchive")
        .accessibilityLabel(Text(#localized("accessibility.openRecentArchive", url.lastPathComponent, parentFolderLabel)))
        .accessibilityHint(#localized("accessibility.opensThisArchive"))
    }

    static func chromeContent(url: URL, metadata: RecentArchiveMetadata?) -> ListRowModel {
        ListRowModel(
            title: url.lastPathComponent,
            caption: metadata?.modificationDate.map(Formatting.relativeDate)
                ?? parentLabel(for: url),
            trailingValue: metadata?.size.map(Formatting.byteCount),
        )
    }

    private static func parentLabel(for url: URL) -> String {
        abbreviateHome(in: url.deletingLastPathComponent().path)
    }

    private var parentFolderLabel: String {
        Self.parentLabel(for: url)
    }
}

package func abbreviateHome(in path: String) -> String {
    guard let pw = unsafe getpwuid(getuid()) else { return path }

    let home = unsafe String(cString: pw.pointee.pw_dir)
    let prefix = home.hasSuffix("/") ? home : home + "/"
    guard !home.isEmpty, path == home || path.hasPrefix(prefix) else { return path }

    return "~" + path.dropFirst(home.count)
}
