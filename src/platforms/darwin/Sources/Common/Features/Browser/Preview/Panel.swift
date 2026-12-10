#if canImport(AppKit)
    import AppKit
    import Backend
    import QuickLookUI
    import SwiftUI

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
