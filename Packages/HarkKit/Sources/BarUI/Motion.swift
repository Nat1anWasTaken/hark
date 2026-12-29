import AppKit
import QuartzCore

/// Every timing the bar uses, in one place.
enum Motion {
    /// Panel growing and shrinking.
    static let resize = (response: CGFloat(0.36), damping: CGFloat(0.88))
    /// Scrolling along with new text.
    static let follow = (response: CGFloat(0.45), damping: CGFloat(1.0))

    static let showScale: CGFloat = 0.97
    static let showFade: TimeInterval = 0.14
    static let hideFade: TimeInterval = 0.10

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

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func showSpring(_ keyPath: String) -> CASpringAnimation {
        let a = CASpringAnimation(perceptualDuration: 0.3, bounce: 0.12)
        a.keyPath = keyPath
        a.duration = a.settlingDuration
        return a
    }

    /// Fade a view's layer in while it rises into place.
    static func enter(_ view: NSView) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = rowFade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "enter.fade")
        guard !reduced else { return }
        let rise = CASpringAnimation(perceptualDuration: 0.34, bounce: 0)
        rise.keyPath = "transform.translation.y"
        // The bar's views are flipped, so a positive offset starts lower.
        rise.fromValue = rowRise
        rise.toValue = 0
        rise.duration = rise.settlingDuration
        layer.add(rise, forKey: "enter.rise")
    }
}

/// A damped spring that keeps its velocity when the target changes, so an
/// interrupted animation carries on from where it is.
struct Spring {
    var value: CGFloat
    var target: CGFloat
    var velocity: CGFloat = 0
    let response: CGFloat
    let damping: CGFloat

    init(_ value: CGFloat, _ feel: (response: CGFloat, damping: CGFloat)) {
        self.value = value
        target = value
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
