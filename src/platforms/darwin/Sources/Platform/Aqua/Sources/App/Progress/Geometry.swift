import AppKit
import Macros
import Shared

@MainActor
@MemberwiseInit(access: "internal")
struct ProgressGeometry {
    let showsChart: Bool

    static let minimumRowsHeight: CGFloat = 96
    static let maximumScreenFraction: CGFloat = 0.6

    var contentHeightFloor: CGFloat {
        Self.minimumRowsHeight
            + (showsChart ? Dimensions.Chart.throughputHeight + Dimensions.Layout.section : 0)
    }

    func clamped(_ size: NSSize, screenHeight: CGFloat) -> NSSize {
        let ceiling = max(contentHeightFloor, screenHeight * Self.maximumScreenFraction)

        return NSSize(
            width: min(max(size.width, Dimensions.HUD.minWidth), Dimensions.HUD.maxWidth),
            height: min(max(size.height, contentHeightFloor), ceiling),
        )
    }

    static func fittedWidth(_ fitted: CGFloat) -> CGFloat {
        min(max(fitted, Dimensions.HUD.minWidth), Dimensions.HUD.maxWidth)
    }
}
