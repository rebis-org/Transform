import AppKit

final class AquaSpotlightTable: NSTableView {
    var isRowHoverable: ((Int) -> Bool)?

    private var hoveredRow = -1
    private var pointerTracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool {
        false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking {
            removeTrackingArea(pointerTracking)
        }

        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil,
        )
        addTrackingArea(area)
        pointerTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        hover(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with _: NSEvent) {
        hover(-1)
    }

    override func reloadData() {
        super.reloadData()
        hover(-1)
    }

    override func scroll(_ point: NSPoint) {
        super.scroll(point)
        refreshHover()
    }

    private func refreshHover() {
        guard let window = unsafe self.window, window.isKeyWindow else {
            hover(-1)
            return
        }

        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hover(bounds.contains(point) ? row(at: point) : -1)
    }

    private func hover(_ row: Int) {
        let row = row >= 0 && (isRowHoverable?(row) ?? true) ? row : -1
        guard row != hoveredRow else { return }

        let previous = hoveredRow
        hoveredRow = row
        for index in [previous, row] where index >= 0 {
            (rowView(atRow: index, makeIfNecessary: false) as? AquaSpotlightRowView)?.isHovered =
                index == row
        }
    }
}
