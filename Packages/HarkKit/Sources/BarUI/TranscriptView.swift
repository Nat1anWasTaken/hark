import AppKit
import RunCore

/// One step the agent takes, on one line.
final class ActivityRow: NSView {
    static let height: CGFloat = 20
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var state: Activity.State?

    override var isFlipped: Bool { true }

    init(_ activity: Activity) {
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        icon.imageScaling = .scaleNone
        icon.setAccessibilityElement(false)
        addSubview(icon)
        addSubview(label)
        update(activity)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 0, y: 2, width: 16, height: 16)
        label.frame = NSRect(x: 22, y: 1, width: max(0, bounds.width - 22), height: 18)
    }

    func update(_ activity: Activity) {
        // Titles can be whole commands; keep to the first line.
        let title = activity.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        label.stringValue = title
        label.toolTip = activity.title
        guard activity.state != state else { return }
        let first = state == nil
        state = activity.state
        let (name, color): (String, NSColor) = switch activity.state {
        case .running: ("circle.dotted", .controlAccentColor)
        case .done: ("checkmark", .secondaryLabelColor)
        case .failed: ("xmark", .systemRed)
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))!
        icon.removeAllSymbolEffects()
        if first { icon.image = image } else { icon.setSymbolImage(image, contentTransition: .replace.downUp) }
        icon.contentTintColor = color
        if activity.state == .running, !Motion.reduced { icon.addSymbolEffect(.rotate, options: .repeat(.continuous)) }
        label.setAccessibilityValue(activity.state == .running ? "進行中" : activity.state == .done ? "完成" : "失敗")
    }

    /// The run is over: nothing is in progress any more.
    func settle() {
        if state == .running { icon.removeAllSymbolEffects(); icon.contentTintColor = .tertiaryLabelColor }
    }
}

/// The reply: text and steps in the order they came.
final class TranscriptView: NSView {
    private enum Block {
        case text(StreamingText)
        case activity(ActivityRow)
        var view: NSView {
            switch self {
            case .text(let v): v
            case .activity(let v): v
            }
        }
    }

    private let scroll = FollowingScrollView()
    private let document = FlippedView()
    private let mask = CAGradientLayer()
    private var blocks: [Block] = []
    private var rows: [String: ActivityRow] = [:]
    private var buffer: [RunEvent] = []
    private var isSettled = false
    private var offset = Spring(0, Motion.follow)
    private var follows = true
    private(set) var contentHeight: CGFloat = 0
    /// Height the visible part is heading for; the bar may still be growing.
    var targetHeight: CGFloat = 0
    /// Something arrived or moved, so frames are needed.
    var needsFrames: () -> Void = {}

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        scroll.onUserScroll = { [weak self] in self?.userScrolled() }
        addSubview(scroll)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Bytes of text put in place at a time.
    private static let piece = 8192

    /// The reply as it was sent, for copying, including what isn't shown yet.
    var plainText: String {
        let waiting = buffer.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
        return (blocks.compactMap { if case .text(let t) = $0 { t.raw } else { nil } }.joined(separator: "\n") + waiting)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEmpty: Bool { blocks.isEmpty && buffer.isEmpty }
    /// Whether everything that came in is shown.
    var isDrained: Bool { buffer.isEmpty }

    func reset() {
        blocks.forEach { $0.view.removeFromSuperview() }
        blocks = []
        rows = [:]
        buffer = []
        isSettled = false
        contentHeight = 0
        follows = true
        offset = Spring(0, Motion.follow)
        scroll.contentView.scroll(to: .zero)
        updateMask()
    }

    /// Queue text or an activity; it's shown on the next frame.
    func add(_ event: RunEvent) {
        switch (buffer.last, event) {
        case (.text(let old)?, .text(let new)): buffer[buffer.count - 1] = .text(old + new)
        // Only the last redraw of a line is ever seen.
        case (.rewriteLine?, .rewriteLine): buffer[buffer.count - 1] = event
        default: buffer.append(event)
        }
        needsFrames()
    }

    /// Nothing more is coming.
    func settle() {
        isSettled = true
        if buffer.isEmpty { rows.values.forEach { $0.settle() } }
    }

    /// Show what's queued. Returns whether the content changed height.
    @discardableResult func flush() -> Bool {
        guard !buffer.isEmpty else { return false }
        // A lot of output is laid out over several frames, so it never holds
        // up the animations or the keyboard.
        let limit = CACurrentMediaTime() + 0.006
        var done = 0
        while done < buffer.count, CACurrentMediaTime() < limit {
            let event = buffer[done]
            done += 1
            switch event {
            case .text(let s):
                let end = s.utf8.count > Self.piece ? s.index(s.startIndex, offsetBy: Self.piece / 4, limitedBy: s.endIndex) ?? s.endIndex : s.endIndex
                if end < s.endIndex {
                    done -= 1
                    buffer[done] = .text(String(s[end...]))
                }
                let part = String(s[..<end])
                openText(for: part)?.add(part)
            case .rewriteLine(let s): openText(for: s)?.rewriteLine(s)
            case .activity(let a):
                if let row = rows[a.id] {
                    row.update(a)
                } else {
                    let row = ActivityRow(a)
                    rows[a.id] = row
                    append(.activity(row))
                }
            default: break
            }
        }
        buffer.removeFirst(done)
        if isSettled, buffer.isEmpty { rows.values.forEach { $0.settle() } }
        return arrange()
    }

    private func openText(for s: String) -> StreamingText? {
        if case .text(let t)? = blocks.last { return t }
        // Blank text between two steps isn't worth a block.
        guard s.contains(where: { !$0.isWhitespace }) else { return nil }
        let t = StreamingText.make()
        blocks.append(.text(t))
        document.addSubview(t)
        return t
    }

    private func append(_ block: Block) {
        blocks.append(block)
        document.addSubview(block.view)
        Motion.enter(block.view)
    }

    @discardableResult private func arrange() -> Bool {
        let width = bounds.width
        guard width > 0 else { return false }
        var y: CGFloat = 0
        var lastWasRow: Bool?
        for block in blocks {
            let height: CGFloat
            let isRow: Bool
            switch block {
            case .text(let t): height = t.height(width: width); isRow = false
            case .activity: height = ActivityRow.height; isRow = true
            }
            if let lastWasRow, height > 0 { y += lastWasRow && isRow ? 4 : 10 }
            let frame = NSRect(x: 0, y: y, width: width, height: height)
            if block.view.frame != frame { block.view.frame = frame }
            y += height
            if height > 0 { lastWasRow = isRow }
        }
        let changed = y != contentHeight
        contentHeight = y
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y, 1))
        return changed
    }

    override func layout() {
        super.layout()
        let widthChanged = scroll.frame.width != bounds.width
        scroll.frame = bounds
        if widthChanged { arrange() }
        updateMask()
    }

    // MARK: Following

    private func userScrolled() {
        let y = scroll.contentView.bounds.origin.y
        follows = y >= contentHeight - bounds.height - 12
        offset = Spring(y, Motion.follow)
        updateMask()
    }

    /// Advance animations. Returns whether anything still moves.
    func tick(_ dt: CGFloat) -> Bool {
        var moving = !buffer.isEmpty
        for case .text(let t) in blocks.suffix(3) where t.tick(TimeInterval(dt)) { moving = true }
        if follows {
            offset.target = max(0, contentHeight - targetHeight)
            if !offset.settled || offset.value != offset.target {
                if Motion.reduced { offset.snap() } else { offset.step(dt) }
                scroll.contentView.scroll(to: NSPoint(x: 0, y: offset.value))
                scroll.reflectScrolledClipView(scroll.contentView)
                updateMask()
                moving = moving || !offset.settled
            }
        }
        return moving
    }

    // MARK: Edges

    private func updateMask() {
        guard contentHeight > bounds.height + 1, bounds.height > 0 else {
            if layer?.mask != nil { layer?.mask = nil }
            return
        }
        if layer?.mask == nil { layer?.mask = mask }
        let y = scroll.contentView.bounds.origin.y
        let edge = min(18 / bounds.height, 0.5)
        // Fades in over the first few points scrolled, rather than popping.
        let above = 1 - min(1, max(0, y) / 18)
        let below = 1 - min(1, max(0, contentHeight - bounds.height - y) / 18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        mask.colors = [above, 1, 1, below].map { CGColor(gray: 0, alpha: $0) }
        mask.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        mask.startPoint = CGPoint(x: 0.5, y: 0)
        mask.endPoint = CGPoint(x: 0.5, y: 1)
        CATransaction.commit()
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class FollowingScrollView: NSScrollView {
    var onUserScroll: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(
            self, selector: #selector(didScroll), name: NSScrollView.didLiveScrollNotification, object: self
        )
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func didScroll() { onUserScroll() }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onUserScroll()
    }
}
