import AppKit

/// What the ball grows into under the pointer when there's more than one
/// conversation: one row for each, in the order of the tabs.
final class BallList: NSView {
    struct Row: Equatable {
        let id: Int
        var title: String
        var detail: String
        var state: TabState
    }

    static let width: CGFloat = 320
    private static let rowHeight: CGFloat = 44
    private static let padding: CGFloat = 8
    /// More than this wouldn't fit next to the edge of a small screen.
    static let most = 7
    private static let moreHeight: CGFloat = 26

    private var views: [RowView] = []
    private let pill = CALayer()
    private let more = NSTextField(labelWithString: "")
    private(set) var rows: [Row] = []
    private var highlighted: Int?
    var onPick: (Int) -> Void = { _ in }
    var isActive = false { didSet { if isActive != oldValue { views.forEach { $0.icon.isActive = isActive } } } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pill.cornerRadius = 14
        pill.cornerCurve = .continuous
        pill.opacity = 0
        layer?.addSublayer(pill)
        more.font = .systemFont(ofSize: 12)
        more.textColor = .tertiaryLabelColor
        more.alignment = .center
        addSubview(more)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// - Returns: the size it takes.
    @discardableResult func show(_ all: [Row]) -> NSSize {
        let hidden = max(0, all.count - Self.most)
        let new = Array(all.prefix(Self.most))
        while views.count > new.count { views.removeLast().removeFromSuperview() }
        while views.count < new.count {
            let v = RowView()
            v.icon.isActive = isActive
            v.frame = rowFrame(views.count)
            v.onPress = { [weak self, weak v] in if let id = v?.row?.id { self?.onPick(id) } }
            views.append(v)
            addSubview(v)
        }
        for (v, row) in zip(views, new) { v.row = row }
        rows = new
        var height = CGFloat(new.count) * Self.rowHeight + 2 * Self.padding
        more.isHidden = hidden == 0
        if hidden > 0 {
            more.stringValue = "還有 \(hidden) 個"
            more.frame = NSRect(x: 0, y: height - 4, width: Self.width, height: 16)
            height += Self.moreHeight - 6
        }
        return NSSize(width: Self.width, height: height)
    }

    /// The rows come in one after the other, quickly.
    func enter() {
        for (i, v) in views.enumerated() { Motion.enter(v, after: Double(i) * 0.025) }
    }

    private func rowFrame(_ i: Int) -> NSRect {
        NSRect(x: 0, y: Self.padding + CGFloat(i) * Self.rowHeight, width: Self.width, height: Self.rowHeight)
    }

    func index(at p: NSPoint) -> Int? {
        let i = Int(((p.y - Self.padding) / Self.rowHeight).rounded(.down))
        return bounds.contains(p) && rows.indices.contains(i) ? i : nil
    }

    func highlight(_ index: Int?) {
        guard index != highlighted else { return }
        let before = highlighted
        highlighted = index
        guard let index else { pill.opacity = 0; return }
        let new = rowFrame(index).insetBy(dx: 8, dy: 0)
        let old = pill.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance { pill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor }
        pill.frame = new
        CATransaction.commit()
        pill.opacity = 1
        if before != nil { Motion.glide(pill, "position.y", by: old.midY - new.midY) }
    }

    private final class RowView: NSView {
        let icon = StateIcon()
        private let title = NSTextField(labelWithString: "")
        private let detail = NSTextField(labelWithString: "")
        var onPress: () -> Void = {}
        var row: Row? {
            didSet {
                guard let row, row != oldValue else { return }
                // Before the first one there's nothing to change from.
                icon.state = row.state
                title.stringValue = row.title
                detail.stringValue = row.detail
                detail.isHidden = row.detail.isEmpty
                title.frame.origin.y = row.detail.isEmpty ? 13 : 5
                setAccessibilityLabel([row.title, row.state.name, row.detail].filter { !$0.isEmpty }.joined(separator: "，"))
            }
        }

        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            icon.setFrameOrigin(NSPoint(x: 20, y: 14))
            title.font = .systemFont(ofSize: 13, weight: .medium)
            title.lineBreakMode = .byTruncatingTail
            title.frame = NSRect(x: 44, y: 5, width: BallList.width - 44 - 20, height: 17)
            detail.font = .systemFont(ofSize: 12)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            detail.maximumNumberOfLines = 1
            detail.frame = NSRect(x: 44, y: 22, width: BallList.width - 44 - 20, height: 16)
            for v in [title, detail] { v.setAccessibilityElement(false) }
            for v in [icon, title, detail] { addSubview(v) }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func accessibilityPerformPress() -> Bool { onPress(); return true }
    }
}
