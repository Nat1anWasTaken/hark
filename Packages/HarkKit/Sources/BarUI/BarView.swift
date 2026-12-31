import AppKit
import RunCore

/// The glass surface and everything on it. One surface that changes height;
/// sections below the prompt, or above it at the bottom of the screen, are
/// uncovered as it grows.
final class BarView: NSView {
    static let width: CGFloat = 640
    /// Room around the surface for its shadow and overshoot.
    static let margin: CGFloat = 40
    private static let inset: CGFloat = 22
    private static let promptPadding: CGFloat = 17
    private static let radius: CGFloat = 28

    let prompt = PromptView(placeholder: "想做什麼？")
    let mic = MicButton()
    let send = SendButton()
    /// The reply of the tab on show.
    private(set) var transcript = TranscriptView()
    let strip = TabStrip()
    let permission = PermissionView()
    let notice = NoticeView()
    let commandMenu = CommandMenu()
    private let copyButton = CopyButton()

    enum Footer { case permission, notice }
    private(set) var footer: Footer?

    /// Moves and scales as one; kept apart from the glass so AppKit's own
    /// layout never undoes the animation.
    private let stage = FlippedView()
    private let glass = NSGlassEffectView()
    private let content = FlippedView()
    /// Everything but the ball. Keeps its size and place while the surface
    /// shrinks around it.
    private let sheet = FlippedView()
    let ball = Ball()
    private let line = NSView()
    /// Between the menu and the reply.
    private let menuLine = NSView()
    /// The space the menu, the reply and the footer have right now. They cut off what
    /// doesn't fit yet, so it never covers the prompt or each other.
    private let menuSpace = FlippedView()
    private let replySpace = FlippedView()
    private let footerSpace = FlippedView()

    private var promptHeight = Spring(PromptView.lineHeight, Motion.resize)
    private var replyHeight = Spring(0, Motion.resize)
    private var footerHeight = Spring(0, Motion.resize)
    private var menuHeight = Spring(0, Motion.menu)
    private var stripHeight = Spring(0, Motion.resize)
    /// How much narrower than the bar the surface is.
    private var shrink = Spring(0, Motion.ball)
    /// The ball, or the card it has become.
    private var ballWidth = Spring(Ball.diameter, Motion.ball)
    private var ballHeight = Spring(Ball.diameter, Motion.ball)
    private static let shrunk = width - Ball.diameter
    private(set) var isBall = false
    /// What the surface shrinks into has nothing on it: the bar is opening or
    /// closing, and there's no ball.
    private var isEmpty = false
    /// Fading away or only a dot, so there's nothing to press.
    private var isInert = false
    /// What the bar comes out of and goes back into: smaller than the ball,
    /// as it says less.
    static let dot: CGFloat = 22
    /// Done shrinking: nothing but the ball is there to see.
    private var isResting = false
    private var menuContent: CGFloat = 0
    private var footerContent: CGFloat = 0
    private(set) lazy var loop = FrameLoop(view: self) { [weak self] in self?.tick($0) ?? false }
    /// The tallest the whole surface may get.
    var maxHeight: CGFloat = 560 { didSet { if maxHeight != oldValue { retarget() } } }
    /// The prompt keeps its place at the bottom, with everything else above.
    var growsUp = false { didSet { if growsUp != oldValue { place() } } }
    /// Where along the width the ball is, from 0 to 1.
    var side: CGFloat = 0.5 { didSet { if side != oldValue { place() } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        stage.wantsLayer = true
        addSubview(stage)

        glass.cornerRadius = Self.radius
        glass.style = .regular
        content.wantsLayer = true
        content.layer?.cornerRadius = Self.radius
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        glass.contentView = content
        stage.addSubview(glass)

        line.wantsLayer = true
        line.alphaValue = 0
        menuLine.wantsLayer = true
        menuLine.alphaValue = 0
        for v in [strip, replySpace, footerSpace, menuSpace, prompt, mic, send, line, menuLine] { sheet.addSubview(v) }
        content.addSubview(sheet)
        content.addSubview(ball)
        ball.isHidden = true
        ball.onResize = { [weak self] in self?.ballResized() }
        ball.onHover = { [weak self] in self?.swell($0) }
        replySpace.clipsToBounds = true
        footerSpace.clipsToBounds = true
        menuSpace.clipsToBounds = true
        menuSpace.addSubview(commandMenu)
        replySpace.addSubview(transcript)
        // In there, so that without a reply it can't cover anything else.
        replySpace.addSubview(copyButton)
        footerSpace.addSubview(permission)
        footerSpace.addSubview(notice)
        permission.isHidden = true
        notice.isHidden = true
        copyButton.alphaValue = 0
        copyButton.onPress = { [weak self] in self?.copyReply() }

        prompt.onHeightChange = { [weak self] in self?.promptChanged() }
        transcript.needsFrames = { [weak self] in self?.loop.start() }
        strip.alphaValue = 0
        strip.isActive = true
        commandMenu.needsFrames = { [weak self] in self?.loop.start() }
        applyColours()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Sections

    func showFooter(_ new: Footer?) {
        guard new != footer else { retarget(); return }
        if let footer { fadeOut(footer == .permission ? permission : notice) }
        footer = new
        permission.isHidden = new != .permission
        notice.isHidden = new != .notice
        retarget()
    }

    func resetReply() {
        if !transcript.isEmpty { fadeOut(transcript) }
        transcript.reset()
        retarget()
    }

    /// Show another tab's reply in place of this one. It has been laid out
    /// before, so this costs no more for a long one.
    /// - Parameter forward: whether that tab is further to the right.
    func show(_ new: TranscriptView, forward: Bool, animated: Bool) {
        guard new !== transcript else { return }
        let old = transcript, animated = animated && window?.isVisible == true && !isResting
        old.isPaused = true
        old.needsFrames = {}
        transcript = new
        new.needsFrames = { [weak self] in self?.loop.start() }
        new.frame = NSRect(x: Self.inset, y: 14, width: innerWidth, height: max(1, old.frame.height))
        if new.superview == nil { replySpace.addSubview(new, positioned: .below, relativeTo: copyButton) }
        new.isHidden = false
        new.isPaused = isResting
        pointer(at: nil)
        let shift = forward ? Motion.shift : -Motion.shift
        if animated {
            Motion.pass(new, in: true, from: shift)
            Motion.pass(old, in: false, from: -shift) { [weak self, weak old] in
                // It may be back by now.
                guard let old, old !== self?.transcript else { return }
                // Taken out of the window it would lose what it has drawn, and
                // coming back would take several frames.
                old.isHidden = true
                Motion.passed(old)
            }
        } else {
            old.isHidden = true
            Motion.passed(old)
            Motion.passed(new)
        }
        retarget()
    }

    /// A transcript that's gone for good.
    func drop(_ old: TranscriptView) { if old !== transcript { old.removeFromSuperview() } }

    /// Let go of what the other tabs have drawn. They keep everything else.
    func dropOthers() {
        for case let v as TranscriptView in replySpace.subviews where v !== transcript { v.removeFromSuperview() }
    }

    /// The tabs, which are only there when there's a choice.
    func showTabs(_ tabs: [TabLook], selected: Int, animated: Bool = true) {
        let isNeeded = tabs.count > 1
        // The last one stays in sight while the surface closes over it.
        if isNeeded { strip.show(tabs, selected: selected, animated: animated) }
        let height = isNeeded ? TabStrip.height : 0
        guard height != stripHeight.target else { return }
        stripHeight.target = height
        retarget()
    }

    /// Show a whole reply from before.
    func restoreReply(_ events: [RunEvent]) {
        transcript.restore(events)
        retarget()
    }

    /// Leave a picture of a view behind that fades while the surface closes
    /// over it, so that nothing just vanishes.
    private func fadeOut(_ view: NSView) {
        guard window?.isVisible == true, !isResting, !view.isHidden, view.frame.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let ghost = NSImageView(frame: view.frame)
        ghost.imageScaling = .scaleNone
        ghost.image = image
        ghost.setAccessibilityElement(false)
        view.superview?.addSubview(ghost)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.swap
            ghost.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { ghost.removeFromSuperview() } })
    }

    private var promptWidth: CGFloat { Self.width - Self.inset - 2 * RoundButton.size - 6 - 14 - 12 }
    private var innerWidth: CGFloat { Self.width - 2 * Self.inset }

    /// Asked after every key, and most of them don't change the height.
    private func promptChanged() {
        let height = prompt.fittingHeight(width: promptWidth)
        // A line begun by typing is there at once: growing towards it would
        // scroll the lines above away and back again. One that's deleted is
        // gone at once too, or the text would still slide under the next keys.
        let isBehind = (prompt.isTyped || prompt.isComposing) && !prompt.isDictating && height != promptHeight.value
        guard isBehind || height != promptHeight.target else { return }
        retarget()
        guard isBehind else { return }
        promptHeight.snap()
        place()
        // Before the text view scrolls to the caret.
        prompt.layoutSubtreeIfNeeded()
    }

    /// Work out where the heights should end up, then animate there.
    func retarget() {
        // Nobody sees it; growing back works it all out.
        guard !isResting else { return }
        promptHeight.target = prompt.fittingHeight(width: promptWidth)
        footerContent = switch footer {
        case .permission: permission.arrange(width: innerWidth)
        case .notice: notice.arrange(width: innerWidth)
        case nil: footerContent
        }
        let bar = promptHeight.target + 2 * Self.promptPadding + stripHeight.target
        let wanted = transcript.contentHeight
        // Under a reply, the reply's own padding already sets it apart.
        footerHeight.target = footer == nil ? 0 : footerContent + (wanted > 0 ? 20 : 32)
        if commandMenu.isOpen {
            let least = wanted > 0 ? 80 + Self.replyPadding : 0
            menuContent = commandMenu.fittingHeight(room: maxHeight - bar - footerHeight.target - least)
        }
        menuHeight.target = commandMenu.isOpen ? menuContent : 0
        let room = max(80, maxHeight - bar - menuHeight.target - footerHeight.target - Self.replyPadding)
        transcript.targetHeight = min(wanted, room)
        replyHeight.target = wanted > 0 ? transcript.targetHeight + Self.replyPadding : 0
        if Motion.reduced || window?.isVisible != true { snap() } else { loop.start() }
    }

    private static let replyPadding: CGFloat = 32 // 14 above, 18 below

    /// Shrink into the ball, or grow back into the bar.
    func setBall(_ on: Bool, animated: Bool = true) {
        guard on != isBall || !animated else { return }
        isBall = on
        isEmpty = false
        isInert = false
        shrink.head(for: on ? Self.shrunk : 0, Motion.ball)
        if on {
            ballWidth = Spring(ball.size.width, Motion.ball)
            ballHeight = Spring(ball.size.height, Motion.ball)
        }
        if !on, isResting {
            rest(false)
            // One movement, straight to the size it needs by now.
            retarget()
            snapHeights()
        }
        if !animated || Motion.reduced || window?.isVisible != true { shrink.snap() }
        place()
        if on, shrink.settled { rest(true) } else { loop.start() }
    }

    private func ballResized() {
        guard isBall else { return }
        ballWidth.target = ball.size.width
        ballHeight.target = ball.size.height
        if Motion.reduced || window?.isVisible != true {
            ballWidth.snap()
            ballHeight.snap()
            place()
        } else {
            loop.start()
        }
    }

    /// Stop everything that would go on behind the ball.
    private func rest(_ on: Bool) {
        guard on != isResting else { return }
        isResting = on
        ball.updateHover(on)
        sheet.isHidden = on
        if on { dropOthers() }
        send.isPaused = on
        transcript.isPaused = on
        strip.isActive = !on
        ball.isActive = on && isSeen
        updateTrackingAreas()
    }

    /// Off while the screen is locked or asleep.
    var isSeen = true { didSet { ball.isActive = isResting && isSeen } }

    private func snapHeights() {
        promptHeight.snap()
        replyHeight.snap()
        footerHeight.snap()
        menuHeight.snap()
        stripHeight.snap()
    }

    func snap() {
        snapHeights()
        place()
        loop.start()
    }

    private func tick(_ dt: CGFloat) -> Bool {
        ballWidth.step(dt)
        ballHeight.step(dt)
        let resizing = !ballWidth.settled || !ballHeight.settled
        if isResting {
            place()
            return resizing
        }
        if transcript.flush() { retarget() }
        promptHeight.step(dt)
        replyHeight.step(dt)
        footerHeight.step(dt)
        menuHeight.step(dt)
        stripHeight.step(dt)
        shrink.step(dt)
        place()
        if isBall, shrink.settled {
            rest(true)
            return resizing
        }
        let scrolling = transcript.tick(dt)
        let choosing = commandMenu.tick(dt)
        return scrolling || choosing || (isEmpty && resizing) || ![promptHeight, replyHeight, footerHeight, menuHeight, stripHeight, shrink].allSatisfy(\.settled)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        stage.frame = bounds
        place()
    }

    private func place() {
        let ph = promptHeight.value
        let bar = ph + 2 * Self.promptPadding
        let reply = max(0, replyHeight.value)
        let foot = max(0, footerHeight.value)
        let choices = max(0, menuHeight.value)
        let rest = choices + reply + foot
        let tabs = max(0, stripHeight.value)
        let total = tabs + bar + rest
        // Tops of the prompt's part, the menu next to it, and the rest. A
        // question comes after the reply either way.
        let stripTop = growsUp ? rest : 0
        let barTop = stripTop + tabs
        let menuTop = growsUp ? reply + foot : barTop + bar
        let restTop = growsUp ? 0 : barTop + bar + choices

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let full = NSRect(x: Self.margin, y: growsUp ? bounds.height - Self.margin - total : Self.margin, width: Self.width, height: total)
        var small = NSRect(
            x: full.minX + (Self.width - ballWidth.value) * side, y: growsUp ? full.maxY - ballHeight.value : full.minY,
            width: ballWidth.value, height: ballHeight.value
        )
        if isEmpty {
            // In the middle of where the ball would be.
            let place = NSRect(
                x: full.minX + (Self.width - Ball.diameter) * side, y: growsUp ? full.maxY - Ball.diameter : full.minY,
                width: Ball.diameter, height: Ball.diameter
            )
            let gap = (Ball.diameter - max(1, ballWidth.value)) / 2
            small = place.insetBy(dx: gap, dy: gap)
        }
        let part = shrink.value / Self.shrunk
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * part }
        let surface = part == 0 ? full : NSRect(
            x: between(full.minX, small.minX), y: between(full.minY, small.minY),
            width: between(full.width, small.width), height: between(full.height, small.height)
        )
        let radius = between(Self.radius, min(Ball.diameter, small.height) / 2)
        glass.frame = surface
        if glass.cornerRadius != radius {
            glass.cornerRadius = radius
            content.layer?.cornerRadius = radius
        }
        content.layer?.cornerCurve = part == 1 && small.width == small.height && small.height <= Ball.diameter ? .circular : .continuous
        content.frame = glass.bounds
        sheet.frame = NSRect(origin: NSPoint(x: full.minX - surface.minX, y: full.minY - surface.minY), size: full.size)
        // Gone before the surface cuts deep into the text.
        sheet.alphaValue = min(1, max(0, 1 - part * 2))
        ball.isHidden = part < 0.5 || isEmpty
        ball.isEnabled = isBall
        ball.alphaValue = min(1, max(0, part * 2 - 1))
        ball.frame = NSRect(x: (surface.width - small.width) / 2, y: (surface.height - small.height) / 2, width: small.width, height: small.height)
        // Comes out from behind the edge, already in place next to the prompt.
        strip.frame = NSRect(x: 0, y: barTop - TabStrip.height, width: Self.width, height: TabStrip.height)
        strip.isHidden = tabs == 0
        strip.alphaValue = growsUp ? min(1, max(0, tabs / TabStrip.height * 2 - 1)) : min(1, tabs / TabStrip.height)
        prompt.frame = NSRect(x: Self.inset, y: barTop + Self.promptPadding, width: promptWidth, height: ph)
        let by = barTop + bar - 30 - RoundButton.size / 2
        send.setFrameOrigin(NSPoint(x: Self.width - 14 - RoundButton.size, y: by))
        mic.setFrameOrigin(NSPoint(x: Self.width - 14 - 2 * RoundButton.size - 6, y: by))

        line.frame = NSRect(x: Self.inset, y: growsUp ? rest : barTop + bar - 0.5, width: innerWidth, height: 0.5)
        line.alphaValue = min(1, rest / 30)
        menuLine.frame = NSRect(x: Self.inset, y: growsUp ? menuTop : restTop - 0.5, width: innerWidth, height: 0.5)
        menuLine.alphaValue = min(1, choices / 30, (reply + foot) / 30)
        menuSpace.frame = NSRect(x: 0, y: menuTop, width: Self.width, height: choices)
        commandMenu.frame = NSRect(x: 0, y: 0, width: Self.width, height: menuContent)
        if choices == 0 { commandMenu.clear() }
        // The visible part never exceeds its final size, so growing uncovers
        // the text instead of re-scrolling it.
        replySpace.frame = NSRect(x: 0, y: restTop, width: Self.width, height: reply)
        transcript.frame = NSRect(x: Self.inset, y: 14, width: innerWidth, height: max(0, min(transcript.targetHeight, reply - 14)))
        footerSpace.frame = NSRect(x: 0, y: restTop + reply, width: Self.width, height: foot)
        let fy: CGFloat = reply > 0 ? 0 : 14
        let footSize = NSSize(width: innerWidth, height: footerContent)
        permission.frame = NSRect(origin: NSPoint(x: Self.inset, y: fy), size: footSize)
        notice.frame = permission.frame
        copyButton.setFrameOrigin(NSPoint(x: Self.width - 14 - RoundButton.size, y: 8))
        CATransaction.commit()
    }

    /// The surface in this view's coordinates.
    var surface: NSRect { glass.frame }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    private func applyColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            line.layer?.backgroundColor = NSColor.separatorColor.cgColor
            menuLine.layer?.backgroundColor = NSColor.separatorColor.cgColor
            // Enough body to read over any window, still clearly glass. Dark
            // text over a dark window needs the most.
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            content.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(opaque ? 1 : dark ? 0.5 : 0.78).cgColor
        }
    }

    // MARK: Appearing

    /// Expand out of nothing, the way the bar does out of the ball. On its way
    /// out already, it turns round where it is.
    func unfold(fresh: Bool) {
        isInert = false
        if fresh, !Motion.reduced {
            foldToNothing()
            shrink = Spring(Self.shrunk, Motion.unfold)
        }
        shrink.head(for: 0, Motion.unfold)
        if Motion.reduced { shrink.snap() }
        place()
        loop.start()
    }

    /// Close up into nothing: `unfold` backwards. A ball is small already.
    func fold() {
        isInert = true
        guard !isBall, !Motion.reduced, window?.isVisible == true else { return }
        foldToNothing()
        shrink.head(for: Self.shrunk, Motion.unfold)
        loop.start()
    }

    /// Gone from the screen: be the whole bar again, ready for the next time.
    func left() {
        isInert = false
        setBall(false, animated: false)
        loop.stop()
        dropOthers()
    }

    private func foldToNothing() {
        isEmpty = true
        ballWidth = Spring(Self.dot, Motion.dot)
        ballHeight = ballWidth
    }

    /// Nothing but a dot, where the bar will come out of.
    func showDot(fresh: Bool) {
        isInert = true
        if fresh {
            foldToNothing()
            // Something to see in the very first frame.
            ballWidth.value = Self.dot / 3
            shrink = Spring(Self.shrunk, Motion.unfold)
        }
        ballWidth.target = Self.dot
        ballHeight = ballWidth
        shrink.head(for: Self.shrunk, Motion.unfold)
        place()
        loop.start()
    }

    func hideDot() {
        isInert = true
        ballWidth.target = 0
        ballHeight = ballWidth
        loop.start()
    }

    /// The ball, glass and all, comes towards the pointer.
    private func swell(_ on: Bool) {
        guard let layer = stage.layer, !Motion.reduced else { return }
        let to = on ? Self.scaled(1 + Motion.swell / glass.frame.width, about: CGPoint(x: glass.frame.midX, y: glass.frame.midY)) : CATransform3DIdentity
        let a = CASpringAnimation(perceptualDuration: 0.28, bounce: on ? 0.3 : 0.1)
        a.keyPath = "transform"
        a.fromValue = layer.presentation()?.transform ?? layer.transform
        a.toValue = to
        a.duration = a.settlingDuration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = to
        layer.add(a, forKey: "scale")
        CATransaction.commit()
    }

    /// Scaled about the middle of the prompt, where the eye is, or the ball.
    private static func scaled(_ s: CGFloat, about c: CGPoint) -> CATransform3D {
        let a = CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(a, CATransform3DMakeTranslation(c.x, c.y, 0))
    }

    // MARK: Copying

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // It covers far more than the ball, and would wake Hark for every
        // move of the pointer there.
        guard !isResting else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { pointer(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { pointer(at: nil) }

    private func pointer(at p: NSPoint?) {
        let over = p.map { sheet.convert($0, from: self) }.map {
            replySpace.frame.contains($0)
        } ?? false
        let alpha: CGFloat = over && !transcript.plainText.isEmpty ? 1 : 0
        guard copyButton.alphaValue != alpha else { return }
        copyButton.isEnabled = alpha > 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.swap
            copyButton.animator().alphaValue = alpha
        }
    }

    private func copyReply() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcript.plainText, forType: .string)
        copyButton.confirm()
    }

    /// Let clicks outside the surface through to whatever is behind it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isInert, glass.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}
