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
    let transcript = TranscriptView()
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
    private var menuContent: CGFloat = 0
    private var footerContent: CGFloat = 0
    private(set) lazy var loop = FrameLoop(view: self) { [weak self] in self?.tick($0) ?? false }
    /// The tallest the whole surface may get.
    var maxHeight: CGFloat = 560 { didSet { if maxHeight != oldValue { retarget() } } }
    /// The prompt keeps its place at the bottom, with everything else above.
    var growsUp = false { didSet { if growsUp != oldValue { place() } } }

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
        for v in [replySpace, footerSpace, menuSpace, prompt, mic, send, line, menuLine, copyButton] { content.addSubview(v) }
        replySpace.clipsToBounds = true
        footerSpace.clipsToBounds = true
        menuSpace.clipsToBounds = true
        menuSpace.addSubview(commandMenu)
        replySpace.addSubview(transcript)
        footerSpace.addSubview(permission)
        footerSpace.addSubview(notice)
        permission.isHidden = true
        notice.isHidden = true
        copyButton.alphaValue = 0
        copyButton.onPress = { [weak self] in self?.copyReply() }

        prompt.onHeightChange = { [weak self] in self?.promptChanged() }
        transcript.needsFrames = { [weak self] in self?.loop.start() }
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

    /// Show a whole reply from before.
    func restoreReply(_ events: [RunEvent]) {
        transcript.restore(events)
        retarget()
    }

    /// Leave a picture of a view behind that fades while the surface closes
    /// over it, so that nothing just vanishes.
    private func fadeOut(_ view: NSView) {
        guard window?.isVisible == true, !view.isHidden, view.frame.height > 1,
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
        // scroll the lines above away and back again.
        let isBehind = (prompt.isTyped || prompt.isComposing) && !prompt.isDictating && height > promptHeight.value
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
        promptHeight.target = prompt.fittingHeight(width: promptWidth)
        footerContent = switch footer {
        case .permission: permission.arrange(width: innerWidth)
        case .notice: notice.arrange(width: innerWidth)
        case nil: footerContent
        }
        let bar = promptHeight.target + 2 * Self.promptPadding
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

    func snap() {
        promptHeight.snap()
        replyHeight.snap()
        footerHeight.snap()
        menuHeight.snap()
        place()
        loop.start()
    }

    private func tick(_ dt: CGFloat) -> Bool {
        if transcript.flush() { retarget() }
        promptHeight.step(dt)
        replyHeight.step(dt)
        footerHeight.step(dt)
        menuHeight.step(dt)
        place()
        let scrolling = transcript.tick(dt)
        let choosing = commandMenu.tick(dt)
        return scrolling || choosing || ![promptHeight, replyHeight, footerHeight, menuHeight].allSatisfy(\.settled)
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
        let total = bar + rest
        // Tops of the prompt's part, the menu next to it, and the rest. A
        // question comes after the reply either way.
        let barTop = growsUp ? rest : 0
        let menuTop = growsUp ? reply + foot : bar
        let restTop = growsUp ? 0 : bar + choices

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.frame = NSRect(x: Self.margin, y: growsUp ? bounds.height - Self.margin - total : Self.margin, width: Self.width, height: total)
        content.frame = glass.bounds
        prompt.frame = NSRect(x: Self.inset, y: barTop + Self.promptPadding, width: promptWidth, height: ph)
        let by = barTop + bar - 30 - RoundButton.size / 2
        send.setFrameOrigin(NSPoint(x: Self.width - 14 - RoundButton.size, y: by))
        mic.setFrameOrigin(NSPoint(x: Self.width - 14 - 2 * RoundButton.size - 6, y: by))

        line.frame = NSRect(x: Self.inset, y: growsUp ? rest : bar - 0.5, width: innerWidth, height: 0.5)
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
        copyButton.setFrameOrigin(NSPoint(x: Self.width - 14 - RoundButton.size, y: restTop + 8))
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

    func animateScale(shown: Bool, completion: (() -> Void)? = nil) {
        guard let layer = stage.layer, !Motion.reduced else { completion?(); return }
        let from = layer.presentation()?.transform ?? layer.transform
        let to = shown ? CATransform3DIdentity : scaled(Motion.showScale)
        let a = Motion.showSpring("transform")
        a.fromValue = shown && layer.animation(forKey: "scale") == nil ? scaled(Motion.showScale) : from
        a.toValue = to
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = to
        layer.add(a, forKey: "scale")
        CATransaction.commit()
        completion?()
    }

    /// Scaled about the middle of the prompt, where the eye is.
    private func scaled(_ s: CGFloat) -> CATransform3D {
        let c = CGPoint(x: bounds.midX, y: growsUp ? bounds.height - Self.margin - 30 : Self.margin + 30)
        let a = CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(a, CATransform3DMakeTranslation(c.x, c.y, 0))
    }

    // MARK: Copying

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { pointer(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { pointer(at: nil) }

    private func pointer(at p: NSPoint?) {
        let over = p.map { content.convert($0, from: self) }.map {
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
        guard glass.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}
