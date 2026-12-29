import AppKit

/// Shared behaviour of the bar's round buttons: press feedback, hover,
/// VoiceOver, and never taking focus from the text.
class RoundButton: NSView {
    static let size: CGFloat = 32
    var onPress: () -> Void = {}
    var isEnabled = true { didSet { if isEnabled != oldValue { refresh() } } }
    private(set) var hovering = false
    private var pressed = false

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.size, height: Self.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Update colours and glyphs. Called on state and appearance changes.
    func refresh() {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }

    /// Notice a pointer that was there first, or forget one that's still there.
    func updateHover(_ possible: Bool) {
        let over = possible && window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } == true
        guard over != hovering else { return }
        hovering = over
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        press(true)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        press(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress()
        return true
    }

    override func isAccessibilityEnabled() -> Bool { isEnabled }

    private func press(_ down: Bool) {
        pressed = down
        guard !Motion.reduced, let layer else { return }
        let from = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
        let to = Self.scaled(down ? 0.88 : 1, in: bounds)
        let spring = CASpringAnimation(perceptualDuration: 0.25, bounce: down ? 0 : 0.3)
        spring.keyPath = "sublayerTransform"
        spring.fromValue = from
        spring.toValue = to
        spring.duration = spring.settlingDuration
        layer.sublayerTransform = to
        layer.add(spring, forKey: "press")
    }

    /// Scaled about the centre; a view's layer is anchored at its corner.
    private static func scaled(_ s: CGFloat, in b: CGRect) -> CATransform3D {
        let toCentre = CATransform3DMakeTranslation(-b.midX, -b.midY, 0)
        let scale = CATransform3DConcat(toCentre, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(scale, CATransform3DMakeTranslation(b.midX, b.midY, 0))
    }

    /// Resolve dynamic colours for layers.
    func resolved(_ body: () -> Void) {
        effectiveAppearance.performAsCurrentDrawingAppearance(body)
    }
}

/// Send, which becomes a progress ring with a stop button while running.
final class SendButton: RoundButton {
    private let disc = CALayer()
    private let ring = CAShapeLayer()
    private let glyph = NSImageView()
    var isRunning = false { didSet { if isRunning != oldValue { runningChanged() } } }
    /// Out of sight, so the ring needn't turn.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { ring.removeAnimation(forKey: "spin") } else if isRunning { spin() }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let b = bounds
        disc.frame = b
        disc.cornerRadius = b.width / 2
        layer?.addSublayer(disc)

        ring.frame = b
        ring.path = CGPath(ellipseIn: b.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.strokeStart = 0
        ring.strokeEnd = 0.28
        ring.opacity = 0
        layer?.addSublayer(ring)

        glyph.frame = b
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        glyph.image = Self.symbol("arrow.up", 15)
        refresh()
        setAccessibilityLabel("送出")
    }

    private static func symbol(_ name: String, _ size: CGFloat) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    }

    private func runningChanged() {
        glyph.setSymbolImage(
            isRunning ? Self.symbol("stop.fill", 11) : Self.symbol("arrow.up", 15),
            contentTransition: .replace.downUp.byLayer
        )
        setAccessibilityLabel(isRunning ? "停止" : "送出")
        if isRunning {
            if !isPaused { spin() }
        } else {
            // Let the ring fade out before it stops turning.
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.swap) { [weak self] in
                guard let self, !self.isRunning else { return }
                self.ring.removeAnimation(forKey: "spin")
            }
        }
        refresh()
    }

    private func spin() {
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.toValue = 2 * Double.pi
        // Slower when motion is reduced, but still visibly working.
        spin.duration = Motion.reduced ? 2.4 : 0.9
        spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
    }

    override func refresh() {
        resolved {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Motion.swap)
            let on = isEnabled && !isRunning
            disc.backgroundColor = on
                ? NSColor.controlAccentColor.cgColor
                : NSColor.labelColor.withAlphaComponent(isRunning && hovering ? 0.12 : 0.07).cgColor
            ring.strokeColor = NSColor.controlAccentColor.cgColor
            ring.opacity = isRunning ? 1 : 0
            CATransaction.commit()
            glyph.contentTintColor = on ? .white : isRunning ? .labelColor : .tertiaryLabelColor
        }
    }
}

/// Microphone, which becomes bars that follow the voice while listening.
final class MicButton: RoundButton {
    private let glyph = NSImageView()
    private let bars: [CALayer] = (0..<5).map { _ in CALayer() }
    private var history = [CGFloat](repeating: 0, count: 3)
    private let hover = CALayer()
    var isListening = false { didSet { if isListening != oldValue { listeningChanged() } } }

    /// Listening, but the speech service hasn't answered yet.
    var isConnecting = false { didSet { if isConnecting != oldValue { connectingChanged() } } }
    /// Connecting has taken long enough to show.
    private(set) var isWaiting = false
    private var patience: Task<Void, Never>?

    /// Recording is over but the last words are still on their way.
    var isSettling = false {
        didSet {
            guard isSettling != oldValue else { return }
            if isSettling { glyph.addSymbolEffect(.pulse, options: .repeat(.continuous)) } else { glyph.removeAllSymbolEffects() }
            refresh()
        }
    }

    private static let barWidth: CGFloat = 3
    private static let gap: CGFloat = 2.5
    private static let minBar: CGFloat = 4
    private static let maxBar: CGFloat = 20

    override init(frame: NSRect) {
        super.init(frame: frame)
        hover.frame = bounds
        hover.cornerRadius = bounds.width / 2
        hover.opacity = 0
        layer?.addSublayer(hover)

        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        glyph.image = NSImage(systemSymbolName: "mic", accessibilityDescription: nil)!.withSymbolConfiguration(config)
        glyph.frame = bounds
        glyph.imageScaling = .scaleNone
        glyph.wantsLayer = true
        glyph.setAccessibilityElement(false)
        addSubview(glyph)

        let total = CGFloat(bars.count) * Self.barWidth + CGFloat(bars.count - 1) * Self.gap
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.minBar)
            bar.position = CGPoint(
                x: bounds.midX - total / 2 + Self.barWidth / 2 + CGFloat(i) * (Self.barWidth + Self.gap),
                y: bounds.midY
            )
            bar.cornerRadius = Self.barWidth / 2
            bar.opacity = 0
            layer?.addSublayer(bar)
        }
        refresh()
        setAccessibilityLabel("語音輸入")
    }

    private func listeningChanged() {
        setAccessibilityLabel(isListening ? "停止聆聽" : "語音輸入")
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.swap)
        for (i, bar) in bars.enumerated() {
            bar.opacity = isListening ? 1 : 0
            bar.bounds.size.height = Self.minBar
            guard isListening, !Motion.reduced else { continue }
            // The bars open outwards from the middle.
            let grow = CASpringAnimation(perceptualDuration: 0.35, bounce: 0.35)
            grow.keyPath = "transform.scale.y"
            grow.fromValue = 0
            grow.toValue = 1
            grow.beginTime = CACurrentMediaTime() + Double(abs(i - 2)) * 0.03
            grow.fillMode = .backwards
            grow.duration = grow.settlingDuration
            bar.add(grow, forKey: "grow")
        }
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.swap
            glyph.animator().alphaValue = isListening ? 0 : 1
        }
        history = history.map { _ in 0 }
        // Bars that are leaving keep their colour.
        if isListening { isWaiting = false }
        refresh()
    }

    private func connectingChanged() {
        patience?.cancel()
        patience = nil
        setAccessibilityValue(isConnecting ? "正在連線" : nil)
        if isConnecting {
            patience = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Motion.patience))
                guard !Task.isCancelled, let self, self.isConnecting else { return }
                self.isWaiting = true
                self.tint()
                self.startWave()
            }
        } else if isWaiting {
            stopWave()
            guard isListening else { return }
            isWaiting = false
            tint()
        }
    }

    private var barColor: NSColor { isWaiting ? .secondaryLabelColor : .controlAccentColor }

    /// Bring the bars to their colour, from the middle outwards.
    private func tint() {
        resolved {
            let color = barColor.cgColor
            for (i, bar) in bars.enumerated() {
                let a = CABasicAnimation(keyPath: "backgroundColor")
                a.fromValue = bar.presentation()?.backgroundColor ?? bar.backgroundColor
                a.toValue = color
                a.duration = Motion.tint
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                if !Motion.reduced {
                    a.beginTime = CACurrentMediaTime() + Double(abs(i - 2)) * Motion.ripple
                    a.fillMode = .backwards
                }
                Self.still { bar.backgroundColor = color }
                bar.add(a, forKey: "tint")
            }
        }
    }

    /// A soft wave running outwards, as the voice does. It only touches the
    /// opacity: the heights still follow the voice.
    private func startWave() {
        guard !Motion.reduced else { return }
        for (i, bar) in bars.enumerated() {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1
            a.toValue = 0.3
            a.duration = Motion.wave
            a.autoreverses = true
            a.repeatCount = .infinity
            a.preferredFrameRateRange = Motion.calm
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.beginTime = CACurrentMediaTime() + Double(abs(i - 2)) * Motion.wave / 4
            bar.add(a, forKey: "wave")
        }
    }

    /// Carry on from wherever the wave is to where the bars belong.
    private func stopWave() {
        for bar in bars where bar.animation(forKey: "wave") != nil {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = bar.presentation()?.opacity ?? bar.opacity
            a.toValue = bar.opacity
            a.duration = isListening ? Motion.tint : Motion.swap
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.removeAnimation(forKey: "wave")
            bar.add(a, forKey: "opacity")
        }
    }

    private static func still(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// Input level from 0 to 1. The middle bar shows the newest one and it
    /// moves outwards from there.
    func setLevel(_ level: CGFloat) {
        guard isListening else { return }
        history.insert(max(0, min(1, level)), at: 0)
        history.removeLast()
        for (i, bar) in bars.enumerated() {
            let d = abs(i - 2)
            let reach: CGFloat = [1, 0.8, 0.55][d]
            // In whole points, so the noise of a quiet room rarely moves them
            // and there is nothing to draw.
            let height = (Self.minBar + (Self.maxBar - Self.minBar) * history[d] * reach).rounded()
            guard height != bar.bounds.height else { continue }
            let a = CABasicAnimation(keyPath: "bounds.size.height")
            a.fromValue = bar.presentation()?.bounds.height ?? bar.bounds.height
            a.toValue = height
            a.duration = 0.09
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            a.preferredFrameRateRange = Motion.calm
            Self.still { bar.bounds.size.height = height }
            bar.add(a, forKey: "level")
        }
    }

    override func refresh() {
        resolved {
            hover.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
            hover.opacity = hovering && !isListening ? 1 : 0
            Self.still { for bar in bars { bar.backgroundColor = barColor.cgColor } }
            glyph.contentTintColor = isSettling ? .controlAccentColor : isEnabled ? .secondaryLabelColor : .quaternaryLabelColor
        }
    }
}
