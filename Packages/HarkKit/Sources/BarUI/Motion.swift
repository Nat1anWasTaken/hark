import AppKit
import QuartzCore

/// Every timing the bar uses, in one place.
enum Motion {
    /// Panel growing and shrinking.
    static let resize = (response: CGFloat(0.36), damping: CGFloat(0.88))
    /// The menu, which has to keep up with typing.
    static let menu = (response: CGFloat(0.28), damping: CGFloat(0.92))
    /// The bar shrinking into a ball and growing back.
    static let ball = (response: CGFloat(0.40), damping: CGFloat(0.92))
    /// Scrolling along with new text.
    static let follow = (response: CGFloat(0.45), damping: CGFloat(1.0))

    /// The menu keeping up with the arrow keys.
    static let scroll = (response: CGFloat(0.26), damping: CGFloat(1.0))

    /// The bar expanding out of nothing, and closing up the same way. Like the
    /// ball but sooner, as someone waits to type.
    static let unfold = (response: CGFloat(0.28), damping: CGFloat(0.92))
    /// The dot that says a key was noticed, coming and going.
    static let dot = (response: CGFloat(0.2), damping: CGFloat(0.85))
    static let undot: TimeInterval = 0.1
    /// How long closing up takes to look done. It only fades from then on, or
    /// nobody would see it move.
    static let folding: TimeInterval = 0.17
    static let foldFade: TimeInterval = 0.09
    /// Where nothing changes shape.
    static let plainFade: TimeInterval = 0.14

    /// New text fading in.
    static let textFade: TimeInterval = 0.28
    static let rowFade: TimeInterval = 0.22
    static let rowRise: CGFloat = 6
    static let swap: TimeInterval = 0.18

    /// How long connecting may take before the microphone shows it, so a
    /// quick connection doesn't flicker.
    static let patience: TimeInterval = 0.3
    /// One way of the wave through the bars while connecting.
    static let wave: TimeInterval = 0.7
    /// The bars changing colour, and how much later each one outwards does.
    static let tint: TimeInterval = 0.3
    static let ripple: TimeInterval = 0.06
    /// Enough for the small bars, which move for as long as someone talks.
    /// Each frame costs the window server a redraw of the glass around them.
    static let calm = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

    /// For the few moments when something on the ball changes places.
    static let smooth = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)

    /// How long the ball says one thing before the next, so that it can be read.
    static let glance: TimeInterval = 0.8

    /// The comet round the ball speeding up and slowing down once.
    static let surge: TimeInterval = 1.5
    /// How much wider it gets under the pointer.
    static let swell: CGFloat = 6

    /// How long the ball says what one agent did while others still work.
    static let card: TimeInterval = 8
    /// How long the pointer rests on the ball before it lists what there is,
    /// and how long the list waits for it to come back.
    static let dwell: TimeInterval = 0.12
    static let linger: TimeInterval = 0.18
    /// How long ⌘ is held before the tabs show their numbers, so that the
    /// usual shortcuts don't make them flicker.
    static let hint: TimeInterval = 0.25
    /// How far a reply comes from, or goes, when another takes its place.
    static let shift: CGFloat = 28
    /// How long ⌘W may be pressed again to mean it.
    static let confirm: TimeInterval = 3

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Bring a view to where it's been put from `distance` away, or from where
    /// it is right now if it's still on its way.
    static func slide(_ view: NSView, from distance: CGFloat) {
        guard !reduced, view.window?.isVisible == true, let layer = view.layer else { return }
        let key = "slide", path = "transform.translation.y"
        let left = layer.animation(forKey: key) == nil ? 0 : layer.presentation()?.value(forKeyPath: path) as? CGFloat ?? 0
        guard abs(distance + left) > 0.5 else { return }
        let a = CASpringAnimation(perceptualDuration: 0.22, bounce: 0.06)
        a.keyPath = path
        // From far away it would only streak through the list.
        a.fromValue = min(max(distance + left, -120), 120)
        a.toValue = 0
        a.duration = a.settlingDuration
        layer.add(a, forKey: key)
    }

    /// Fade a view in, or out and be done with it.
    static func fade(_ view: NSView, in entering: Bool, then: (@MainActor () -> Void)? = nil) {
        guard view.window?.isVisible == true, let layer = view.layer else { then?(); return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = entering ? 0 : layer.presentation()?.opacity ?? 1
        a.toValue = entering ? 1 : 0
        a.duration = entering ? swap : 0.1
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let then { CATransaction.setCompletionBlock { MainActor.assumeIsolated { then() } } }
        if !entering { layer.opacity = 0 }
        layer.add(a, forKey: "fade")
        CATransaction.commit()
    }

    /// Bring something to where it's been put from `distance` away. Each one
    /// adds to those still going on, so changing course halfway is smooth: no
    /// speed is lost, and nothing has to be read back from the screen.
    static func glide(_ layer: CALayer?, _ path: String, by distance: CGFloat) {
        guard !reduced, abs(distance) > 0.5, let layer else { return }
        let a = CASpringAnimation(perceptualDuration: 0.32, bounce: 0.16)
        a.keyPath = path
        a.isAdditive = true
        a.fromValue = distance
        a.toValue = 0
        a.duration = a.settlingDuration
        layer.add(a, forKey: nil)
    }

    /// Scaled about the middle; a view's layer is anchored at its corner.
    static func scaled(_ s: CGFloat, in b: CGRect) -> CATransform3D {
        let toCentre = CATransform3DMakeTranslation(-b.midX, -b.midY, 0)
        let scale = CATransform3DConcat(toCentre, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(scale, CATransform3DMakeTranslation(b.midX, b.midY, 0))
    }

    /// Something small changed what it says.
    static func pop(_ view: NSView) {
        guard !reduced, view.window?.isVisible == true, let layer = view.layer else { return }
        let a = CASpringAnimation(perceptualDuration: 0.34, bounce: 0.45)
        a.keyPath = "sublayerTransform"
        a.fromValue = scaled(0.5, in: view.bounds)
        a.toValue = CATransform3DIdentity
        a.duration = a.settlingDuration
        layer.add(a, forKey: "pop")
    }

    /// Something new takes its place among others.
    static func growIn(_ view: NSView) {
        guard view.window?.isVisible == true, let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = swap
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "grow.fade")
        guard !reduced else { return }
        let a = CASpringAnimation(perceptualDuration: 0.34, bounce: 0.28)
        a.keyPath = "sublayerTransform"
        a.fromValue = scaled(0.7, in: view.bounds)
        a.toValue = CATransform3DIdentity
        a.duration = a.settlingDuration
        layer.add(a, forKey: "grow")
    }

    /// And leaves it again, for good.
    static func shrinkAway(_ view: NSView, then: @escaping @MainActor () -> Void) {
        fade(view, in: false, then: then)
        guard !reduced, let layer = view.layer else { return }
        let a = CABasicAnimation(keyPath: "sublayerTransform")
        a.toValue = scaled(0.8, in: view.bounds)
        a.duration = 0.1
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        layer.add(a, forKey: "shrink")
    }

    /// Move a view aside and fade it out, or bring it in from there. Only
    /// what's on the screen changes, so the view can be used again.
    static func pass(_ view: NSView, in entering: Bool, from distance: CGFloat, then: (@MainActor () -> Void)? = nil) {
        guard view.window?.isVisible == true, let layer = view.layer else { then?(); return }
        let opacity = layer.animation(forKey: "pass") == nil ? (entering ? 0 : 1) : layer.presentation()?.opacity ?? 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.toValue = entering ? 1 : 0
        fade.duration = entering ? 0.2 : 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = entering
        CATransaction.begin()
        if let then { CATransaction.setCompletionBlock { MainActor.assumeIsolated { then() } } }
        layer.add(fade, forKey: "pass")
        CATransaction.commit()
        guard !reduced else { return }
        if entering {
            layer.removeAnimation(forKey: "pass.away")
            glide(layer, "transform.translation.x", by: distance)
        } else {
            let away = CABasicAnimation(keyPath: "transform.translation.x")
            away.fromValue = 0
            away.toValue = distance
            away.isAdditive = true
            away.duration = 0.16
            away.timingFunction = CAMediaTimingFunction(name: .easeOut)
            away.fillMode = .forwards
            away.isRemovedOnCompletion = false
            layer.add(away, forKey: "pass.away")
        }
    }

    /// It's out of the way: forget how it got there.
    static func passed(_ view: NSView) {
        view.layer?.removeAnimation(forKey: "pass")
        view.layer?.removeAnimation(forKey: "pass.away")
    }

    /// Fade a view's layer in while it rises into place.
    static func enter(_ view: NSView, after delay: TimeInterval = 0) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = rowFade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let begin = delay == 0 ? 0 : layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        (fade.beginTime, fade.fillMode) = (begin, .backwards)
        layer.add(fade, forKey: "enter.fade")
        guard !reduced else { return }
        let rise = CASpringAnimation(perceptualDuration: 0.34, bounce: 0)
        rise.keyPath = "transform.translation.y"
        // The bar's views are flipped, so a positive offset starts lower.
        rise.fromValue = rowRise
        rise.toValue = 0
        rise.duration = rise.settlingDuration
        (rise.beginTime, rise.fillMode) = (begin, .backwards)
        layer.add(rise, forKey: "enter.rise")
    }
}

/// A damped spring that keeps its velocity when the target changes, so an
/// interrupted animation carries on from where it is.
struct Spring {
    var value: CGFloat
    var target: CGFloat
    var velocity: CGFloat = 0
    private(set) var response: CGFloat
    private(set) var damping: CGFloat

    init(_ value: CGFloat, _ feel: (response: CGFloat, damping: CGFloat)) {
        self.value = value
        target = value
        response = feel.response
        damping = feel.damping
    }

    /// Head somewhere else, with another feel but the speed it has.
    mutating func head(for target: CGFloat, _ feel: (response: CGFloat, damping: CGFloat)) {
        self.target = target
        response = feel.response
        damping = feel.damping
    }

    var settled: Bool { abs(value - target) < 0.25 && abs(velocity) < 4 }

    mutating func step(_ dt: CGFloat) {
        let omega = 2 * .pi / response
        var left = min(dt, 0.05)
        while left > 0 {
            let h = min(left, 1 / 480)
            let a = -omega * omega * (value - target) - 2 * damping * omega * velocity
            velocity += a * h
            value += velocity * h
            left -= h
        }
        if settled { snap() }
    }

    mutating func snap() {
        value = target
        velocity = 0
    }
}

/// Calls `tick` once per screen refresh until it returns false. There is no
/// display link, and so no wakeups, while nothing moves.
final class FrameLoop: NSObject {
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private let tick: (CGFloat) -> Bool
    /// Seconds between frames, for measuring in the demo build.
    var onFrame: ((CFTimeInterval, CFTimeInterval) -> Void)?

    init(view: NSView, tick: @escaping (CGFloat) -> Bool) {
        self.view = view
        self.tick = tick
    }

    var isRunning: Bool { link != nil }

    func start() {
        guard link == nil, let view, view.window != nil else { return }
        let l = view.displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        last = 0
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ l: CADisplayLink) {
        let dt = last == 0 ? l.duration : l.timestamp - last
        last = l.timestamp
        onFrame?(dt, l.duration)
        if !tick(CGFloat(dt)) { stop() }
    }
}
