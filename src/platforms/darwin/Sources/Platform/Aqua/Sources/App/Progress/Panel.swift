import AppKit
import Backend
import Shared
import SwiftUI

@MainActor
final class ProgressWindowController: NSWindowController, NSWindowDelegate {
    private static let frameName = "ProgressPanel"
    private let hosting: NSHostingController<ProgressPanel>
    private let rows: ProgressRowsRelay
    private let model: AquaAppModel
    private let geometry: ProgressGeometry
    private var followsRows = true
    private var hasSizedToRows = false

    init(model: AquaAppModel) {
        let geometry = ProgressGeometry(
            showsChart: model.appSettings.progress.showsThroughputChart,
        )
        self.geometry = geometry
        let floor = geometry.contentHeightFloor
        let panel = NSPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Dimensions.HUD.minWidth,
                height: floor,
            ),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        panel.title = #localized("queue.taskCenter")
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]

        let relay = ProgressRowsRelay()
        rows = relay
        self.model = model
        hosting = NSHostingController(
            rootView: ProgressPanel(model: model) { height in
                relay.report(height)
            },
        )
        super.init(window: panel)

        relay.onChange = { [weak self] in self?.rowsHeightChanged() }
        panel.contentViewController = hosting
        panel.delegate = self
        panel.setFrameAutosaveName(Self.frameName)
        panel.contentMinSize = NSSize(
            width: Dimensions.HUD.minWidth,
            height: floor,
        )
        panel.contentMaxSize = NSSize(
            width: Dimensions.HUD.maxWidth,
            height: .greatestFiniteMagnitude,
        )
        let restored = panel.setFrameUsingName(Self.frameName)
        followsRows = !restored
        panel.setContentSize(
            geometry.clamped(
                panel.contentLayoutRect.size,
                screenHeight: (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 0,
            ),
        )
        if !restored {
            positionAtScreenCorner(panel)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func sync(showsPanel: Bool) {
        guard let panel = window else { return }
        guard showsPanel else {
            model.isProgressPanelDismissed = false
            panel.orderOut(nil)
            return
        }
        guard !model.isProgressPanelDismissed else { return }

        if !panel.isVisible {
            panel.contentViewController?.view.layoutSubtreeIfNeeded()
            panel.orderFront(nil)
        }
    }

    func windowWillClose(_: Notification) {
        model.isProgressPanelDismissed = true
    }

    func windowDidResize(_: Notification) {
        guard let panel = window, panel.inLiveResize else { return }

        followsRows = false
    }

    private func rowsHeightChanged() {
        guard followsRows, let panel = window, !panel.inLiveResize else { return }

        let rowsHeight = rows.height
        guard rowsHeight > 0 else { return }

        let width = hasSizedToRows
            ? panel.contentLayoutRect.width
            : ProgressGeometry.fittedWidth(panel.contentViewController?.view.fittingSize.width ?? 0)
        let size = geometry.clamped(
            NSSize(width: width, height: rowsHeight),
            screenHeight: (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 0,
        )
        guard abs(panel.contentLayoutRect.width - size.width) > 0.5
            || abs(panel.contentLayoutRect.height - size.height) > 0.5
        else { return }

        panel.setContentSize(size)
        hasSizedToRows = true
    }

    private func positionAtScreenCorner(_ panel: NSWindow) {
        guard let screen = NSScreen.main else { return }

        let visible = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(
            NSPoint(
                x: visible.maxX - size.width - Dimensions.Layout.panel,
                y: visible.minY + Dimensions.Layout.panel,
            ),
        )
    }
}

@MainActor
final class ProgressRowsRelay {
    private(set) var height: CGFloat = 0
    var onChange: (() -> Void)?

    func report(_ height: CGFloat) {
        guard height > 0, height != self.height else { return }

        self.height = height
        onChange?()
    }
}
