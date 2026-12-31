import AppKit

/// What the bar shrinks into while an agent works: a comet that races round a
/// beating core, in surges, and never quite stops. Next to it is one line about
/// what the agent is doing. When there's something to say it becomes a small
/// card that says it.
///
/// Each agent at work has a comet of its own on the same ring, up to three.
/// They're parts of one layer that turns, so more of them don't cost more
/// animations. Under the pointer, several conversations become a list.
///
/// A run can take an hour. Anything that moves makes the window server draw
/// the screen again for every frame, so it keeps to a calm frame rate and
/// moves only while someone can see it. Core Animation repeats it by itself,
/// without waking the app.
final class Ball: RoundButton {
    static let diameter: CGFloat = 44
    private static let coreSize: CGFloat = 14
    /// With room for a number.
    private static let countSize: CGFloat = 18
    private static let badgeSize: CGFloat = 24
    /// Fits inside the ring while others are at work.
    private static let smallBadgeSize: CGFloat = 20
    private static let widestText: CGFloat = 270
    private static let lines = 3
    private static let font = NSFont.systemFont(ofSize: 13)
    private static let tallestText = ceil(NSLayoutManager().defaultLineHeight(for: font)) * CGFloat(lines)
    private static let orbit: CGFloat = 27
    static let mostComets = 3
    /// How long the tails are, so that they never reach the next head.
    private static let tails: [Double] = [1, 0.58, 0.42]

    private let core = CALayer()
    private let comets = (0..<Ball.mostComets).map { _ in Comet() }
    /// All the comets. The first rests with its head at the top.
    private let turning = CALayer()
    /// Something else is over, and nobody has seen it yet.
    private let dot = CALayer()
    private let list = BallList()
    private let glyph = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")

    enum State { case working, waiting, done, failed }
    private(set) var state = State.working
    /// How many agents are at work, whatever else there is to say.
    private(set) var workers = 1
    private(set) var mark: Mark?
    enum Mark { case done, failed }
    var text: String { label.stringValue }
    /// What it needs, with whatever it says.
    private(set) var size = NSSize(width: diameter, height: diameter)
    var onResize: () -> Void = {}
    /// There's more than one conversation to list.
    var hasList = false {
        didSet {
            guard hasList != oldValue else { return }
            if !hasList { closeList() }
            updateTrackingAreas()
            refresh()
        }
    }
    private(set) var isListOpen = false
    /// What to list, asked again and again while it's open.
    var onList: () -> [BallList.Row] = { [] }
    var onPick: (Int) -> Void = { _ in }
    private var dwelling: Task<Void, Never>?
    private var listing: Task<Void, Never>?
    /// Where the pointer was when the bar became a ball. It has to move
    /// before it means anything.
    private var pointer: NSPoint?
    /// What it needs without the list.
    private var cardSize = NSSize(width: diameter, height: diameter)
    /// The pointer came or went.
    var onHover: (Bool) -> Void = { _ in }
    private var wasHovering = false
    /// The most room the text took since the agent went to work.
    private var widest: CGFloat = 0

    /// On screen, so there's a point in moving.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive { pointer = NSEvent.mouseLocation } else { closeList() }
            move()
        }
    }

    /// A step says the most at its beginning and its end, anything else that
    /// comes in while it works at its end.
    func show(_ state: State, _ text: String? = nil, isStep: Bool = false, workers: Int? = nil, mark: Mark? = nil) {
        let workers = workers ?? (state == .working ? 1 : 0)
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard state != self.state || text != self.text || workers != self.workers || mark != self.mark else { return }
        spread(from: self.workers, to: workers)
        self.workers = workers
        if mark != self.mark { show(mark) }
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
            cardSize = NSSize(width: Self.diameter, height: Self.diameter)
        } else {
            let fit = label.sizeThatFits(NSSize(width: Self.widestText, height: .greatestFiniteMagnitude))
            // While it works it only gets wider, or it would never hold still.
            let width = max(widest, min(Self.widestText, ceil(fit.width))), height = min(ceil(fit.height), Self.tallestText)
            if works { widest = width }
            // The first line is level with the icon.
            label.frame = NSRect(x: Self.diameter - 2, y: 14, width: width, height: height)
            cardSize = NSSize(width: Self.diameter + width + 16, height: max(Self.diameter, height + 28))
        }
        refresh()
        move()
        guard !isListOpen else { return }
        size = cardSize
        onResize()
    }

    /// The comets go to their places, evenly round the ring. A new one comes
    /// out of the first, and one that's done goes back into it.
    private func spread(from old: Int, to new: Int) {
        let (before, count) = (min(max(old, 1), Self.mostComets), min(max(new, 1), Self.mostComets))
        guard before != count else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, comet) in comets.enumerated() {
            let from = i < before ? Double(i) / Double(before) : 0, to = i < count ? Double(i) / Double(count) : 0
            let angle = to * 2 * Double.pi
            comet.layer.setValue(angle, forKeyPath: "transform.rotation.z")
            comet.layer.opacity = i < count ? 1 : 0
            guard isActive else { continue }
            if !Motion.reduced, from != to {
                let a = CASpringAnimation(perceptualDuration: 0.6, bounce: 0.22)
                a.keyPath = "transform.rotation.z"
                a.fromValue = from * 2 * Double.pi - angle
                a.toValue = 0
                a.isAdditive = true
                a.duration = a.settlingDuration
                a.preferredFrameRateRange = Motion.smooth
                comet.layer.add(a, forKey: nil)
            }
            if (i < before) != (i < count) {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = i < before ? 1 : 0
                fade.duration = Motion.textFade
                comet.layer.add(fade, forKey: "come")
            }
        }
        CATransaction.commit()
        if isMoving, !Motion.reduced { trail(count) }
    }

    private func show(_ mark: Mark?) {
        let isNew = self.mark == nil && mark != nil
        self.mark = mark
        guard isNew, isActive, !Motion.reduced else { return }
        let a = CASpringAnimation(perceptualDuration: 0.4, bounce: 0.5)
        a.keyPath = "transform.scale"
        a.fromValue = 0
        a.toValue = 1
        a.duration = a.settlingDuration
        dot.add(a, forKey: "pop")
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setFrameSize(NSSize(width: Self.diameter, height: Self.diameter))
        let middle = CGPoint(x: Self.diameter / 2, y: Self.diameter / 2)
        core.bounds = CGRect(x: 0, y: 0, width: Self.coreSize, height: Self.coreSize)
        core.position = middle
        core.cornerRadius = Self.coreSize / 2

        let ring = CAShapeLayer()
        ring.frame = bounds
        let line = Comet.width
        ring.path = CGPath(ellipseIn: CGRect(x: middle.x, y: middle.y, width: 0, height: 0).insetBy(dx: (line - Self.orbit) / 2, dy: (line - Self.orbit) / 2), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = .black
        ring.lineWidth = line
        turning.frame = bounds
        turning.transform = CATransform3DMakeRotation(-.pi / 2, 0, 0, 1)
        // One mask for all of them: it's what costs the most to draw.
        turning.mask = ring
        for (i, comet) in comets.enumerated() {
            comet.place(in: bounds, orbit: Self.orbit)
            comet.layer.opacity = i == 0 ? 1 : 0
            turning.addSublayer(comet.layer)
        }
        dot.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        dot.cornerRadius = 4
        dot.position = CGPoint(x: Self.diameter - 9, y: 9)
        dot.opacity = 0
        layer?.addSublayer(turning)
        layer?.addSublayer(core)
        layer?.addSublayer(dot)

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
        list.isHidden = true
        list.onPick = { [weak self] in self?.onPick($0) }
        addSubview(list)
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
        let works = state == .working, isMany = works && workers > Self.mostComets
        setAccessibilityLabel(name + "，展開")
        setAccessibilityValue(text)
        resolved {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.swap)
            let size = works ? isMany ? Self.countSize : Self.coreSize : workers > 0 ? Self.smallBadgeSize : Self.badgeSize
            core.bounds.size = CGSize(width: size, height: size)
            core.cornerRadius = size / 2
            core.backgroundColor = color.cgColor
            comets.forEach { $0.color = .controlAccentColor }
            turning.opacity = workers > 0 && !isListOpen ? 1 : 0
            // The comets go on around the icon: they're still at work.
            core.opacity = isListOpen || works && offers ? 0 : 1
            dot.backgroundColor = (mark == .failed ? NSColor.systemRed : .controlAccentColor).cgColor
            dot.opacity = mark == nil || isListOpen ? 0 : 1
            CATransaction.commit()
        }
        let wanted = isListOpen ? "" : offers ? "arrow.up.left.and.arrow.down.right" : symbol
        if !wanted.isEmpty {
            glyph.image = NSImage(systemSymbolName: wanted, accessibilityDescription: nil)!
                .withSymbolConfiguration(.init(pointSize: works ? 14 : workers > 0 ? 11 : 12, weight: works ? .semibold : .bold))
        } else if isMany {
            glyph.image = Self.number(workers)
        }
        glyph.contentTintColor = works && !wanted.isEmpty ? color : .white
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.swap
            glyph.animator().alphaValue = isListOpen || wanted.isEmpty && !isMany ? 0 : 1
            label.animator().alphaValue = isListOpen ? 0 : 1
        }
        let swells = hovering && !hasList
        guard swells != wasHovering else { return }
        wasHovering = swells
        onHover(swells)
    }

    /// Whether it shows that it can be opened; the list says so itself.
    private var offers: Bool { hovering && !hasList }

    private static func number(_ n: Int) -> NSImage {
        let text = NSAttributedString(string: n > 9 ? "9+" : String(n), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: n > 9 ? 9 : 11, weight: .bold), .foregroundColor: NSColor.black,
        ])
        let size = text.size()
        let image = NSImage(size: size, flipped: false) { text.draw(in: $0); return true }
        image.isTemplate = true
        return image
    }

    // MARK: The list

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        // Every move wakes the app, so only where it means something.
        if hasList { options.insert(.mouseMoved) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointed(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        dwelling?.cancel()
        dwelling = nil
        list.highlight(nil)
        guard isListOpen else { return }
        dwelling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.linger))
            guard !Task.isCancelled else { return }
            self?.dwelling = nil
            self?.closeList()
        }
    }

    override func mouseMoved(with event: NSEvent) { pointed(event) }

    private func pointed(_ event: NSEvent) {
        guard hasList, isActive, NSEvent.mouseLocation != pointer else { return }
        if isListOpen {
            dwelling?.cancel()
            dwelling = nil
            return list.highlight(list.index(at: list.convert(event.locationInWindow, from: nil)))
        }
        guard dwelling == nil else { return }
        dwelling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.dwell))
            guard !Task.isCancelled else { return }
            self?.dwelling = nil
            self?.openList()
        }
    }

    func openList() {
        guard hasList, isActive, !isListOpen else { return }
        isListOpen = true
        size = list.show(onList())
        list.frame = NSRect(origin: .zero, size: size)
        list.isHidden = false
        list.isActive = true
        Motion.fade(list, in: true)
        list.enter()
        refresh()
        move()
        onResize()
        listing = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(Motion.glance))
                guard !Task.isCancelled, let self, self.isListOpen else { return }
                let size = self.list.show(self.onList())
                guard size != self.size else { continue }
                self.size = size
                self.list.setFrameSize(size)
                self.onResize()
            }
        }
    }

    func closeList() {
        dwelling?.cancel()
        dwelling = nil
        guard isListOpen else { return }
        isListOpen = false
        listing?.cancel()
        listing = nil
        list.isActive = false
        list.highlight(nil)
        list.isHidden = true
        size = cardSize
        refresh()
        move()
        onResize()
    }

    override func mouseDown(with event: NSEvent) {
        // The whole list would give way otherwise, not the row.
        if !isListOpen { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isListOpen else { return super.mouseUp(with: event) }
        if let i = list.index(at: list.convert(event.locationInWindow, from: nil)) { onPick(list.rows[i].id) }
    }

    /// For the demo build, which leaves the pointer alone.
    func hover(_ on: Bool) { on ? mouseEntered(with: NSEvent()) : mouseExited(with: NSEvent()) }

    private(set) var isMoving = false
    private var isBeating = false
    /// When the comets set off, so that what joins them later is in step.
    private var began: CFTimeInterval = 0

    private func move() {
        let moves = isActive && workers > 0 && !isListOpen
        let beats = moves && state == .working
        if moves != isMoving {
            isMoving = moves
            if moves { race() } else { rest() }
        }
        guard beats != isBeating else { return }
        isBeating = beats
        if beats { beat() } else { settle() }
    }

    private func race() {
        guard !Motion.reduced else { return }
        began = CACurrentMediaTime()
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = CometPath.samples.map { -Double.pi / 2 + $0.turns * 2 * .pi }
        loop(turn, on: turning, "turn", lasting: CometPath.duration)
        trail(min(max(workers, 1), Self.mostComets))
    }

    /// Tails for that many comets.
    private func trail(_ count: Int) {
        let length = Self.tails[count - 1]
        for (i, comet) in comets.enumerated() {
            // Nobody sees the others, once they've faded out.
            guard i < count else { comet.stop(); continue }
            let tail = CAKeyframeAnimation(keyPath: "locations")
            tail.values = CometPath.samples.map { [1 - $0.tail * length, 1 - $0.tail * length / 2, 1] }
            loop(tail, on: comet.tail, "tail", lasting: CometPath.duration)
        }
    }

    private func beat() {
        core.removeAnimation(forKey: "settle")
        if Motion.reduced {
            // Added to the opacity, so that the core can still make way for
            // the icon under the pointer.
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [0, -0.5, 0]
            pulse.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
            pulse.isAdditive = true
            began = CACurrentMediaTime()
            return loop(pulse, on: core, "beat", lasting: Motion.surge)
        }
        let beat = CAKeyframeAnimation(keyPath: "transform.scale")
        beat.values = CometPath.samples.map { 0.9 + 0.4 * $0.rush }
        loop(beat, on: core, "beat", lasting: CometPath.duration)
    }

    private func loop(_ a: CAKeyframeAnimation, on layer: CALayer, _ key: String, lasting duration: TimeInterval) {
        a.duration = duration
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = Motion.calm
        a.beginTime = layer.convertTime(began, from: nil)
        layer.add(a, forKey: key)
    }

    private func settle() {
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
    }

    private func rest() {
        // The comets go on while they fade out.
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.swap) { [weak self] in
            guard let self, !self.isMoving else { return }
            self.turning.removeAnimation(forKey: "turn")
            self.comets.forEach { $0.stop() }
        }
    }
}

/// A bright head with a tail behind it, on a ring that's cut out elsewhere.
private final class Comet {
    static let width: CGFloat = 2.5
    let layer = CALayer()
    let tail = CAGradientLayer()
    private let head = CALayer()

    var color = NSColor.controlAccentColor {
        didSet {
            head.backgroundColor = color.cgColor
            tail.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.15).cgColor, color.cgColor]
        }
    }

    func place(in bounds: CGRect, orbit: CGFloat) {
        layer.frame = bounds
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        tail.type = .conic
        // Without any to begin with, they wouldn't animate.
        tail.locations = [0, 0.5, 1]
        tail.startPoint = CGPoint(x: 0.5, y: 0.5)
        tail.endPoint = CGPoint(x: 1, y: 0.5)
        tail.bounds = CGRect(x: 0, y: 0, width: orbit, height: orbit)
        tail.position = middle
        // The round end of the tail's bright side.
        head.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.width)
        head.position = CGPoint(x: middle.x + orbit / 2 - Self.width / 2, y: middle.y)
        head.cornerRadius = Self.width / 2
        layer.addSublayer(tail)
        layer.addSublayer(head)
    }

    func stop() { tail.removeAnimation(forKey: "tail") }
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
