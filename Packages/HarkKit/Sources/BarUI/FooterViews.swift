import AppKit
import RunCore

/// Asks whether the agent may do something.
final class PermissionView: NSView {
    var onAnswer: (PermissionRequest.ID, PermissionOption.ID) -> Void = { _, _ in }
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextView(usingTextLayoutManager: false)
    /// Scrolls rather than cuts off: nobody should approve half a command.
    private let detailScroll = NSScrollView()
    private var buttons: [(NSButton, PermissionOption)] = []
    private(set) var request: PermissionRequest?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.isSelectable = false
        addSubview(title)
        detail.isEditable = false
        detail.drawsBackground = false
        detail.font = MarkdownStyle.mono
        detail.textColor = .secondaryLabelColor
        detail.textContainerInset = .zero
        detail.textContainer?.lineFragmentPadding = 0
        detail.textContainer?.widthTracksTextView = true
        detail.isVerticallyResizable = true
        detail.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        detail.autoresizingMask = [.width]
        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.documentView = detail
        addSubview(detailScroll)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ request: PermissionRequest) {
        let hasButtons = self.request?.options == request.options
        self.request = request
        // The detail has all of it when it's longer than fits.
        title.stringValue = request.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        detail.string = request.detail ?? ""
        detailScroll.isHidden = request.detail == nil
        // Buttons are slow to make, and most questions offer the same ones.
        guard !hasButtons else { return Motion.enter(self) }
        buttons.forEach { $0.0.removeFromSuperview() }
        // Refusals to the left, the safest approval at the far right.
        let order: [PermissionOption.Kind] = [.rejectAlways, .rejectOnce, .allowAlways, .allowOnce]
        // An agent with more choices than this isn't asking a question.
        let sorted = request.options.prefix(6).enumerated().sorted {
            let (a, b) = (order.firstIndex(of: $0.element.kind)!, order.firstIndex(of: $1.element.kind)!)
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
        buttons = sorted.map { option in
            let b = NSButton(title: option.label, target: self, action: #selector(pressed(_:)))
            b.bezelStyle = .push
            b.controlSize = .large
            b.lineBreakMode = .byTruncatingTail
            if option.id == primary?.id {
                b.bezelColor = .controlAccentColor
                b.toolTip = "⌘↩"
            }
            addSubview(b)
            return (b, option)
        }
        Motion.enter(self)
    }

    /// What ⌘↩ chooses: allowing this once, never allowing for good.
    var primary: PermissionOption? { request?.options.first { $0.kind == .allowOnce } }

    @objc private func pressed(_ sender: NSButton) {
        guard let request, let option = buttons.first(where: { $0.0 === sender })?.1 else { return }
        onAnswer(request.id, option.id)
    }

    /// Lay out for a width and return the height needed.
    func arrange(width: CGFloat) -> CGFloat {
        let gap: CGFloat = 8
        title.preferredMaxLayoutWidth = width
        let th = ceil(title.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        // Text fields draw 2 pt in from their edge.
        title.frame = NSRect(x: -2, y: 0, width: width + 4, height: th)
        var y = th
        if !detailScroll.isHidden, let lm = detail.layoutManager, let tc = detail.textContainer {
            // The container follows the view, so the view comes first.
            detail.frame.size.width = width
            tc.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            lm.ensureLayout(for: tc)
            let h = ceil(lm.usedRect(for: tc).height)
            detailScroll.frame = NSRect(x: 0, y: y + 6, width: width, height: min(h, 120))
            detail.frame.size = NSSize(width: width, height: h)
            if h > 120 { detailScroll.flashScrollers() }
            y += 6 + min(h, 120)
        }
        y += 12
        let sizes = buttons.map { b, _ in
            let s = b.intrinsicContentSize
            return NSSize(width: max(s.width + 8, 72), height: s.height)
        }
        let row = sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, sizes.count - 1))
        if row <= width {
            var x = width - row
            for (i, (b, _)) in buttons.enumerated() {
                b.frame = NSRect(x: x, y: y, width: sizes[i].width, height: sizes[i].height)
                x += sizes[i].width + gap
            }
            return y + (sizes.map(\.height).max() ?? 0)
        }
        // Too long for one row: stack them, the usual choice first.
        for (i, (b, _)) in buttons.enumerated().reversed() {
            b.frame = NSRect(x: 0, y: y, width: width, height: sizes[i].height)
            y += sizes[i].height + 6
        }
        return y - 6
    }
}

/// What went wrong, or what's being waited for, under the prompt.
final class NoticeView: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.imageScaling = .scaleNone
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 8
        label.isSelectable = true
        label.cell?.truncatesLastVisibleLine = true
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private(set) var isError = false
    var message: String { label.stringValue }

    func show(_ message: String, isError: Bool) {
        self.isError = isError
        icon.image = NSImage(systemSymbolName: isError ? "exclamationmark.circle.fill" : "arrow.down.circle", accessibilityDescription: isError ? "錯誤" : nil)!
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        icon.contentTintColor = isError ? .systemRed : .secondaryLabelColor
        label.stringValue = message
        Motion.enter(self)
    }

    func arrange(width: CGFloat) -> CGFloat {
        let w = width - 24
        label.preferredMaxLayoutWidth = w
        let h = ceil(label.sizeThatFits(NSSize(width: w, height: .greatestFiniteMagnitude)).height)
        icon.frame = NSRect(x: 0, y: 0, width: 16, height: 16)
        label.frame = NSRect(x: 24, y: 0, width: w, height: h)
        return max(h, 16)
    }
}

/// Copies the reply. Shown while the pointer is over it.
final class CopyButton: RoundButton {
    private let glyph = NSImageView()
    private let disc = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        disc.frame = bounds
        disc.cornerRadius = bounds.width / 2
        layer?.addSublayer(disc)
        glyph.frame = bounds
        glyph.imageScaling = .scaleNone
        glyph.image = Self.symbol("square.on.square")
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        setAccessibilityLabel("複製回覆")
        toolTip = "複製回覆"
        refresh()
    }

    private static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))!
    }

    func confirm() {
        glyph.setSymbolImage(Self.symbol("checkmark"), contentTransition: .replace.downUp)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.glyph.setSymbolImage(Self.symbol("square.on.square"), contentTransition: .replace.downUp)
        }
    }

    override func refresh() {
        resolved {
            disc.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(hovering ? 0.95 : 0.8).cgColor
            glyph.contentTintColor = hovering ? .labelColor : .secondaryLabelColor
        }
    }
}
