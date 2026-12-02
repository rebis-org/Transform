public import AppKit
import AquaApp
import Backend
import Browser
import Design
import Home
import Shared
import Substrate
import SwiftUI

@MainActor
final class HomeWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let model: AquaAppModel
    let menuState: AquaMenuState
    let performCommand: (WorkbenchCommand) -> Void
    var toolbar: NSToolbar?
    var isRebuildingToolbar = false
    private var storedFrame: String?
    var reconciled = ToolbarLayout(stored: [])
    var isOrderPersistPending = false
    // periphery:ignore
    var toolbarObservations: [NoticeObservation] = []
    private var modelObservations: [ModelObservation] = []

    init(
        model: AquaAppModel,
        menuState: AquaMenuState,
        performCommand: @escaping (WorkbenchCommand) -> Void,
    ) {
        self.model = model
        self.menuState = menuState
        self.performCommand = performCommand

        let window = ShellWindow.makeWindow(
            title: "Transform",
            contentSize: NSSize(
                width: Dimensions.MainWindow.contentSize.width,
                height: Dimensions.MainWindow.contentSize.height,
            ),
        )
        window.minSize = NSSize(
            width: Dimensions.MainWindow.minimumFrameSize.width,
            height: Dimensions.MainWindow.minimumFrameSize.height,
        )
        window.centerOnScreen()

        super.init(window: window)
        window.delegate = self

        let sidebarHost = NSHostingController(rootView: AquaSidebarView(model: model))
        let detailHost = NSHostingController(rootView: AquaDetailView(model: model))
        let split = NSSplitViewController()
        split.splitView.dividerStyle = .thin
        split.addSplitViewItem(makeSidebarSplitItem(hosting: sidebarHost))
        split.addSplitViewItem(NSSplitViewItem(viewController: detailHost))
        window.contentViewController = split

        restoreFrame()
        setupToolbar()
        storedFrame = model.appSettings.window.frameString
        modelObservations.append(observeModel { [weak self] in
            self?.updateWindowChrome()
        })
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func restoreFrame() {
        let settings = model.appSettings
        guard settings.window.remembersFrame, let frameString = settings.window.frameString else { return }

        let frame = NSRectFromString(frameString)
        guard AquaWindow.isValid(frame) else { return }

        window?.setFrame(AquaWindow.constrained(frame, for: window), display: false)
    }

    func showAndActivate() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_: Notification) {
        saveWindowFrameIfNeeded()
    }

    func windowDidBecomeKey(_: Notification) {
        persistToolbarOrder()
    }

    func windowDidMove(_: Notification) {
        saveWindowFrameIfNeeded()
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }

        if window.inLiveResize {
            Logs.emit(
                "window.resize.tick",
                category: .app,
                level: .trace,
                fields: [
                    "width": .integer(Int64(window.frame.width.rounded())),
                    "height": .integer(Int64(window.frame.height.rounded())),
                ],
            )
            return
        }

        saveWindowFrameIfNeeded()
    }

    func windowDidEndLiveResize(_: Notification) {
        saveWindowFrameIfNeeded()
    }

    private func saveWindowFrameIfNeeded() {
        guard model.appSettings.window.remembersFrame,
              let window,
              window.isVisible,
              !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen)
        else {
            return
        }

        model.mainWindowFrameChanged(NSStringFromRect(window.frame))
    }

    private func makeSidebarSplitItem(hosting: NSHostingController<AquaSidebarView>) -> NSSplitViewItem {
        let item = if #available(macOS 15.0, *) {
            NSSplitViewItem(contentListWithViewController: hosting)
        } else {
            NSSplitViewItem(viewController: hosting)
        }
        item.minimumThickness = Dimensions.TaskCenterColumn.minWidth
        item.maximumThickness = Dimensions.TaskCenterColumn.maxWidth
        item.canCollapse = false
        return item
    }

    private func updateWindowChrome() {
        let locale = Language.uiLocale

        menuState.apply(locale: locale)
        window?.title = LocalizationTable.string("Transform", locale: locale)

        let frameString = model.appSettings.window.frameString
        if storedFrame != nil, frameString == nil, model.appSettings.window.remembersFrame,
           let window, !window.styleMask.contains(.fullScreen) {
            window.setContentSize(Dimensions.MainWindow.contentSize)
            window.centerOnScreen()
            Logs.emit("window.frame.reset", category: .app, level: .info)
        }
        storedFrame = frameString

        guard let toolbar = window?.toolbar else { return }

        applyToolbarAppearance()
        reconcileToolbar(toolbar)

        for item in toolbar.items {
            guard let command = WorkbenchCommand(rawValue: item.itemIdentifier.rawValue) else { continue }

            configure(item, for: command, locale: locale)
        }
    }
}

@MainActor
private enum AquaWindow {
    static func isValid(_ frame: NSRect) -> Bool {
        frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && frame.width.isFinite
            && frame.height.isFinite
            && frame.width > 0
            && frame.height > 0
    }

    static func constrained(_ frame: NSRect, for window: NSWindow?) -> NSRect {
        guard let window else { return frame }

        let minSize = window.minSize
        var constrained = frame
        constrained.size.width = max(constrained.width, minSize.width)
        constrained.size.height = max(constrained.height, minSize.height)

        guard let visibleFrame = window.screen?.visibleFrame else { return constrained }

        constrained.size.width = min(constrained.width, visibleFrame.width)
        constrained.size.height = min(constrained.height, visibleFrame.height)

        if constrained.maxX > visibleFrame.maxX {
            constrained.origin.x = visibleFrame.maxX - constrained.width
        }
        if constrained.minX < visibleFrame.minX {
            constrained.origin.x = visibleFrame.minX
        }
        if constrained.maxY > visibleFrame.maxY {
            constrained.origin.y = visibleFrame.maxY - constrained.height
        }
        if constrained.minY < visibleFrame.minY {
            constrained.origin.y = visibleFrame.minY
        }

        return constrained
    }
}
