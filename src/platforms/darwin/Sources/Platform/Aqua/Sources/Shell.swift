public import AppKit
import SwiftUI

@MainActor
protocol ShellPresenting: NSWindowController {
    var onClose: (() -> Void)? { get set }

    func show()
}

@MainActor
enum Chrome {
    static func apply(to window: NSWindow) {
        window.toolbarStyle = .unified
    }
}

extension NSWindow {
    func centerOnScreen(offset: CGFloat = 20) {
        guard let visible = (screen ?? .main)?.visibleFrame else {
            center()
            return
        }

        let originY = min(
            max(visible.minY + (visible.height - frame.height) * 0.5 + offset, visible.minY),
            visible.maxY - frame.height,
        )
        setFrameOrigin(NSPoint(x: visible.minX + (visible.width - frame.width) * 0.5, y: originY))
    }
}

@MainActor
final class ShellWindow: NSWindowController, ShellPresenting, NSWindowDelegate {
    var onClose: (() -> Void)?

    static func makeWindow(
        title: String,
        contentSize: NSSize,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false,
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.preservesContentDuringLiveResize = false
        if styleMask.contains(.fullSizeContentView) {
            Chrome.apply(to: window)
        }
        return window
    }

    convenience init(
        title: String,
        contentSize: NSSize,
        minimumSize: NSSize? = nil,
        styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        floating: Bool = false,
    ) {
        let window: NSWindow
        if floating {
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: contentSize),
                styleMask: styleMask,
                backing: .buffered,
                defer: false,
            )
            panel.isFloatingPanel = true
            panel.becomesKeyOnlyIfNeeded = false
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.fullScreenAuxiliary]
            panel.title = title
            panel.isReleasedWhenClosed = false
            panel.preservesContentDuringLiveResize = false
            window = panel
        } else {
            window = Self.makeWindow(title: title, contentSize: contentSize, styleMask: styleMask)
        }
        if let minimumSize {
            window.contentMinSize = minimumSize
        }
        window.centerOnScreen()
        self.init(window: window)
        window.delegate = self
    }

    func host(_ content: some View) {
        window?.contentView = NSHostingView(rootView: content)
    }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_: Notification) {
        onClose?()
    }
}

@MainActor
final class WindowSlot<Controller: ShellPresenting> {
    private var controller: Controller?

    func show(_ make: () -> Controller, prepare: (Controller) -> Void = { _ in }) {
        let controller: Controller
        if let held = self.controller {
            controller = held
        } else {
            let made = make()
            made.onClose = { [weak self] in self?.controller = nil }
            self.controller = made
            controller = made
        }
        prepare(controller)
        controller.show()
    }
}
