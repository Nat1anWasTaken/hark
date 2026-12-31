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
        if !isPaused { turn() }
        label.setAccessibilityValue(activity.state == .running ? "進行中" : activity.state == .done ? "完成" : "失敗")
    }

    /// Out of sight, so the icon needn't turn.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused { icon.removeAllSymbolEffects() } else { turn() }
        }
    }

    private func turn() {
        if state == .running, !Motion.reduced { icon.addSymbolEffect(.rotate, options: .repeat(.continuous)) }
    }

    /// The run is over: nothing is in progress any more.
    func settle() {
        guard state == .running else { return }
        state = nil
        icon.removeAllSymbolEffects()
        icon.contentTintColor = .tertiaryLabelColor
    }
}

/// What the user told the agent while it was at work.
final class SteerRow: NSView {
    private static let padding = NSSize(width: 10, height: 6)
    private let label = NSTextField(wrappingLabelWithString: "")

    override var isFlipped: Bool { true }

    init(_ text: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        label.stringValue = text
        label.font = .systemFont(ofSize: 14)
        label.textColor = .labelColor
        // It's there as a reminder, not to be read in full.
        label.maximumNumberOfLines = 4
        label.cell?.truncatesLastVisibleLine = true
        label.toolTip = text
        label.setAccessibilityLabel("你說：\(text)")
        addSubview(label)
        colour()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// As wide as its text, up to the width there is.
    func size(width: CGFloat) -> NSSize {
        let room = NSSize(width: width - 2 * Self.padding.width, height: .greatestFiniteMagnitude)
        let text = label.cell?.cellSize(forBounds: NSRect(origin: .zero, size: room)) ?? .zero
        return NSSize(width: min(width, ceil(text.width) + 2 * Self.padding.width), height: ceil(text.height) + 2 * Self.padding.height)
    }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: Self.padding.width, dy: Self.padding.height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colour()
    }

    private func colour() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        }
    }
}

/// The reply: text and steps in the order they came.
final class TranscriptView: NSView {
    private enum Block {
        case text(StreamingText)
        case activity(ActivityRow)
        case steer(SteerRow)
        var view: NSView {
            switch self {
            case .text(let v): v
            case .activity(let v): v
            case .steer(let v): v
            }
        }
    }

    private let scroll = FollowingScrollView()
    private let document = FlippedView()
    private let fade = EdgeFade()
    private var blocks: [Block] = []
    private var rows: [String: ActivityRow] = [:]
    private var buffer: [RunEvent] = []
    private var isSettled = false
    private var offset = Spring(0, Motion.follow)
    private var follows = true
    /// A reply from before is there at its end, without scrolling to it.
    private var jumps = false
    /// So is what came in while nobody was looking.
    private var catchesUp = false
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

    /// What the agent said last, after all its steps, including what isn't
    /// shown yet.
    var lastReply: String {
        var said = "", before = "", known = Set(rows.keys)
        func step() {
            if said.contains(where: { !$0.isWhitespace }) { before = said }
            said = ""
        }
        for block in blocks { if case .text(let t) = block { said = t.raw } else { step() } }
        for event in buffer {
            switch event {
            case .text(let s): said += s
            case .rewriteLine(let s): said = said.prefix(upTo: said.lastIndex(of: "\n").map(said.index(after:)) ?? said.startIndex) + s
            case .activity(let a): if known.insert(a.id).inserted { step() }
            case .steered: step()
            default: break
            }
        }
        step()
        return before
    }

    var isEmpty: Bool { blocks.isEmpty && buffer.isEmpty }
    /// Whether any of it came from the agent.
    var hasReply: Bool {
        blocks.contains { if case .steer = $0 { false } else { true } } || buffer.contains { if case .steered = $0 { false } else { true } }
    }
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
        jumps = false
        offset = Spring(0, Motion.follow)
        scroll.contentView.scroll(to: .zero)
        updateMask()
    }

    /// Out of sight: what comes in is only kept, until this is turned off.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            rows.values.forEach { $0.isPaused = isPaused }
            // What came in meanwhile is there, without scrolling through it.
            if !isPaused { catchesUp = !buffer.isEmpty; flush() }
        }
    }

    /// Queue text or an activity; it's shown on the next frame.
    func add(_ event: RunEvent) {
        switch (buffer.last, event) {
        case (.text(let old)?, .text(let new)): buffer[buffer.count - 1] = .text(old + new)
        // Only the last redraw of a line is ever seen.
        case (.rewriteLine?, .rewriteLine): buffer[buffer.count - 1] = event
        default: buffer.append(event)
        }
        if !isPaused { needsFrames() }
    }

    /// Show a reply that's already over.
    func restore(_ events: [RunEvent]) {
        reset()
        jumps = true
        events.forEach(add)
        settle()
        flush()
    }

    /// Nothing more is coming.
    func settle() {
        isSettled = true
        if buffer.isEmpty { rows.values.forEach { $0.settle() } }
    }

    /// Show what's queued. Returns whether the content changed height.
    @discardableResult func flush() -> Bool {
        guard !buffer.isEmpty, !isPaused else { return false }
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
            case .steered(let s): append(.steer(SteerRow(s)))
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
            var x: CGFloat = 0, w = width
            let isRow: Bool
            switch block {
            case .text(let t): height = t.height(width: width); isRow = false
            case .activity: height = ActivityRow.height; isRow = true
            case .steer(let row):
                let size = row.size(width: width * 0.8)
                (x, w, height, isRow) = (width - size.width, size.width, size.height, false)
            }
            if let lastWasRow, height > 0 { y += lastWasRow && isRow ? 4 : 10 }
            let frame = NSRect(x: x, y: y, width: w, height: height)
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
        for case .text(let t) in blocks where t.tick(TimeInterval(dt)) { moving = true }
        if follows {
            offset.target = max(0, contentHeight - targetHeight)
            if !offset.settled || offset.value != offset.target {
                if Motion.reduced || jumps || catchesUp { offset.snap() } else { offset.step(dt) }
                scroll.contentView.scroll(to: NSPoint(x: 0, y: offset.value))
                scroll.reflectScrolledClipView(scroll.contentView)
                updateMask()
                moving = moving || !offset.settled
            }
        }
        if buffer.isEmpty { catchesUp = false }
        return moving
    }

    private func updateMask() { fade.update(self, scrolled: scroll.contentView.bounds.origin.y, of: contentHeight) }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Tells when it's scrolled by hand.
final class FollowingScrollView: NSScrollView {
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
