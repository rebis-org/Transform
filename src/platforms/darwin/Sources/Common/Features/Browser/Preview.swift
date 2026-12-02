public import Backend
public import Foundation
import Design
import Shared
import Substrate

#if canImport(AppKit)
    package import SwiftUI
    import AppKit
    import QuickLookThumbnailing
    import QuickLookUI
#endif

public enum EntryPreviewState: Equatable, Sendable {
    case hidden
    case loading
    case ready(id: ArchiveEntryID, url: URL)
    case unavailable(EntryPreviewUnavailable)
}

public enum EntryPreviewUnavailable: Error, Sendable, Equatable {
    case folder
    case link
    case empty
    case tooLarge
    case encrypted
    case unreadable

    private struct Row {
        let messageKey: String
        let symbolName: String
    }

    private var row: Row {
        switch self {
        case .folder:
            Row(messageKey: "browser.preview.folder", symbolName: "folder")

        case .link:
            Row(messageKey: "browser.preview.link", symbolName: "link")

        case .empty:
            Row(messageKey: "browser.preview.empty", symbolName: "doc")

        case .tooLarge:
            Row(messageKey: "browser.preview.tooLarge", symbolName: "doc.badge.ellipsis")

        case .encrypted:
            Row(messageKey: "browser.preview.encrypted", symbolName: "lock")

        case .unreadable:
            Row(messageKey: "browser.preview.unreadable", symbolName: "exclamationmark.triangle")
        }
    }

    package var messageKey: String {
        row.messageKey
    }

    package var symbolName: String {
        row.symbolName
    }
}

public struct EntryPreviewPlan: Equatable, Sendable {
    public static let entryByteLimit: UInt64 = 64 << 20
    private static let extensionByteLimit = 12

    public let entryID: ArchiveEntryID
    public let ordinal: UInt64
    public let pathExtension: String
    public let expectedSize: UInt64?

    public static func resolve(
        entry: borrowing Entry,
        ordinal: UInt64,
        isLink: Bool,
        isEncrypted: Bool,
        hasPassword: Bool,
    ) -> Result<Self, EntryPreviewUnavailable> {
        guard !entry.isDirectory else { return .failure(.folder) }
        guard !isLink else { return .failure(.link) }

        if entry.size == 0 { return .failure(.empty) }
        guard !isEncrypted || hasPassword else { return .failure(.encrypted) }

        if let size = entry.size, size > entryByteLimit { return .failure(.tooLarge) }

        return .success(Self(
            entryID: entry.id,
            ordinal: ordinal,
            pathExtension: fileExtension(of: entry.name),
            expectedSize: entry.size,
        ))
    }

    private static func fileExtension(of name: String) -> String {
        let tail = name.lastIndex(of: ".").map { name[name.index(after: $0)...] } ?? ""
        let allowed = tail.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(allowed.prefix(extensionByteLimit)))
    }
}

package enum EntryPreviewStage {
    private static var directory: URL {
        FileManager.default.temporaryDirectory
            .appending(path: "TransformPreview", directoryHint: .isDirectory)
    }

    package static func write(_ data: borrowing Data, fileExtension: String) throws -> URL {
        let directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        let url = directory.appending(path: "preview-\(UUID().uuidString)\(suffix)", directoryHint: .notDirectory)
        try data.write(to: url, options: .atomic)
        return url
    }

    package static func remove(_ url: URL?) {
        guard let url, contains(url) else { return }

        try? FileManager.default.removeItem(at: url)
    }

    private static func contains(_ url: URL) -> Bool {
        let root = directory.standardizedFileURL.fileSystemPath
        let target = url.standardizedFileURL.fileSystemPath
        return target.hasPrefix(root + "/")
    }
}

extension BrowserModel {
    public static var supportsEntryPreview: Bool {
        #if canImport(AppKit)
            true
        #else
            false
        #endif
    }

    public var canPreviewSelection: Bool {
        planForSelection() != nil
    }

    public func refreshPreview() {
        guard Self.supportsEntryPreview, state.isPreviewVisible else {
            discardPreview()
            return
        }

        registry.cancel(.preview)
        guard let plan = planForSelection() else {
            discardPreview()
            return
        }

        if let staged = stagedPreview {
            if staged.id == plan.entryID {
                BrowserTransition.setPreview(.ready(id: staged.id, url: staged.url), &state)
                return
            }
            EntryPreviewStage.remove(staged.url)
            stagedPreview = nil
        }

        guard let format = state.format else {
            discardPreview()
            return
        }

        BrowserTransition.setPreview(.loading, &state)
        registry.spawn(.preview, priority: .userInitiated) { [weak self] in
            await self?.stage(plan, format: format)
        }
    }

    func discardPreview(reason: EntryPreviewUnavailable? = nil) {
        registry.cancel(.preview)
        if let staged = stagedPreview {
            EntryPreviewStage.remove(staged.url)
            stagedPreview = nil
        }
        state.previewSurfaces.remove(.panel)
        BrowserTransition.setPreview(reason.map(EntryPreviewState.unavailable) ?? .hidden, &state)
    }

    func resetPreview() {
        discardPreview()
        previewArchiveImage = nil
    }

    private func planForSelection() -> EntryPreviewPlan? {
        guard let entry = state.selectedEntry,
              let index = state.allEntries.firstIndex(where: { $0.name == entry.path }),
              case let .success(plan) = EntryPreviewPlan.resolve(
                  entry: entry,
                  ordinal: UInt64(index),
                  isLink: state.allEntries[index].linkName != nil,
                  isEncrypted: state.allEntries[index].isEncrypted,
                  hasPassword: state.password != nil,
              )
        else { return nil }

        return plan
    }

    private func stage(_ plan: EntryPreviewPlan, format: Format) async {
        guard !Task.isCancelled, let archiveURL = state.archiveURL else { return }

        let password = state.password
        let execution = StdKitExecutionPreferences.shared
        let cachedImage = previewArchiveImage
        let outcome = await OwnedTask.value(priority: .userInitiated) {
            () -> Result<(url: URL, image: Data?), EntryPreviewUnavailable> in
            do {
                let source = try cachedImage ?? archiveURL.archiveInputData(execution: execution)
                let data = try StdKitClient().readEntry(
                    format,
                    source: source,
                    ordinal: plan.ordinal,
                    expectedSize: plan.expectedSize,
                    context: "preview entry",
                    encryption: password.map { StdKitEncryptionOptions(password: $0) },
                    execution: execution,
                )
                guard UInt64(data.count) <= EntryPreviewPlan.entryByteLimit else {
                    return .failure(.tooLarge)
                }

                return try .success((EntryPreviewStage.write(data, fileExtension: plan.pathExtension), cachedImage == nil ? source : nil))
            } catch {
                return .failure(.unreadable)
            }
        }

        if Task.isCancelled {
            if case let .success(finished) = outcome {
                EntryPreviewStage.remove(finished.url)
            }
            return
        }

        switch outcome {
        case let .success(finished):
            if let loaded = finished.image, UInt64(loaded.count) <= Self.previewImageCacheLimit {
                previewArchiveImage = loaded
            }
            stagedPreview = (plan.entryID, finished.url)
            BrowserTransition.setPreview(.ready(id: plan.entryID, url: finished.url), &state)

        case let .failure(reason):
            BrowserTransition.setPreview(.unavailable(reason), &state)
        }
    }

    private static let previewImageCacheLimit: UInt64 = 128 << 20
}

#if canImport(AppKit)
    package struct EntryPreviewPane: View {
        @Bindable package var model: BrowserModel
        @State private var poster: NSImage?

        package var body: some View {
            VStack(spacing: 0) {
                canvas
                if let entry = model.state.selectedEntry {
                    Divider()
                        .padding(.top, Dimensions.Layout.base)
                    footer(entry)
                }
            }
            .frame(width: model.preferences.previewPaneWidth)
            .accessibilityIdentifier("browser.preview")
        }

        private var canvas: some View {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.default, value: model.state.preview)
                .task(id: stagedURL) {
                    guard let url = stagedURL else {
                        poster = nil
                        return
                    }

                    let data = await EntryPreviewPoster.data(for: url)
                    guard stagedURL == url else { return }

                    poster = data.flatMap(NSImage.init(data:))
                }
        }

        @ContentBuilder private var content: some View {
            if let url = stagedURL {
                ZStack {
                    if let poster {
                        Image(nsImage: poster)
                            .resizable()
                            .scaledToFit()
                            .padding(Dimensions.Layout.base)
                            .accessibilityHidden(true)
                    }

                    QuickLookPreview(url: url)
                }
                .transition(.opacity)
            } else if case let .unavailable(reason) = model.state.preview {
                ContentUnavailableView(
                    #localized(reason.messageKey),
                    systemImage: reason.symbolName,
                )
                .transition(.opacity)
            } else if case .loading = model.state.preview {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(#localized("browser.preview.loading"))
                    .transition(.opacity)
            } else {
                ContentUnavailableView(
                    #localized("browser.preview.noSelection"),
                    systemImage: "doc.text.magnifyingglass",
                )
                .transition(.opacity)
            }
        }

        private var stagedURL: URL? {
            switch model.state.preview {
            case let .ready(_, url):
                url

            case .loading:
                model.stagedPreview?.url

            case .hidden,
                 .unavailable:
                nil
            }
        }

        private func footer(_ entry: Entry) -> some View {
            VStack(alignment: .leading, spacing: Dimensions.Layout.hairline) {
                Text(entry.displayTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Localization.listJoin([entry.localizedKindLabel, entry.formattedSize]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Dimensions.Layout.spacious)
        }
    }

    private struct QuickLookPreview: NSViewRepresentable {
        let url: URL

        func makeNSView(context _: Context) -> NSView {
            guard let view = QLPreviewView(
                frame: NSRect(x: 0, y: 0, width: 320, height: 480),
                style: .compact,
            ) else {
                return NSView()
            }

            view.autostarts = true
            view.shouldCloseWithWindow = false
            view.previewItem = url as NSURL
            return view
        }

        func updateNSView(_ view: NSView, context _: Context) {
            guard let preview = view as? QLPreviewView,
                  (preview.previewItem as? URL) != url
            else { return }

            preview.previewItem = url as NSURL
        }

        static func dismantleNSView(_ view: NSView, coordinator _: ()) {
            (view as? QLPreviewView)?.close()
        }
    }

    private enum EntryPreviewPoster {
        private static let size = CGSize(width: 512, height: 512)

        static func data(for url: URL) async -> Data? {
            await withCheckedContinuation { continuation in
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: size,
                    scale: 2,
                    representationTypes: .thumbnail,
                )

                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
                    guard let image = thumbnail?.nsImage else {
                        continuation.resume(returning: nil)
                        return
                    }

                    continuation.resume(returning: image.tiffRepresentation)
                }
            }
        }
    }
#endif

#if canImport(AppKit)
    @MainActor
    final class BrowserQuickLookPanel: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
        private let model: BrowserModel
        private var item: QuickLookItem?
        private var displayStates: [ArchiveEntryID: Any] = [:]
        private var displayedID: ArchiveEntryID?
        package var sourceRect: (() -> NSRect?)?
        package var revealRow: ((Int) -> Void)?

        package init(model: BrowserModel) {
            self.model = model
        }

        @objc
        package override nonisolated func acceptsPreviewPanelControl(_: QLPreviewPanel) -> Bool {
            MainActor.assumeIsolated { item != nil }
        }

        @objc
        package override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel) {
            MainActor.assumeIsolated { adopt(panel) }
        }

        @objc
        package override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel) {
            MainActor.assumeIsolated { release(panel) }
        }

        package func toggle() {
            if QLPreviewPanel.sharedPreviewPanelExists(),
               let panel = QLPreviewPanel.shared(), panel.isVisible {
                close()
                return
            }

            guard model.canPreviewSelection else { return }

            model.setShowsPreviewPanel(true)
            reload()
        }

        package func close() {
            model.setShowsPreviewPanel(false)
            guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else { return }

            panel.orderOut(nil)
            release(panel)
        }

        package func reload() {
            captureDisplayState()

            switch model.state.preview {
            case let .ready(id, url):
                item = QuickLookItem(
                    id: id,
                    url: url,
                    title: model.state.selectedEntry?.displayTitle ?? url.lastPathComponent,
                    state: displayStates[id],
                )

            case .loading:
                if model.stagedPreview == nil {
                    item = nil
                }

            case .hidden,
                 .unavailable:
                item = nil
            }

            guard let panel = QLPreviewPanel.shared() else { return }
            guard model.state.showsPreviewPanel else {
                item = nil
                displayedID = nil
                dismiss(panel)
                return
            }
            guard item != nil else {
                displayedID = nil
                panel.reloadData()
                return
            }

            present(panel)
        }

        private func dismiss(_ panel: QLPreviewPanel) {
            if unsafe panel.dataSource === self {
                panel.reloadData()
                panel.orderOut(nil)
            }
            release(panel)
        }

        private func present(_ panel: QLPreviewPanel) {
            if !panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
            }

            if unsafe panel.dataSource == nil {
                adopt(panel)
            }

            panel.reloadData()
            displayedID = item?.id
        }

        private func adopt(_ panel: QLPreviewPanel) {
            unsafe panel.dataSource = self
            unsafe panel.delegate = self
        }

        private func release(_ panel: QLPreviewPanel) {
            if unsafe panel.dataSource === self {
                unsafe panel.dataSource = nil
            }
            if unsafe panel.delegate === self {
                unsafe panel.delegate = nil
            }
        }

        private func captureDisplayState() {
            guard let displayedID,
                  QLPreviewPanel.sharedPreviewPanelExists(),
                  let panel = QLPreviewPanel.shared(),
                  panel.isVisible
            else { return }

            if let state = panel.displayState {
                displayStates[displayedID] = state
            }
        }

        package func numberOfPreviewItems(in _: QLPreviewPanel) -> Int {
            if item == nil { 0 } else { 1 }
        }

        package func previewPanel(_: QLPreviewPanel, previewItemAt _: Int) -> any QLPreviewItem {
            item ?? EmptyPreviewItem()
        }

        package func previewPanel(_: QLPreviewPanel, handle event: NSEvent) -> Bool {
            guard event.type == .keyDown else { return false }

            switch event.charactersIgnoringModifiers {
            case " ":
                close()
                return true

            case "\u{F700}":
                return step(-1)

            case "\u{F701}":
                return step(1)

            default:
                return false
            }
        }

        private func step(_ offset: Int) -> Bool {
            switch model.state.viewMode {
            case .icon,
                 .list:
                guard let row = model.selectNeighbor(offset) else { return false }

                revealRow?(row)
                return true

            case .column,
                 .outline:
                return false
            }
        }

        package func previewPanel(_: QLPreviewPanel, sourceFrameOnScreenFor _: any QLPreviewItem) -> NSRect {
            sourceRect?() ?? .zero
        }

        package func windowWillClose(_: Notification) {
            model.setShowsPreviewPanel(false)
        }

        package func windowDidResignKey(_ notification: Notification) {
            guard let panel = notification.object as? QLPreviewPanel, !panel.isVisible else { return }

            model.setShowsPreviewPanel(false)
        }
    }

    @MemberwiseInit(access: "fileprivate")
    private final class QuickLookItem: NSObject, QLPreviewItem {
        let id: ArchiveEntryID
        private let url: URL
        private let title: String
        private let state: Any?

        var previewItemURL: URL? { url }
        var previewItemTitle: String? { title }
        var previewItemDisplayState: Any? { state }
    }

    private final class EmptyPreviewItem: NSObject, QLPreviewItem {
        var previewItemURL: URL? { nil }
        var previewItemTitle: String? { nil }
    }

    final class PreviewPanelBridge: NSView {
        weak var controller: BrowserQuickLookPanel?
        private weak var successor: NSResponder?
        private var installed = false

        init(controller: BrowserQuickLookPanel) {
            self.controller = controller
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()

            if unsafe window == nil {
                uninstall()
            } else {
                install()
            }
        }

        override func hitTest(_: NSPoint) -> NSView? { nil }

        @objc
        override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel) -> Bool {
            MainActor.assumeIsolated { controller?.acceptsPreviewPanelControl(panel) ?? false }
        }

        @objc
        override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel) {
            MainActor.assumeIsolated { controller?.beginPreviewPanelControl(panel) }
        }

        @objc
        override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel) {
            MainActor.assumeIsolated { controller?.endPreviewPanelControl(panel) }
        }

        private func install() {
            guard !installed, let content = unsafe self.window?.contentView else { return }

            successor = unsafe content.nextResponder
            unsafe nextResponder = successor
            unsafe content.nextResponder = self
            installed = true

            controller?.sourceRect = { [weak self] in self?.selectedRowRect() }
            controller?.revealRow = { [weak self] row in self?.reveal(row: row) }
        }

        func uninstall() {
            guard installed else { return }

            if let content = unsafe self.window?.contentView, unsafe content.nextResponder === self {
                unsafe content.nextResponder = successor
            }
            installed = false
            controller?.sourceRect = nil
            controller?.revealRow = nil
        }

        private func selectedRowRect() -> NSRect? {
            guard let window = unsafe self.window,
                  let content = window.contentView,
                  let table = NSView.firstTable(in: content),
                  table.selectedRow >= 0
            else { return nil }

            return window.convertToScreen(table.convert(table.rect(ofRow: table.selectedRow), to: nil))
        }

        private func reveal(row: Int) {
            guard let content = unsafe self.window?.contentView,
                  let table = NSView.firstTable(in: content),
                  row >= 0, row < table.numberOfRows
            else { return }

            table.scrollRowToVisible(row)
        }
    }

    struct PreviewPanelAnchor: NSViewRepresentable {
        let controller: BrowserQuickLookPanel

        func makeNSView(context _: Context) -> PreviewPanelBridge {
            PreviewPanelBridge(controller: controller)
        }

        func updateNSView(_ view: PreviewPanelBridge, context _: Context) {
            view.controller = controller
        }

        static func dismantleNSView(_ view: PreviewPanelBridge, coordinator _: ()) {
            view.uninstall()
        }
    }
#endif
