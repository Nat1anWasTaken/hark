import AppKit

/// How a conversation is doing, small enough to go in front of its title.
final class StateIcon: NSView {
    static let size: CGFloat = 16
    private let arc = CAShapeLayer()
    private let dot = CALayer()
    private let glyph = NSImageView()
    private let digit = NSTextField(labelWithString: "")

    var state = TabState.idle { didSet { if state != oldValue { refresh(pops: true) } } }
    /// Shown in place of the state, for as long as it's set.
    var number: Int? { didSet { if number != oldValue { refresh(pops: false) } } }
    /// Offers to close it instead.
    var isClose = false { didSet { if isClose != oldValue { refresh(pops: false) } } }
    /// On screen, so there's a point in turning.
    var isActive = false { didSet { if isActive != oldValue { turn() } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        let middle = CGPoint(x: Self.size / 2, y: Self.size / 2)
        arc.bounds = CGRect(x: 0, y: 0, width: 11, height: 11)
        arc.position = middle
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: 5.5, y: 5.5), radius: 4.5, startAngle: 0, endAngle: 1.5 * .pi, clockwise: false)
        arc.path = path
        arc.fillColor = nil
        arc.lineWidth = 1.8
        arc.lineCap = .round
        dot.bounds = CGRect(x: 0, y: 0, width: 5, height: 5)
        dot.cornerRadius = 2.5
        dot.position = middle
        layer?.addSublayer(arc)
        layer?.addSublayer(dot)
        glyph.wantsLayer = true
        glyph.imageScaling = .scaleNone
        glyph.frame = bounds
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        digit.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        digit.textColor = .secondaryLabelColor
        digit.alignment = .center
        digit.frame = NSRect(x: -4, y: 0, width: Self.size + 8, height: Self.size)
        digit.setAccessibilityElement(false)
        addSubview(digit)
        refresh(pops: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh(pops: false)
    }

    private var isTurning: Bool { state == .working && number == nil && !isClose }

    private func refresh(pops: Bool) {
        let (symbol, color): (String?, NSColor) = if isClose { ("xmark", .secondaryLabelColor) } else {
            switch state {
            case .idle, .working: (nil, .controlAccentColor)
            case .waiting: ("questionmark.circle.fill", .systemOrange)
            case .done: ("checkmark.circle.fill", .controlAccentColor)
            case .failed: ("exclamationmark.circle.fill", .systemRed)
            }
        }
        digit.stringValue = number.map(String.init) ?? ""
        digit.isHidden = number == nil
        glyph.isHidden = symbol == nil || number != nil
        if let symbol {
            glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: isClose ? 9 : 12, weight: .semibold))
            glyph.contentTintColor = color
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arc.strokeColor = NSColor.controlAccentColor.cgColor
            dot.backgroundColor = NSColor.tertiaryLabelColor.cgColor
            arc.isHidden = !isTurning
            dot.isHidden = state != .idle || number != nil || isClose
            CATransaction.commit()
        }
        if pops, number == nil, !isClose { Motion.pop(self) }
        turn()
    }

    private func turn() {
        guard isActive, isTurning, !Motion.reduced else { return arc.removeAnimation(forKey: "turn") }
        guard arc.animation(forKey: "turn") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = 2 * Double.pi
        a.duration = 1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = Motion.calm
        arc.add(a, forKey: "turn")
    }
}
