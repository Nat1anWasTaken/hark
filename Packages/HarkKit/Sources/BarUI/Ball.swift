import AppKit

/// What the bar shrinks into while an agent works: a comet that races round a
/// beating core, in surges, and never quite stops. Next to it is one line about
/// what the agent is doing. When there's something to say it becomes a small
/// card that says it, and nothing moves any more.
///
/// A run can take an hour. Anything that moves makes the window server draw
/// the screen again for every frame, so it keeps to a calm frame rate and
/// moves only while someone can see it. Core Animation repeats it by itself,
/// without waking the app.
final class Ball: RoundButton {
    static let diameter: CGFloat = 44
    private static let coreSize: CGFloat = 14
    private static let badgeSize: CGFloat = 24
    private static let widestText: CGFloat = 270
    private static let lines = 3
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let tallestText = ceil(NSLayoutManager().defaultLineHeight(for: font)) * CGFloat(lines)
    private static let orbit: CGFloat = 27

    private let core = CALayer()
    private let comet = CAGradientLayer()
    private let head = CALayer()
    /// The comet's two parts. It rests with its head at the top.
    private let turning = CALayer()
    private let glyph = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")

    enum State { case working, waiting, done, failed }
    private(set) var state = State.working
    var text: String { label.stringValue }
    /// What it needs, with whatever it says.
    private(set) var size = NSSize(width: diameter, height: diameter)
    var onResize: () -> Void = {}
    /// The pointer came or went.
    var onHover: (Bool) -> Void = { _ in }
    private var wasHovering = false
    /// The most room the text took since the agent went to work.
    private var widest: CGFloat = 0

    /// On screen, so there's a point in moving.
    var isActive = false { didSet { if isActive != oldValue { move() } } }

    /// A step says the most at its beginning and its end, anything else that
    /// comes in while it works at its end.
    func show(_ state: State, _ text: String? = nil, isStep: Bool = false) {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard state != self.state || text != self.text else { return }
        // A line that's being written comes in again and again.
        let isNew = state != self.state || self.text.isEmpty || !text.hasPrefix(self.text)
        if state != self.state || text.isEmpty { widest = 0 }
        self.state = state
        let works = state == .working
        if !text.isEmpty, isNew { Motion.enter(label) }
        label.stringValue = text
        label.textColor = works ? .secondaryLabelColor : .labelColor
        label.maximumNumberOfLines = works ? 1 : Self.lines
        label.lineBreakMode = !works ? .byWordWrapping : isStep ? .byTruncatingMiddle : .byTruncatingHead
        label.isHidden = text.isEmpty
        if text.isEmpty {
            size = NSSize(width: Self.diameter, height: Self.diameter)
        } else {
            let fit = label.sizeThatFits(NSSize(width: Self.widestText, height: .greatestFiniteMagnitude))
            // While it works it only gets wider, or it would never hold still.
            let width = max(widest, min(Self.widestText, ceil(fit.width))), height = min(ceil(fit.height), Self.tallestText)
            if works { widest = width }
            // The first line is level with the icon.
            label.frame = NSRect(x: Self.diameter - 2, y: 14, width: width, height: height)
            size = NSSize(width: Self.diameter + width + 16, height: max(Self.diameter, height + 28))
        }
        refresh()
        move()
        onResize()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setFrameSize(NSSize(width: Self.diameter, height: Self.diameter))
        let middle = CGPoint(x: Self.diameter / 2, y: Self.diameter / 2)
        core.bounds = CGRect(x: 0, y: 0, width: Self.coreSize, height: Self.coreSize)
        core.position = middle
        core.cornerRadius = Self.coreSize / 2

        let width: CGFloat = 2.5
        comet.type = .conic
        // Without any to begin with, they wouldn't animate.
        comet.locations = [0, 0.5, 1]
        comet.startPoint = CGPoint(x: 0.5, y: 0.5)
        comet.endPoint = CGPoint(x: 1, y: 0.5)
        comet.bounds = CGRect(x: 0, y: 0, width: Self.orbit, height: Self.orbit)
        comet.position = middle
        let ring = CAShapeLayer()
        ring.frame = comet.bounds
        ring.path = CGPath(ellipseIn: comet.bounds.insetBy(dx: width / 2, dy: width / 2), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = .black
        ring.lineWidth = width
        comet.mask = ring
        // The round end of the tail's bright side.
        head.frame = CGRect(x: 0, y: 0, width: width, height: width)
        head.position = CGPoint(x: middle.x + Self.orbit / 2 - width / 2, y: middle.y)
        head.cornerRadius = width / 2
        turning.frame = bounds
        turning.transform = CATransform3DMakeRotation(-.pi / 2, 0, 0, 1)
        turning.addSublayer(comet)
        turning.addSublayer(head)
        layer?.addSublayer(turning)
        layer?.addSublayer(core)

        glyph.frame = bounds
        glyph.imageScaling = .scaleNone
        glyph.alphaValue = 0
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        label.font = Self.font
        label.textColor = .labelColor
        label.isSelectable = false
        label.maximumNumberOfLines = Self.lines
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.isHidden = true
        label.setAccessibilityElement(false)
        addSubview(label)
        refresh()
    }

    /// The words are part of the button.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func refresh() {
        let (name, color, symbol): (String, NSColor, String) = switch state {
        case .working: ("Hark 正在處理", .controlAccentColor, "")
        case .waiting: ("Hark 需要你的同意", .systemOrange, "questionmark")
        case .done: ("Hark 完成了", .controlAccentColor, "checkmark")
        case .failed: ("Hark 失敗了", .systemRed, "exclamationmark")
        }
        let works = state == .working
        setAccessibilityLabel(name + "，展開")
        setAccessibilityValue(text)
        resolved {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.swap)
            let size = works ? Self.coreSize : Self.badgeSize
            core.bounds.size = CGSize(width: size, height: size)
            core.cornerRadius = size / 2
            core.backgroundColor = color.cgColor
            head.backgroundColor = color.cgColor
            comet.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.15).cgColor, color.cgColor]
            turning.opacity = works ? 1 : 0
            // The comet goes on around the icon: it's still at work.
            core.opacity = works && hovering ? 0 : 1
            CATransaction.commit()
        }
        let wanted = hovering ? "arrow.up.left.and.arrow.down.right" : symbol
        if !wanted.isEmpty {
            glyph.image = NSImage(systemSymbolName: wanted, accessibilityDescription: nil)!
                .withSymbolConfiguration(.init(pointSize: works ? 14 : 12, weight: works ? .semibold : .bold))
        }
        glyph.contentTintColor = works ? color : .white
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.swap
            glyph.animator().alphaValue = wanted.isEmpty ? 0 : 1
        }
        guard hovering != wasHovering else { return }
        wasHovering = hovering
        onHover(hovering)
    }

    /// For the demo build, which leaves the pointer alone.
    func hover(_ on: Bool) { on ? mouseEntered(with: NSEvent()) : mouseExited(with: NSEvent()) }

    private(set) var isMoving = false

    private func move() {
        let moves = isActive && state == .working
        guard moves != isMoving else { return }
        isMoving = moves
        if moves { race() } else { rest() }
    }

    private func race() {
        guard !Motion.reduced else {
            // Added to the opacity, so that the core can still make way for
            // the icon under the pointer.
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [0, -0.5, 0]
            pulse.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
            pulse.isAdditive = true
            loop(pulse, on: core, "beat", lasting: Motion.surge)
            return
        }
        let path = CometPath.samples
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = path.map { -Double.pi / 2 + $0.turns * 2 * .pi }
        let tail = CAKeyframeAnimation(keyPath: "locations")
        tail.values = path.map { [1 - $0.tail, 1 - $0.tail / 2, 1] }
        let beat = CAKeyframeAnimation(keyPath: "transform.scale")
        beat.values = path.map { 0.9 + 0.4 * $0.rush }
        loop(turn, on: turning, "turn", lasting: CometPath.duration)
        loop(tail, on: comet, "tail", lasting: CometPath.duration)
        loop(beat, on: core, "beat", lasting: CometPath.duration)
    }

    private func loop(_ a: CAKeyframeAnimation, on layer: CALayer, _ key: String, lasting duration: TimeInterval) {
        a.duration = duration
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = Motion.calm
        layer.add(a, forKey: key)
    }

    private func rest() {
        // The core grows into the badge from the size it has right now.
        let scale = core.presentation()?.value(forKeyPath: "transform.scale") as? CGFloat ?? 1
        core.removeAnimation(forKey: "beat")
        if !Motion.reduced {
            let settle = CABasicAnimation(keyPath: "transform.scale")
            settle.fromValue = scale
            settle.toValue = 1
            settle.duration = Motion.swap
            core.add(settle, forKey: "settle")
        }
        // The comet goes on while it fades out.
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.swap) { [weak self] in
            guard let self, !self.isMoving else { return }
            self.turning.removeAnimation(forKey: "turn")
            self.comet.removeAnimation(forKey: "tail")
        }
    }
}

/// Where the comet is over one repeat. Every surge takes it a turn and a
/// third, so each one ends somewhere else, and three bring it back to the top.
enum CometPath {
    struct Sample {
        /// How far round it is, in turns.
        let turns: Double
        /// How much of the ring its tail covers.
        let tail: Double
        /// How fast it goes, from 0 to 1.
        let rush: Double
    }

    static let surges = 3
    static let duration = Motion.surge * Double(surges)
    private static let turnsPerSurge = 4.0 / 3
    /// How much its speed varies. At 1 it would stop between surges.
    private static let swing = 0.8
    /// The tail ends where the head was this much of a surge ago.
    private static let trail = 0.3

    private static func turns(_ surge: Double) -> Double {
        turnsPerSurge * (surge - swing * sin(2 * .pi * surge) / (2 * .pi))
    }

    static let samples: [Sample] = {
        let count = surges * 40
        return (0...count).map { i in
            let surge = Double(i * surges) / Double(count)
            return Sample(
                turns: turns(surge),
                tail: turns(surge) - turns(surge - trail),
                rush: (1 - cos(2 * .pi * surge)) / 2
            )
        }
    }()
}
