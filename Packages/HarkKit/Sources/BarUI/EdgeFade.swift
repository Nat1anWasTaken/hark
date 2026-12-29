import AppKit

/// Fades out the edges past which there is more to scroll to.
final class EdgeFade {
    private let mask = CAGradientLayer()

    func update(_ view: NSView, scrolled y: CGFloat, of contentHeight: CGFloat) {
        let height = view.bounds.height
        guard contentHeight > height + 1, height > 0 else {
            if view.layer?.mask != nil { view.layer?.mask = nil }
            return
        }
        if view.layer?.mask == nil { view.layer?.mask = mask }
        let edge = min(18 / height, 0.5)
        // Fades in over the first few points scrolled, rather than popping.
        let above = 1 - min(1, max(0, y) / 18)
        let below = 1 - min(1, max(0, contentHeight - height - y) / 18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = view.bounds
        mask.colors = [above, 1, 1, below].map { CGColor(gray: 0, alpha: $0) }
        mask.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        mask.startPoint = CGPoint(x: 0.5, y: 0)
        mask.endPoint = CGPoint(x: 0.5, y: 1)
        CATransaction.commit()
    }
}
