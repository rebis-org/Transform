import AppKit
import AquaApp
import Backend
import Browser
import Design
import Home
import Shared
import Substrate

@MainActor
final class AquaSpotlightController: NSWindowController, NSWindowDelegate {
    let app: AquaAppModel
    private let dispatch: (SpotlightSubject) -> Void
    private let usage = SpotlightUsage.shared

    private var panel: AquaSpotlightPanel?
    private var content: AquaSpotlightView?
    private var rows: [SpotlightRow] = []
    private var hits: [SpotlightRow] = []
    private var scope: SpotlightScope = .all
    private var query = ""
    private var revision = 0
    private var session = 0

    private let ranking = TaskRegistry<RankingKey>()

    private enum RankingKey: Hashable, Sendable { case query, entries }

    private weak var sourceWindow: NSWindow?

    private static let entryLimit = 20_000

    init(app: AquaAppModel, dispatch: @escaping (SpotlightSubject) -> Void) {
        self.app = app
        self.dispatch = dispatch
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        if let panel, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            content?.focusField()
            return
        }
        sourceWindow = NSApp.keyWindow

        session += 1
        rows = menuRows() + archiveRows()
        hits = []
        scope = .all
        query = ""

        let panel = panel ?? makePanel()
        self.panel = panel
        content?.prepare(scope: scope)
        search()
        buildEntryRows()

        panel.isActivatingResult = false
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        content?.focusField()
    }

    func windowWillClose(_: Notification) {
        ranking.cancel(.query)
        ranking.cancel(.entries)
    }

    private func makePanel() -> AquaSpotlightPanel {
        let panel = AquaSpotlightPanel(
            contentRect: NSRect(
                x: 0, y: 0,
                width: Dimensions.Spotlight.width,
                height: Dimensions.Spotlight.fieldHeight
                    + Dimensions.Spotlight.emptyStateHeight
                    + Dimensions.Spotlight.footerHeight,
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        configure(panel)
        installContent(in: panel)
        return panel
    }

    private func configure(_ panel: AquaSpotlightPanel) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
    }

    private func installContent(in panel: AquaSpotlightPanel) {
        let content = AquaSpotlightView(frame: panel.contentLayoutRect)
        content.autoresizingMask = [.width, .height]
        content.onQueryChange = { [weak self] query in
            self?.query = query
            self?.search()
        }
        content.onActivate = { [weak self] id in
            self?.activate(id)
        }
        content.onScopeChange = { [weak self] scope in
            self?.select(scope)
        }
        content.onCycleScope = { [weak self] step in
            self?.cycle(step)
        }
        self.content = content
        panel.contentView = content
        content.hostPanel = panel

        panel.onDismiss = { [weak self] in
            guard let self else { return }

            ranking.cancel(.query)
            ranking.cancel(.entries)
            sourceWindow?.makeKeyAndOrderFront(nil)
        }
        panel.onScopeKey = { [weak self] scope in
            guard let self, let scope, panel.isVisible, !panel.isActivatingResult else { return false }

            select(scope)
            return true
        }
    }

    private func position(_ panel: NSPanel) {
        guard let screen = (sourceWindow?.screen ?? NSScreen.main)?.visibleFrame else { return }

        let origin = NSPoint(
            x: screen.midX - Dimensions.Spotlight.width / 2,
            y: screen.maxY - screen.height * Dimensions.Spotlight.topInsetRatio - panel.frame.height,
        )
        panel.setFrame(
            NSRect(
                origin: origin,
                size: NSSize(width: Dimensions.Spotlight.width, height: panel.frame.height),
            ),
            display: false,
        )
    }

    private func resize(_ panel: NSPanel, height: CGFloat) {
        guard abs(panel.frame.height - height) > 0.5 else { return }

        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size.height = height

        guard panel.isVisible else {
            panel.setFrame(frame, display: true)
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Dimensions.Spotlight.resizeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func select(_ scope: SpotlightScope) {
        content?.focusField()
        guard scope != self.scope else { return }

        self.scope = scope
        content?.setScope(scope)
        search()
    }

    private func cycle(_ step: Int) {
        let count = SpotlightScope.allCases.count
        let digit = ((scope.rawValue + step) % count + count) % count
        guard let next = SpotlightScope(rawValue: digit) else { return }

        select(next)
    }

    private func search() {
        revision += 1
        let revision = revision
        let matcher = BrowserSearchMatcher(
            query: query,
            mode: .automatic,
            tuning: app.appSettings.searchTuning,
        )

        guard !matcher.isEmpty, rows.count >= BrowserSearchMatcher.concurrentThreshold else {
            apply(
                SpotlightRanking.rank(rows, scope: scope, matcher: matcher, boosts: usage.snapshot()),
                revision: revision,
            )
            return
        }

        let rows = rows
        let scope = scope
        let boosts = usage.snapshot()
        ranking.spawn(.query, priority: .userInitiated) { [weak self] in
            let ranked = await SpotlightRanking.rank(
                rows,
                scope: scope,
                matcher: matcher,
                boosts: boosts,
            )
            guard !Task.isCancelled else { return }

            await self?.apply(ranked, revision: revision)
        }
    }

    private func apply(_ hits: [SpotlightRow], revision: Int) {
        guard revision == self.revision else { return }

        self.hits = hits
        guard let content else { return }

        let height = content.update(
            hits: hits,
            query: query,
            archiveTitle: archiveTitle,
            empty: emptyState,
        )
        guard let panel else { return }

        resize(panel, height: height)
    }

    private var archiveTitle: String? {
        app.browserExtension?.state.archiveURL?.lastPathComponent
    }

    private var emptyState: AquaSpotlightEmpty {
        guard query.isEmpty, scope == .entries else { return .noMatch }

        return archiveTitle == nil ? .noArchive : .noEntries
    }

    private func activate(_ id: String) {
        guard let hit = hits.first(where: { $0.id == id }), let panel, !panel.isActivatingResult else {
            NSSound.beep()
            return
        }

        panel.isActivatingResult = true
        panel.orderOut(nil)
        panel.isActivatingResult = false
        if hit.kind == .command {
            usage.record(hit.id)
        }
        dispatch(hit.subject)
    }

    private func buildEntryRows() {
        guard let browser = app.browserExtension, let archive = browser.state.archiveURL else { return }

        let archiveName = archive.lastPathComponent
        let entries = Array(browser.state.allEntries.prefix(Self.entryLimit))
        let session = session
        ranking.spawn(.entries, priority: .userInitiated) { [weak self] in
            let rows = entries.map { Self.entryRow($0, archiveName: archiveName) }
            await self?.appendEntryRows(rows, session: session)
        }
    }

    private func appendEntryRows(_ entryRows: [SpotlightRow], session: Int) {
        guard session == self.session else { return }

        rows += entryRows
        search()
    }

    nonisolated private static func entryRow(_ entry: StdKitListedEntry, archiveName: String) -> SpotlightRow {
        let parts = entry.name.split(separator: "/")
        let folder = parts.dropLast().joined(separator: " \u{203A} ")
        return SpotlightRow(
            id: "entry:\(entry.name)",
            kind: .entry,
            title: parts.last.map(String.init) ?? entry.name,
            subtitle: [archiveName, folder].filter { !$0.isEmpty }.joined(separator: " \u{203A} "),
            symbol: entry.isDirectory == true ? "folder" : "doc",
            shortcut: nil,
            terms: [entry.name],
            subject: .entry(path: entry.name),
        )
    }
}
