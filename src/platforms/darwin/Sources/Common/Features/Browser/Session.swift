public import Backend
public import Design
public import Foundation
public import Observation
public import Shared
public import SwiftUI
import Substrate

@Observable
@MainActor
public final class BrowserModel {
    public internal(set) var state = BrowserState()

    public var onDismissRequest: (() -> Void)?
    @ObservationIgnored public var modsPane: (@MainActor () -> AnyView)?

    public let settings: AppSettingsModel

    let archiveBackend: ArchiveBackendClient
    let mods: ModsClient
    let assistant: AssistantClient
    let entryIndex: EntryIndex.Client
    let installer: InstallApplicationClient
    let registry = TaskRegistry<RegistryKey>()

    @ObservationIgnored private var displayCache = Memoized<DisplayInput, KeyedArray<Entry>>()
    @ObservationIgnored private var treeCache = Memoized<TreeInput, TreeProjection>()
    @ObservationIgnored var queryCache = Memoized<QueryInput, BrowserQuery>()
    @ObservationIgnored var highlightTable = HighlightTable()

    private(set) var listingRevision = 0
    private(set) var listingIndexRevision = 0
    private(set) var treeRevision = 0
    var treePresentationRevision = 0
    var ranks = RankTable()
    private(set) var modsProjection = ModProjection()
    public private(set) var hasActiveMods = false

    @ObservationIgnored private var listingCache: (revision: Int, listing: Listing)?
    @ObservationIgnored private var listingBuildRevision = -1
    @ObservationIgnored private var treeBuildGeneration = 0
    @ObservationIgnored var assistantFilterGeneration = 0
    @ObservationIgnored var nameTable: Revisioned<[String]>?
    @ObservationIgnored private var totalSizeCache: Revisioned<UInt64?>?
    @ObservationIgnored private var nodeIndex: Revisioned<TreeProjection>?
    @ObservationIgnored private var expansionDefaultsCache: ExpansionDefaults?

    var stagedPreview: (id: ArchiveEntryID, url: URL)?
    var previewArchiveImage: Data?
    public private(set) var membership: Membership?

    public enum RegistryKey: Sendable {
        case listing
        case treeBuild
        case listingIndex
        case assistantFilter
        case install
        case searchRanks
        case rewrite
        case modsProjection
        case preview
    }

    public init(
        settings: AppSettingsModel,
        archiveBackend: ArchiveBackendClient = .liveValue,
        mods: ModsClient = .disabled,
        assistant: AssistantClient = .liveValue,
        entryIndex: EntryIndex.Client = .liveValue,
        installer: InstallApplicationClient = .liveValue,
    ) {
        self.settings = settings
        self.archiveBackend = archiveBackend
        self.mods = mods
        self.assistant = assistant
        self.entryIndex = entryIndex
        self.installer = installer
        state.windowPreferences = settings.browserExtension.value
        if settings.browserExtension.showsPreviewPane {
            state.previewSurfaces.insert(.pane)
        }
    }

    public var preferences: BrowserPreferences {
        state.windowPreferences
    }

    public var treeSyncRevision: Int {
        treeRevision
    }

    public var visibleTreeRevision: Int {
        treePresentationRevision
    }

    public var ranksSyncRevision: Int {
        ranks.revision
    }

    public var displayEntries: KeyedArray<Entry> {
        let query = activeQuery
        let input = DisplayInput(
            listingRevision: listingRevision,
            listingIndexRevision: listingIndexRevision,
            pathComponents: state.pathComponents,
            sortKey: state.sortKey,
            sortAscending: state.sortAscending,
            showsHiddenFiles: state.showsHiddenFiles,
            groupsDirectoriesFirst: preferences.groupsDirectoriesFirst,
            query: query,
            ranks: ranks.revision,
            mods: modsProjection.revision,
        )
        return displayCache.value(for: input) { input in
            Log.shared.meters.counter("browser.displayEntries.recompute").increment()
            return DisplayProjection.entries(
                listing: readyListing(input.listingRevision),
                fallback: state.allEntries,
                input: input,
                ranks: ranks,
                mods: modsProjection,
                now: Date(),
            )
        }
    }

    var visibleTreeNodes: [Node] {
        let input = TreeInput(
            revision: treeRevision,
            showsHiddenFiles: state.showsHiddenFiles,
            matcher: activeQuery.matcher,
        )
        return treeCache.value(for: input) { input in
            TreeProjection.make(
                roots: state.treeNodes,
                showsHiddenFiles: input.showsHiddenFiles,
                matcher: input.matcher,
            )
        }.nodes
    }

    func node(for id: ArchiveEntryID) -> Node? {
        if nodeIndex?.revision != treeRevision {
            nodeIndex = Revisioned(revision: treeRevision, value: TreeProjection(nodes: state.treeNodes))
        }
        return nodeIndex?.value.node(for: id)
    }

    public func defaultExpandedPaths(depth: Int) -> Set<String> {
        if let cache = expansionDefaultsCache, cache.revision == treeRevision, cache.depth == depth {
            return cache.paths
        }
        let paths = Set(
            Tree.expansionPlan(state.treeNodes, depth: depth) { !$0.children.isEmpty }.map(\.path),
        )
        expansionDefaultsCache = ExpansionDefaults(revision: treeRevision, depth: depth, paths: paths)
        return paths
    }

    public var totalUncompressedSize: UInt64? {
        if let cache = totalSizeCache, cache.revision == listingRevision {
            return cache.value
        }
        var total: UInt64? = 0
        for entry in state.allEntries where !entry.isDirectoryEntry {
            total = total.addingClamped(entry.size)
        }
        totalSizeCache = Revisioned(revision: listingRevision, value: total)
        return total
    }

    public var canEditEntries: Bool {
        state.format?.isEditableInArchive == true && !state.isRewriting
    }

    public func show(url: URL, format: Format) {
        resetPreview()
        let attempt: String? = state.archiveURL == url ? state.password : nil
        BrowserTransition.show(&state, url: url, format: format, password: attempt)
        membership = ArchiveLoader.membership(for: url)

        invalidateProjections()
        treeBuildGeneration += 1
        assistantFilterGeneration += 1
        ranks = RankTable(revision: ranks.revision + 1)
        hasActiveMods = false

        Logs.emit(
            "browser.archive.opened",
            category: .browser,
            level: .notice,
            fields: [
                "format": .text(format.rawValue),
                "encrypted": .flag(state.password != nil),
            ],
        )
        registry.cancel(.treeBuild)
        registry.cancel(.listingIndex)

        let listArchive = archiveBackend.listArchive
        let password = state.password
        let revision = listingRevision
        registry.spawn(.listing, priority: .utility) { [weak self] in
            do {
                let listing = try Logs.withSpan("browser.list", category: .browser) { _ in
                    try listArchive(format, url, password)
                }
                await self?.receiveListingResult(listing, url: url, revision: revision)
            } catch {
                Logs.emit(
                    "browser.list.failed",
                    category: .browser,
                    level: .error,
                    message: failure("list archive"),
                    error: error,
                )
                await self?.receiveListingFailure(error, revision: revision)
            }
        }
    }

    public func submitPassword(_ password: String) {
        state.password = password
        guard let url = state.archiveURL, let format = state.format else { return }

        show(url: url, format: format)
    }

    public func navigate(to components: [String]) {
        BrowserTransition.navigate(to: components, &state)
        discardPreview()
    }

    public func navigateUp() {
        BrowserTransition.navigateUp(&state)
        discardPreview()
    }

    public func select(_ entry: Entry?) {
        BrowserTransition.select(entry, &state)
        refreshPreview()
    }

    public func select(entries: [Entry]) {
        BrowserTransition.select(entries: entries, allowsMultipleSelection: preferences.allowsMultipleSelection, &state)
        refreshPreview()
    }

    public func selectAll() {
        BrowserTransition.selectAll(
            displayedEntries: Array(displayEntries),
            allowsMultipleSelection: preferences.allowsMultipleSelection,
            &state,
        )
        refreshPreview()
    }

    @discardableResult
    public func selectNextTitle(matching prefix: String) -> Bool {
        guard !prefix.isEmpty else { return false }

        let entries = Array(displayEntries)
        guard !entries.isEmpty else { return false }

        let start = entries.firstIndex { $0.id == state.selectedEntry?.id }.map { $0 + 1 } ?? 0
        for offset in 0 ..< entries.count {
            let entry = entries[(start + offset) % entries.count]
            guard entry.displayTitle.range(
                of: prefix,
                options: [.anchored, .caseInsensitive, .diacriticInsensitive],
            ) != nil else { continue }

            select(entry)
            return true
        }
        return false
    }

    public func open(_ entry: Entry) {
        BrowserTransition.open(entry, &state)
        discardPreview()
    }

    @discardableResult
    public func selectNeighbor(_ offset: Int) -> Int? {
        let entries = Array(displayEntries)
        guard !entries.isEmpty else { return nil }

        if let selected = state.selectedEntry {
            guard let index = entries.firstIndex(where: { $0.id == selected.id }) else { return nil }

            let target = min(max(index + offset, 0), entries.count - 1)
            select(entries[target])
            return target
        }

        let start = offset > 0 ? 0 : entries.count - 1
        select(entries[start])
        return start
    }

    public func showInspector() {
        state.inspectorPresented = true
    }

    public func dismissInspector() {
        state.inspectorPresented = false
    }

    public func togglePathBar() {
        state.showsPathBar.toggle()
    }

    public func setViewMode(_ mode: BrowserViewMode) {
        state.viewMode = mode
        BrowserTransition.clearSelection(&state)
        discardPreview()
        syncCurrentViewToDefaults()
        Logs.emit(
            "browser.viewMode.changed",
            category: .browser,
            level: .debug,
            fields: ["mode": .text(mode.rawValue)],
        )
    }

    public func setShowsHiddenFiles(_ shows: Bool) {
        state.showsHiddenFiles = shows
        BrowserTransition.clearSelection(&state)
        discardPreview()
        treePresentationRevision += 1
        syncCurrentViewToDefaults()
    }

    public func setShowsPreviewPane(_ shows: Bool) {
        if shows {
            state.previewSurfaces.insert(.pane)
        } else {
            state.previewSurfaces.remove(.pane)
        }
        state.windowPreferences.showsPreviewPane = shows
        if shows {
            refreshPreview()
        } else if !state.showsPreviewPanel {
            discardPreview()
        }
        syncCurrentViewToDefaults()
    }

    public func setShowsPreviewPanel(_ shows: Bool) {
        if shows {
            state.previewSurfaces.insert(.panel)
        } else {
            state.previewSurfaces.remove(.panel)
        }
        if shows {
            refreshPreview()
        } else if !state.showsPreviewPane {
            discardPreview()
        }
    }

    public func setPreviewPaneWidth(_ width: Double) {
        let clamped = BrowserPreferences.clampedPreviewPaneWidth(width)
        guard preferences.previewPaneWidth != clamped else { return }

        state.windowPreferences.previewPaneWidth = clamped
    }

    public func commitPreviewPaneWidth() {
        syncCurrentViewToDefaults()
    }

    public func updateSort(key: Sort.Key, ascending: Bool) {
        state.sortKey = key
        state.sortAscending = ascending
        rebuildTree()
        syncCurrentViewToDefaults()
        Logs.emit(
            "browser.sort.changed",
            category: .browser,
            level: .debug,
            fields: ["key": .text(key.rawValue), "ascending": .flag(ascending)],
        )
    }

    public func updatePreferences(_ update: (inout BrowserPreferences) -> Void) {
        let previous = preferences
        var updated = previous
        update(&updated)
        state.windowPreferences = updated

        if updated.groupsDirectoriesFirst != previous.groupsDirectoriesFirst {
            rebuildTree()
        }
        if updated.searchMatcher != previous.searchMatcher {
            rescanRanks()
            treePresentationRevision += 1
        }
        syncCurrentViewToDefaults()
    }

    public var usesCurrentViewAsDefault: Bool {
        settings.browserExtension.usesCurrentViewAsDefault
    }

    public func setUsesCurrentViewAsDefault(_ uses: Bool) {
        settings.browserExtension.usesCurrentViewAsDefault = uses
        syncCurrentViewToDefaults()
    }

    public func restoreDefaultColumnWidths() {
        updatePreferences { $0.columnWidths = [:] }
    }

    private func syncCurrentViewToDefaults() {
        guard settings.browserExtension.usesCurrentViewAsDefault else { return }

        let defaults = settings.browserExtension
        let window = preferences
        defaults.columnWidths = window.columnWidths
        defaults.iconSize = window.iconSize
        defaults.showsNameColumn = window.showsNameColumn
        defaults.showsSizeColumn = window.showsSizeColumn
        defaults.showsKindColumn = window.showsKindColumn
        defaults.showsModifiedColumn = window.showsModifiedColumn
        defaults.showsCompressedColumn = window.showsCompressedColumn
        defaults.groupsDirectoriesFirst = window.groupsDirectoriesFirst
        defaults.columnViewMinColumnWidth = window.columnViewMinColumnWidth
        defaults.outlineIndentationPerLevel = window.outlineIndentationPerLevel
        defaults.defaultExpansionDepth = window.defaultExpansionDepth
        defaults.hiddenItemDimmingOpacity = window.hiddenItemDimmingOpacity
        defaults.previewPaneWidth = window.previewPaneWidth
        defaults.allowsMultipleSelection = window.allowsMultipleSelection
        defaults.searchMatcher = window.searchMatcher
        defaults.entrySearchScope = window.entrySearchScope
        defaults.defaultViewMode = window.defaultViewMode
        defaults.defaultSortKey = window.defaultSortKey
        defaults.defaultSortAscending = window.defaultSortAscending
        defaults.showsHiddenFiles = window.showsHiddenFiles
        defaults.showsPreviewPane = window.showsPreviewPane
    }

    public func close() {
        resetPreview()
        onDismissRequest?()
    }

    public func dismissError() {
        BrowserTransition.dismissError(&state)
    }

    func receiveEntries(_ entries: consuming [StdKitListedEntry]) {
        BrowserTransition.receiveEntries(entries, &state)
        invalidateProjections()
        let listing = state.allEntries
        guard !listing.isEmpty else {
            treeBuildGeneration += 1
            registry.cancel(.treeBuild)
            hasActiveMods = false
            rescanRanks()
            return
        }

        rebuildTree()
        rescanRanks()
        projectMods(entries: listing)
    }

    private func receiveListingResult(_ listing: [StdKitListedEntry], url: URL, revision: Int) async {
        guard revision == listingRevision else { return }

        await indexEntries(url: url, listing: listing)
        guard revision == listingRevision else {
            Log.shared.meters.counter("browser.listing.superseded").increment()
            return
        }

        receiveEntries(listing)
    }

    private func receiveListingFailure(_ error: any Error, revision: Int) {
        guard revision == listingRevision else { return }

        receiveListingFailed(error)
    }

    private func indexEntries(url: URL, listing: [StdKitListedEntry]) async {
        let index = entryIndex
        let records = listing.map {
            EntryIndex.Record(
                path: $0.name,
                name: $0.name.split(separator: "/").last.map(String.init) ?? $0.name,
                isDirectory: $0.isDirectory == true,
                size: $0.size,
                modified: $0.modificationTime,
            )
        }
        await index.index(url, records)
    }

    private func receiveListingFailed(_ error: any Error) {
        BrowserTransition.receiveListingFailed(error, &state)
        invalidateProjections()
        treeBuildGeneration += 1
        registry.cancel(.treeBuild)
        registry.cancel(.listingIndex)
        ranks = RankTable(revision: ranks.revision + 1)
        hasActiveMods = false
    }

    func receiveTree(_ nodes: [Node], generation: Int) {
        guard generation == treeBuildGeneration else { return }

        BrowserTransition.receiveTree(nodes, &state)
        treeRevision += 1
        treePresentationRevision += 1
    }

    private func rebuildTree() {
        let entries = state.allEntries
        let sortKey = state.sortKey
        let sortAscending = state.sortAscending
        let groupsDirectoriesFirst = preferences.groupsDirectoriesFirst
        treeBuildGeneration += 1
        let generation = treeBuildGeneration
        registry.spawn(.treeBuild, priority: .utility) { [weak self] in
            let nodes = Listing(from: entries).nodes(
                sort: NodeSorting.comparator(
                    key: sortKey,
                    ascending: sortAscending,
                    groupsDirectoriesFirst: groupsDirectoriesFirst,
                ),
            )
            await self?.receiveTree(nodes, generation: generation)
        }
    }

    private func invalidateProjections() {
        listingRevision += 1
        listingIndexRevision = 0
        listingCache = nil
        listingBuildRevision = -1
        nameTable = nil
        totalSizeCache = nil
        nodeIndex = nil
        treeRevision += 1
        treePresentationRevision += 1
        modsProjection = ModProjection(revision: modsProjection.revision + 1)
    }

    private func readyListing(_ revision: Int) -> Listing? {
        if let listingCache, listingCache.revision == revision {
            return listingCache.listing
        }
        if listingBuildRevision != revision {
            listingBuildRevision = revision
            let entries = state.allEntries
            registry.spawn(.listingIndex, priority: .utility) { [weak self] in
                let listing = Listing(from: entries)
                await self?.receiveListing(revision: revision, listing: listing)
            }
        }
        return nil
    }

    private func receiveListing(revision: Int, listing: Listing) {
        guard revision == listingRevision else { return }

        listingCache = (revision, listing)
        listingIndexRevision = revision
    }

    private func projectMods(entries: [StdKitListedEntry]) {
        let mods = mods
        let format = state.format
        let pathComponents = state.pathComponents
        let revision = listingRevision
        let archiveURL = state.archiveURL
        registry.spawn(.modsProjection, priority: .utility) { [weak self] in
            let active = await mods.ready()
            let archive = active
                ? Self.archiveAccess(url: archiveURL, format: format, entries: entries)
                : nil
            let result = await mods.listing(ModsClient.ListingRequest(
                format: format?.rawValue ?? "",
                pathComponents: pathComponents,
                entries: entries,
                archive: archive,
                listingRevision: revision,
            ))
            await self?.receiveModProjection(result, revision: revision, active: active)
        }
    }

    nonisolated private static func archiveAccess(
        url: URL?,
        format: Format?,
        entries: [StdKitListedEntry],
    ) -> ModsClient.ArchiveAccess? {
        guard let url, let format,
              let source = try? url.archiveInputData(execution: .shared)
        else { return nil }

        let client = StdKitClient()
        return ModsClient.ArchiveAccess(
            info: { (format.rawValue, entries.count) },
            read: { ordinal, offset, length in
                do {
                    let data = try client.readEntry(
                        format,
                        source: source,
                        ordinal: UInt64(ordinal),
                        expectedSize: nil,
                        execution: .shared,
                    )
                    let lower = min(max(offset, 0), data.count)
                    let upper = min(lower + max(length, 0), data.count)
                    return .success(data.subdata(in: lower ..< upper))
                } catch let error as StdKitError {
                    return .failure(error)
                } catch {
                    return .failure(.internalFailure("The archive read failed."))
                }
            },
        )
    }

    private func receiveModProjection(_ result: ModsClient.ListingResult, revision: Int, active: Bool) {
        guard revision == listingRevision else { return }

        hasActiveMods = active
        let decisions: [ArchiveEntryID: ModsClient.Decision] = switch result {
        case .unavailable:
            [:]

        case let .projected(decisions):
            decisions
        }
        modsProjection = ModProjection(decisions: decisions, revision: modsProjection.revision + 1)
    }

    public func teardown() {
        resetPreview()
        assistantFilterGeneration += 1
        treeBuildGeneration += 1
        listingRevision += 1
        registry.cancel(.preview)
        registry.cancel(.treeBuild)
        registry.cancel(.listing)
        registry.cancel(.listingIndex)
        registry.cancel(.assistantFilter)
        registry.cancel(.searchRanks)
        registry.cancel(.modsProjection)
        registry.cancel(.install)
        registry.cancel(.rewrite)
    }
}

extension BrowserModel: Identifiable {
    public var id: ObjectIdentifier {
        ObjectIdentifier(self)
    }
}

extension BrowserModel: ErrorPresenting {
    public var presentedError: OperationError? {
        state.errors.current
    }
}

extension BrowserModel {
    public func requestDeletion(_ entry: Entry) {
        BrowserTransition.requestDeletion(entry, &state)
    }

    public func cancelDeletion() {
        BrowserTransition.cancelDeletion(&state)
    }

    public func requestRename(_ entry: Entry) {
        BrowserTransition.requestRename(entry, &state)
    }

    public func cancelRename() {
        BrowserTransition.cancelRename(&state)
    }

    public func deleteEntry(_ entry: Entry) {
        performEdit(.delete(path: entry.path))
    }

    public func renameEntry(_ entry: Entry, to path: String) {
        performEdit(.rename(path: entry.path, to: path))
    }

    private func performEdit(_ edit: ArchiveEdit) {
        guard !state.isRewriting,
              let archiveURL = state.archiveURL,
              let format = state.format
        else { return }

        let editArchive = archiveBackend.editArchive
        let password = state.password
        BrowserTransition.beginRewrite(&state)
        resetPreview()
        let revision = listingRevision
        registry.spawn(.rewrite, priority: .userInitiated) { [weak self] in
            do {
                let listing = try await Logs.withSpan("browser.edit", category: .browser) { _ in
                    try await editArchive(format, archiveURL, password, [edit])
                }
                await self?.receiveEditedEntries(listing, revision: revision)
            } catch {
                Logs.emit(
                    "browser.edit.failed",
                    category: .browser,
                    level: .error,
                    message: failure("edit archive"),
                    error: error,
                )
                await self?.receiveEditFailed(error, revision: revision)
            }
        }
    }

    private func receiveEditedEntries(_ entries: [StdKitListedEntry], revision: Int) {
        guard revision == listingRevision else { return }

        BrowserTransition.endRewrite(&state)
        receiveEntries(entries)
    }

    private func receiveEditFailed(_ error: any Error, revision: Int) {
        guard revision == listingRevision else { return }

        BrowserTransition.endRewrite(&state)
        BrowserTransition.noteEditFailed(error, &state)
    }
}

public enum InstallStaging {
    public static let directoryPrefix = "transform-install-"
    public static let orphanLifetime: TimeInterval = 86_400

    @discardableResult
    public static func sweepOrphans(now: Date = Date()) -> Int {
        let swept = StaleFiles.remove(
            in: Temporary.directory(),
            matchingPrefix: directoryPrefix,
            olderThan: now.addingTimeInterval(-orphanLifetime),
            directoriesOnly: true,
        )
        if swept > 0 {
            Log.shared.meters.counter("browser.install.orphansSwept").increment(by: Int64(swept))
            Logs.emit(
                "browser.install.orphansSwept",
                category: .browser,
                level: .debug,
                message: "Reclaimed install staging directories left by dead processes.",
                fields: ["count": .integer(Int64(swept))],
            )
        }
        return swept
    }
}

#if canImport(AppKit)
    import AppKit
    import Macros

    public enum InstallError: Error, LocalizedError, Sendable {
        case missingBundle
        case alreadyInstalled

        public var errorDescription: String? {
            switch self {
            case .missingBundle:
                "The application bundle was not found after extraction."

            case .alreadyInstalled:
                "An item with this name already exists in Applications."
            }
        }
    }

    @Client
    public struct InstallApplicationClient: Sendable {
        public var install: @Sendable (_ stagedBundle: URL) async throws -> URL
    }

    extension InstallApplicationClient {
        public static let liveValue = Self { bundle in
            let fileManager = FileManager.default
            let target = URL(filePath: "/Applications", directoryHint: .isDirectory)
                .appending(path: bundle.lastPathComponent, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: bundle.fileSystemPath) else {
                throw InstallError.missingBundle
            }
            guard !fileManager.fileExists(atPath: target.fileSystemPath) else {
                throw InstallError.alreadyInstalled
            }

            try fileManager.copyItem(at: bundle, to: target)
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([target])
            }
            return target
        }
    }

#else
    public struct InstallApplicationClient: Sendable {
        public var install: @Sendable (_ stagedBundle: URL) async throws -> URL

        public static let liveValue = Self { _ in URL(filePath: "/") }
    }
#endif

extension BrowserModel {
    public func installApplication(_ entry: Entry) {
        #if canImport(AppKit)
            guard entry.isApplicationBundle,
                  let archiveURL = state.archiveURL,
                  let format = state.format
            else { return }

            let execute = archiveBackend.execute
            let password = state.password
            let install = installer.install
            let execution = Execution.from(settings.execution.value)
            registry.spawn(.install, priority: .userInitiated) { [weak self] in
                do {
                    try await Logs.withSpan("browser.install", category: .browser) { _ in
                        let fileManager = FileManager.default
                        let staging = Temporary.directory()
                            .appending(
                                path: InstallStaging.directoryPrefix.appending(UUID().uuidString),
                                directoryHint: .isDirectory,
                            )
                        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                        defer { try? fileManager.removeItem(at: staging) }

                        var options = ArchiveOperationOptions()
                        options.zipExtraction.password = password
                        _ = try await execute(
                            .unarchive(
                                format: format,
                                source: archiveURL,
                                destination: staging,
                                options: options,
                                execution: execution,
                            ),
                            nil,
                            nil,
                        )

                        let bundle = staging.appending(
                            path: entry.path,
                            directoryHint: entry.isDirectory ? .isDirectory : .notDirectory,
                        )
                        let stagedRoot = staging.standardizedFileURL.fileSystemPath
                        let normalizedBundle = bundle.standardizedFileURL.fileSystemPath
                        guard bundle.pathExtension == "app",
                              Path(stagedRoot)?.contains(normalizedBundle) == true
                        else {
                            throw InstallError.missingBundle
                        }

                        _ = try await install(bundle)
                    }
                } catch {
                    Logs.emit(
                        "browser.install.failed",
                        category: .browser,
                        level: .error,
                        message: failure("install application"),
                        error: error,
                    )
                    await self?.receiveInstallFailed(error)
                }
            }
        #endif
    }

    #if canImport(AppKit)
        private func receiveInstallFailed(_ error: any Error) {
            let message = (error as? InstallError)?.errorDescription ?? error.localizedDescription
            BrowserTransition.noteInstallFailed(&state, message: message)
        }
    #endif
}

private struct ExpansionDefaults {
    var revision: Int
    var depth: Int
    var paths: Set<String>
}
