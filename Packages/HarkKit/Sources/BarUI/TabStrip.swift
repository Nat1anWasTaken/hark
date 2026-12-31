import AppKit

/// What's to be seen of a tab without opening it.
struct TabLook: Equatable {
    let id: Int
    var title: String
    var state: TabState
}

/// The conversations there are, in the order they were begun, so that each
/// keeps its number. Everything here is moved by Core Animation: the app does
/// nothing per frame.
final class TabStrip: NSView {
    static let height: CGFloat = 40
    private static let inset: CGFloat = 12
    private static let gap: CGFloat = 4
    private static let tabHeight: CGFloat = 28
    private static let top: CGFloat = 9

    var onPick: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }

    private(set) var tabs: [TabLook] = []
    private(set) var selected = 0
    private var items: [Int: TabItem] = [:]
    private let pill = CALayer()

    /// Say which number leads to which tab.
    var showsNumbers = false { didSet { if showsNumbers != oldValue { number() } } }
    /// Out of sight, so nothing needs to turn.
    var isActive = false { didSet { if isActive != oldValue { items.values.forEach { $0.icon.isActive = isActive } } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pill.cornerRadius = Self.tabHeight / 2
        pill.cornerCurve = .continuous
        // Grows to the right, as its tab does.
        pill.anchorPoint = .zero
        layer?.addSublayer(pill)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("對話")
        colour()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colour()
    }

    private func colour() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
            CATransaction.commit()
        }
    }

    func show(_ new: [TabLook], selected index: Int, animated: Bool) {
        guard new != tabs || index != selected else { return }
        let animated = animated && window?.isVisible == true
        let moves = new.map(\.id) != tabs.map(\.id) || new.map(\.title) != tabs.map(\.title) || index != selected
        let wasEmpty = items.isEmpty
        tabs = new
        selected = index
        var gone = items
        for tab in new {
            gone[tab.id] = nil
            let item = items[tab.id] ?? add(tab.id)
            item.isSelected = tab.id == index
            item.look = tab
        }
        for (id, item) in gone {
            items[id] = nil
            if animated { Motion.shrinkAway(item) { item.removeFromSuperview() } } else { item.removeFromSuperview() }
        }
        number()
        if moves { arrange(animated: animated && !wasEmpty) }
    }

    private func add(_ id: Int) -> TabItem {
        let item = TabItem()
        item.icon.isActive = isActive
        item.onPick = { [weak self] in self?.onPick(id) }
        item.onClose = { [weak self] in self?.onClose(id) }
        items[id] = item
        addSubview(item)
        return item
    }

    override func setFrameSize(_ size: NSSize) {
        guard size != frame.size else { return }
        super.setFrameSize(size)
        arrange(animated: false)
    }

    private func arrange(animated: Bool) {
        guard bounds.width > 0, !tabs.isEmpty else { return }
        let room = bounds.width - 2 * Self.inset - Self.gap * CGFloat(tabs.count - 1)
        var widths = tabs.map { items[$0.id]!.naturalWidth }
        if widths.reduce(0, +) > room {
            // The narrow ones keep their width; the rest share what's left.
            var left = room, waiting = widths.count
            for i in widths.indices.sorted(by: { widths[$0] < widths[$1] }) {
                widths[i] = min(widths[i], (left / CGFloat(waiting)).rounded(.down))
                left -= widths[i]
                waiting -= 1
            }
        }
        var x = Self.inset
        for (tab, width) in zip(tabs, widths) {
            let item = items[tab.id]!, old = item.frame
            let new = NSRect(x: x, y: Self.top, width: width, height: Self.tabHeight)
            item.frame = new
            if animated {
                // One that's new comes out of nowhere, not out of the corner.
                if old.isEmpty { Motion.growIn(item) } else { Motion.glide(item.layer, "position.x", by: old.minX - new.minX) }
            }
            if tab.id == selected {
                let before = pill.frame
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                pill.frame = new
                CATransaction.commit()
                if animated {
                    Motion.glide(pill, "position.x", by: before.minX - new.minX)
                    Motion.glide(pill, "bounds.size.width", by: before.width - new.width)
                }
            }
            x += width + Self.gap
        }
    }

    private func number() {
        for (i, tab) in tabs.enumerated() {
            // As in browsers, 9 is the last one, however many there are.
            items[tab.id]?.icon.number = !showsNumbers ? nil : i < 8 ? i + 1 : i == tabs.count - 1 ? 9 : nil
        }
    }

    /// For the tests.
    func frame(of id: Int) -> NSRect? { items[id]?.frame }
}

private final class TabItem: NSView {
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let left: CGFloat = 8
    private static let textX: CGFloat = 29
    private static let right: CGFloat = 12

    let icon = StateIcon()
    private let label = NSTextField(labelWithString: "")
    private(set) var naturalWidth: CGFloat = 0
    var onPick: () -> Void = {}
    var onClose: () -> Void = {}
    private var closing = false

    var isSelected = false { didSet { label.textColor = isSelected ? .labelColor : .secondaryLabelColor } }
    var look: TabLook? {
        didSet {
            guard let look, look != oldValue else { return }
            icon.state = look.state
            if look.title != oldValue?.title {
                label.stringValue = look.title
                toolTip = look.title
                naturalWidth = min(190, max(64, ceil(label.intrinsicContentSize.width) + Self.textX + Self.right))
            }
            setAccessibilityLabel([look.title, look.state.name].filter { !$0.isEmpty }.joined(separator: "，"))
        }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        label.font = Self.font
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
        addSubview(icon)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        icon.setFrameOrigin(NSPoint(x: Self.left, y: (size.height - StateIcon.size) / 2))
        label.frame = NSRect(x: Self.textX - 2, y: 6, width: max(0, size.width - Self.textX - Self.right + 4), height: 17)
    }

    override func accessibilityValue() -> Any? { isSelected }
    override func accessibilityPerformPress() -> Bool { onPick(); return true }

    // MARK: Pointer

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { icon.isClose = true }
    override func mouseExited(with event: NSEvent) { icon.isClose = false }

    /// At once, like tabs elsewhere; only closing waits for the button to be
    /// let go.
    override func mouseDown(with event: NSEvent) {
        closing = icon.isClose && isOnIcon(event)
        if !closing { onPick() }
    }

    override func mouseUp(with event: NSEvent) {
        if closing, isOnIcon(event) { onClose() }
        closing = false
    }

    private func isOnIcon(_ event: NSEvent) -> Bool {
        let p = convert(event.locationInWindow, from: nil)
        return bounds.contains(p) && p.x < Self.textX - 2
    }
}
