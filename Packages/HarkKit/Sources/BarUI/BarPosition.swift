import AppKit

/// Where on the screen the bar opens.
public enum BarPosition: String, CaseIterable, Sendable {
    /// Centred, a little above the middle.
    case center
    case top, topLeft, topRight
    case bottom, bottomLeft, bottomRight

    /// At the bottom the prompt stays put and the rest appears above it.
    var growsUp: Bool {
        switch self {
        case .bottom, .bottomLeft, .bottomRight: true
        case .center, .top, .topLeft, .topRight: false
        }
    }

    /// Where along the bar's width the ball it shrinks into is, from 0 to 1.
    var side: CGFloat {
        switch self {
        case .topLeft, .bottomLeft: 0
        case .center, .top, .bottom: 0.5
        case .topRight, .bottomRight: 1
        }
    }

    /// Between the bar and the edges of the screen, the Dock and the menu bar.
    static let gap: CGFloat = 12
    /// Kept free on the side the bar grows towards.
    private static let clearance: CGFloat = 24
    /// How tall the bar may get, unless set otherwise.
    public static let defaultMaxHeight: CGFloat = 560
    /// Any shorter, and a long prompt with a question under it won't fit.
    public static let maxHeights: ClosedRange<CGFloat> = 360...1200

    /// The panel's frame in the usable part of a screen, and how tall the
    /// surface in it may get. The panel has room for the tallest surface, so
    /// it never moves while the surface changes height.
    func place(in area: NSRect, tallest: CGFloat = defaultMaxHeight) -> (frame: NSRect, maxHeight: CGFloat) {
        let margin = BarView.margin
        let left: CGFloat = switch self {
        case .center, .top, .bottom: area.midX - BarView.width / 2
        case .topLeft, .bottomLeft: area.minX + Self.gap
        case .topRight, .bottomRight: area.maxX - Self.gap - BarView.width
        }
        let inset = self == .center ? area.height * 0.22 : Self.gap
        let tallest = min(max(tallest, Self.maxHeights.lowerBound), Self.maxHeights.upperBound)
        let height = min(tallest, area.height - inset - Self.clearance)
        let bottom = growsUp ? area.minY + inset : area.maxY - inset - height
        let frame = NSRect(
            x: (left - margin).rounded(), y: (bottom - margin).rounded(),
            width: BarView.width + 2 * margin, height: height + 2 * margin
        )
        return (frame, height)
    }
}
