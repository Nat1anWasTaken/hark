import AppKit
import RunCore

/// The commands that fit what's being typed. Only rows in view exist, each
/// drawn once; moving them is up to Core Animation.
final class CommandMenu: NSView {
    static let rowHeight: CGFloat = 34
    private static let padding: CGFloat = 8
    /// The half row tells that there are more.
    private static let maxRows: CGFloat = 6.5

    var onPick: (Int) -> Void = { _ in }
    var onHover: (Int) -> Void = { _ in }
    var needsFrames: () -> Void = {}

    private(set) var isOpen = false
    private(set) var matches: [CommandMatch] = []
    private(set) var selected = 0

    private let scroll = FollowingScrollView()
    private let document = FlippedView()
    private let pill = PillView()
    private let fade = EdgeFade()
    private var rows: [String: CommandRow] = [:]
    private var nameWidth: CGFloat = 0
    private var offset = Spring(0, Motion.scroll)
    private var pressed: Int?
    private var room = CGFloat.infinity

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.verticalScrollElasticity = .allowed
        scroll.documentView = document
        scroll.onUserScroll = { [weak self] in self?.userScrolled() }
        addSubview(scroll)
        document.addSubview(pill)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("指令")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Content

    /// The names get a column as wide as the longest, whichever are shown, so
    /// that nothing shifts sideways while typing.
    func fitNames(of commands: [Command]) {
        let widest = commands.map { CommandRow.width(of: $0.name) }.max() ?? 0
        let new = min(ceil(widest), 250)
        guard new != nameWidth else { return }
        nameWidth = new
        rows.values.forEach { $0.nameWidth = new }
    }

    func show(_ new: [CommandMatch], selecting index: Int) {
        let wasOpen = isOpen
        let before = visibleY
        matches = new
        selected = index
        // Its own size first, as where things go depends on it.
        isOpen = false
        setFrameSize(NSSize(width: bounds.width, height: fittingHeight(room: room)))
        isOpen = true
        isHidden = false
        document.frame = NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
        if !wasOpen { rows.values.forEach { $0.removeFromSuperview() }; rows = [:] }
        // Straight there: the rows themselves move from where they were seen.
        offset = Spring(target(for: index, from: 0), Motion.scroll)
        scrollToOffset()
        placeRows(movingFrom: wasOpen ? before : nil)
        placePill(from: wasOpen ? before : nil)
        if !wasOpen {
            layer?.removeAnimation(forKey: "leave")
            Motion.enter(self)
        }
    }

    func select(_ index: Int) {
        guard index != selected, matches.indices.contains(index) else { return }
        selected = index
        placePill(from: visibleY)
        offset.target = target(for: index, from: offset.target)
        if Motion.reduced || window?.isVisible != true {
            offset.snap()
            scrollToOffset()
            placeRows()
        } else if !offset.settled {
            needsFrames()
        }
    }

    /// The rows stay while the surface closes over them.
    func close() {
        guard isOpen else { return }
        isOpen = false
        pressed = nil
        guard let layer else { return }
        let leave = CABasicAnimation(keyPath: "opacity")
        leave.fromValue = layer.presentation()?.opacity ?? 1
        leave.toValue = 0
        leave.duration = Motion.swap
        leave.fillMode = .forwards
        leave.isRemovedOnCompletion = false
        layer.add(leave, forKey: "leave")
    }

    /// Out of sight; nothing of it needs to be kept.
    func clear() {
        guard !isOpen, !isHidden else { return }
        isHidden = true
        layer?.removeAllAnimations()
        rows.values.forEach { $0.removeFromSuperview() }
        rows = [:]
        matches = []
    }

    // MARK: Layout

    private var contentHeight: CGFloat { CGFloat(matches.count) * Self.rowHeight + 2 * Self.padding }

    /// The height for up to `room`, but always enough for a row.
    func fittingHeight(room: CGFloat) -> CGFloat {
        self.room = room
        let least = Self.rowHeight + 2 * Self.padding
        return min(contentHeight, max(least, min(room, Self.maxRows * Self.rowHeight + Self.padding)))
    }

    private func rowFrame(_ i: Int) -> NSRect {
        NSRect(x: 0, y: Self.padding + CGFloat(i) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
    }

    override func setFrameSize(_ size: NSSize) {
        guard size != frame.size else { return }
        super.setFrameSize(size)
        scroll.frame = bounds
        document.frame.size.width = size.width
        guard isOpen else { return }
        // There may be room for the selected row now, or no longer.
        offset.target = target(for: selected, from: offset.target)
        offset.snap()
        scrollToOffset()
        placeRows()
        placePill(from: visibleY)
    }

    private var visibleY: CGFloat { scroll.contentView.bounds.origin.y }

    /// Rows in view, and those that will be when scrolling is over.
    private var wanted: Range<Int> {
        let top = min(visibleY, offset.target), bottom = max(visibleY, offset.target) + bounds.height
        let first = Int(((top - Self.padding) / Self.rowHeight).rounded(.down))
        let last = Int(((bottom - Self.padding) / Self.rowHeight).rounded(.up))
        let from = min(max(0, first), matches.count)
        return from..<min(max(from, last), matches.count)
    }

    /// - Parameter before: how far it was scrolled when the matches were
    ///   others. Rows still there go to their new places from where they were
    ///   on screen. Nil when nothing is supposed to move.
    private func placeRows(movingFrom before: CGFloat? = nil) {
        var gone = rows
        for i in wanted {
            let match = matches[i], frame = rowFrame(i)
            if let row = rows[match.command.name] {
                gone[match.command.name] = nil
                if let before, row.frame != frame { Motion.slide(row, from: row.frame.minY - before + visibleY - frame.minY) }
                row.frame = frame
                row.match = match
            } else {
                let row = CommandRow(match, nameWidth: nameWidth)
                row.frame = frame
                row.onPress = { [weak self] in self?.pick($0) }
                rows[match.command.name] = row
                document.addSubview(row)
                if before != nil { Motion.fade(row, in: true) }
            }
        }
        for (name, row) in gone {
            rows[name] = nil
            if before != nil, !matches.contains(where: { $0.command.name == name }) {
                Motion.fade(row, in: false) { row.removeFromSuperview() }
            } else {
                row.removeFromSuperview()
            }
        }
    }

    private func placePill(from before: CGFloat?) {
        guard matches.indices.contains(selected) else { return }
        let frame = rowFrame(selected).insetBy(dx: 10, dy: 0)
        if let before, pill.frame != frame { Motion.slide(pill, from: pill.frame.minY - before + visibleY - frame.minY) }
        pill.frame = frame
    }

    // MARK: Scrolling

    /// The least scrolling that shows a row and half of the one beyond it.
    private func target(for index: Int, from y: CGFloat) -> CGFloat {
        let row = rowFrame(index), more = Self.rowHeight / 2
        let low = row.maxY + more - bounds.height, high = row.minY - more
        return max(0, min(max(min(y, high), low), contentHeight - bounds.height))
    }

    private func scrollToOffset() {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset.value))
        scroll.reflectScrolledClipView(scroll.contentView)
        fade.update(self, scrolled: visibleY, of: contentHeight)
    }

    private func userScrolled() {
        guard isOpen else { return }
        offset = Spring(visibleY, Motion.scroll)
        placeRows()
        fade.update(self, scrolled: visibleY, of: contentHeight)
    }

    /// Advance scrolling. Returns whether it still moves.
    func tick(_ dt: CGFloat) -> Bool {
        guard isOpen, offset.value != offset.target else { return false }
        offset.step(dt)
        scrollToOffset()
        placeRows()
        return !offset.settled
    }

    // MARK: Pointer

    /// Everything goes here, not to the rows, so that they can come and go.
    override func hitTest(_ point: NSPoint) -> NSView? { isOpen && frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with event: NSEvent) { scroll.scrollWheel(with: event) }

    private func index(at event: NSEvent) -> Int? {
        let p = document.convert(event.locationInWindow, from: nil)
        let i = Int(((p.y - Self.padding) / Self.rowHeight).rounded(.down))
        return matches.indices.contains(i) && bounds.contains(convert(event.locationInWindow, from: nil)) ? i : nil
    }

    /// Only when the pointer moves: rows moving under it mean nothing.
    override func mouseMoved(with event: NSEvent) {
        guard isOpen, let i = index(at: event), i != selected else { return }
        onHover(i)
    }

    /// Hovering doesn't scroll, or the rows would run from the pointer.
    func highlight(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        selected = index
        placePill(from: visibleY)
    }

    override func mouseDown(with event: NSEvent) { pressed = index(at: event) }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        if isOpen, let i = index(at: event), i == pressed { onPick(i) }
    }

    private func pick(_ name: String) {
        if isOpen, let i = matches.firstIndex(where: { $0.command.name == name }) { onPick(i) }
    }
}

/// Behind the selected row.
private final class PillView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor }
}

private final class CommandRow: NSView {
    private static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let inset: CGFloat = 22

    var match: CommandMatch { didSet { if match != oldValue { needsDisplay = true } } }
    var nameWidth: CGFloat { didSet { if nameWidth != oldValue { needsDisplay = true } } }
    var onPress: (String) -> Void = { _ in }

    override var isFlipped: Bool { true }

    init(_ match: CommandMatch, nameWidth: CGFloat) {
        self.match = match
        self.nameWidth = nameWidth
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    static func width(of name: String) -> CGFloat { ("/" + name as NSString).size(withAttributes: [.font: font]).width }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsDisplay = true }
        super.setFrameSize(size)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let command = match.command
        let name = NSMutableAttributedString(string: "/", attributes: Self.style(Self.font, .tertiaryLabelColor))
        for (i, c) in command.name.enumerated() {
            let typed = match.typed.isEmpty || match.typed.contains(i)
            name.append(NSAttributedString(string: String(c), attributes: Self.style(Self.font, typed ? .labelColor : .secondaryLabelColor)))
        }
        if !match.isChoice { draw(name, x: Self.inset, width: nameWidth + 1) }

        var right = bounds.width - Self.inset
        // Says that Hark does this itself, and stays out of the way otherwise.
        if let origin = command.origin {
            let label = NSAttributedString(string: origin, attributes: Self.style(.systemFont(ofSize: 11, weight: .medium), .tertiaryLabelColor))
            let width = ceil(label.size().width)
            draw(label, x: right - width, width: width + 1)
            right -= width + 14
        }
        let x = match.isChoice ? Self.inset : Self.inset + nameWidth + 16
        let style = match.isChoice ? Self.style(Self.font, .labelColor) : Self.style(.systemFont(ofSize: 13), .secondaryLabelColor)
        draw(NSAttributedString(string: command.description, attributes: style), x: x, width: right - x)
    }

    private func draw(_ s: NSAttributedString, x: CGFloat, width: CGFloat) {
        let height = ceil(s.size().height)
        s.draw(with: NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    private static func style(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    override func accessibilityLabel() -> String? { match.isChoice ? match.command.description : "/" + match.command.name }
    override func accessibilityHelp() -> String? { match.isChoice ? match.command.origin : match.command.description }
    override func accessibilityPerformPress() -> Bool { onPress(match.command.name); return true }
}
