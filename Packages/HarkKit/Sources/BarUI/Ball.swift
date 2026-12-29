import AppKit

/// What the bar shrinks into while an agent works: a comet that glides round
/// a core, rests, and goes again. When there's something to say it becomes a
/// small card that says it, and nothing moves any more.
///
/// A run can take an hour. Anything that moves makes the window server draw
/// the screen again for every frame, and it even does so in the pauses of an
/// animation that repeats. So each turn is an animation of its own.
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

    /// On screen, so there's a point in moving.
    var isActive = false { didSet { if isActive != oldValue { move() } } }

    func show(_ state: State, _ text: String? = nil) {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard state != self.state || text != self.text else { return }
        self.state = state
        if !text.isEmpty, text != self.text { Motion.enter(label) }
        label.stringValue = text
        label.isHidden = text.isEmpty
        if text.isEmpty {
            size = NSSize(width: Self.diameter, height: Self.diameter)
        } else {
            let fit = label.sizeThatFits(NSSize(width: Self.widestText, height: .greatestFiniteMagnitude))
            let width = min(Self.widestText, ceil(fit.width)), height = min(ceil(fit.height), Self.tallestText)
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

    private var turns: Timer?
    var isMoving: Bool { turns != nil }

    private func move() {
        guard isActive, state == .working else {
            // A comet that's fading out finishes its turn.
            turns?.invalidate()
            turns = nil
            return
        }
        guard turns == nil else { return }
        let timer = Timer(timeInterval: Motion.turnEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.turn() }
        }
        // Lets the system wake up for several things at once.
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        turns = timer
        turn()
    }

    private func turn() {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = -Double.pi / 2
        turn.toValue = 1.5 * Double.pi
        turn.duration = Motion.turn
        turn.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)
        let breathe = CAKeyframeAnimation(keyPath: Motion.reduced ? "opacity" : "transform.scale")
        breathe.values = Motion.reduced ? [1, 0.5, 1] : [1, 1.3, 1]
        breathe.keyTimes = [0, 0.4, 1]
        breathe.duration = Motion.turn
        breathe.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
        turn.preferredFrameRateRange = Motion.calm
        breathe.preferredFrameRateRange = Motion.calm
        if !Motion.reduced { turning.add(turn, forKey: "turn") }
        core.add(breathe, forKey: "breathe")
    }
}
