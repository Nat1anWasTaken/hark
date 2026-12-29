import AppKit

/// Text that arrives in pieces: styled as Markdown, with new pieces fading in.
final class StreamingText: NSTextView {
    /// Past this, a line without a break is appended unstyled.
    private static let longLine = 4000

    private var openLine = ""
    /// Where the current line starts, counting the breaks before it.
    private var openStart = 0
    private var openIsPlain = false
    private var fence: MarkdownStyle.Fence?
    private var fences = 0
    /// Line breaks held back until something follows them, so the text never
    /// ends in blank lines.
    private var breaks = 0
    private var fades: [(range: NSRange, age: TimeInterval)] = []
    private(set) var raw = ""

    static func make() -> StreamingText {
        let storage = NSTextStorage()
        let lm = CodeBlockLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        let v = StreamingText(frame: .zero, textContainer: tc)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.isVerticallyResizable = false
        v.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        // NSTextStorage is owned by nothing else in this stack.
        v.ownedStorage = storage
        return v
    }

    private var ownedStorage: NSTextStorage?
    private var storage: NSTextStorage { ownedStorage! }

    var isEmpty: Bool { storage.length == 0 }

    func add(_ piece: String) {
        guard !piece.isEmpty else { return }
        raw += piece
        let before = storage.length
        storage.beginEditing()
        var rest = Substring(piece)
        while let nl = rest.firstIndex(where: \.isNewline) {
            extend(String(rest[..<nl]))
            closeLine()
            rest = rest[rest.index(after: nl)...]
        }
        extend(String(rest))
        storage.endEditing()
        fadeIn(from: before)
    }

    /// Replace the line being written.
    func rewriteLine(_ line: String) {
        if let nl = raw.lastIndex(where: \.isNewline) {
            raw.removeSubrange(raw.index(after: nl)...)
        } else {
            raw = ""
        }
        storage.replaceCharacters(in: NSRange(location: openStart, length: storage.length - openStart), with: "")
        openLine = ""
        openIsPlain = false
        fades.removeAll { $0.range.location >= openStart }
        let kept = fades
        add(line)
        // A redrawn line changes in place; fading it each time would flicker.
        fades = kept
    }

    private func extend(_ s: String) {
        guard !s.isEmpty else { return }
        if openIsPlain {
            storage.append(MarkdownStyle.plain(s))
            return
        }
        openLine += s
        render()
        if openLine.utf16.count > Self.longLine { openIsPlain = true }
    }

    private func render() {
        let styled: NSAttributedString
        if let fence {
            styled = MarkdownStyle.closes(openLine, fence) ? NSAttributedString() : MarkdownStyle.code(openLine, fence)
        } else if openLine.drop(while: { $0 == " " }).hasPrefix("```") || MarkdownStyle.fenceMarker(openLine) != nil {
            styled = NSAttributedString()
        } else {
            styled = MarkdownStyle.line(openLine)
        }
        // The breaks before this line are drawn along with it: a line can
        // still turn out to be markup that shows nothing.
        let new = NSMutableAttributedString()
        if breaks > 0, styled.length > 0, openStart > 0 {
            var a = storage.attributes(at: openStart - 1, effectiveRange: nil)
            // A break belongs to a code block only when both sides do.
            if fence == nil || a[.codeBlock] as? Int != fence?.id { a[.codeBlock] = nil }
            new.append(NSAttributedString(string: "\n", attributes: a))
            // Blank lines separate paragraphs; a full line each is too much.
            if a[.codeBlock] == nil { a[.paragraphStyle] = MarkdownStyle.blank }
            new.append(NSAttributedString(string: String(repeating: "\n", count: breaks - 1), attributes: a))
        }
        new.append(styled)
        storage.replaceCharacters(in: NSRange(location: openStart, length: storage.length - openStart), with: new)
    }

    private func closeLine() {
        if storage.length > openStart { breaks = 0 }
        if let f = fence {
            if MarkdownStyle.closes(openLine, f) { fence = nil }
            breaks += 1
        } else if let marker = MarkdownStyle.fenceMarker(openLine) {
            fences += 1
            fence = .init(id: fences, marker: marker)
            // Room for the block's own padding.
            breaks = max(breaks, storage.length > 0 ? 2 : 0)
        } else {
            breaks += 1
        }
        openLine = ""
        openIsPlain = false
        openStart = storage.length
    }

    // MARK: Fading

    private func fadeIn(from start: Int) {
        let end = storage.length
        guard !Motion.reduced, end > start, end - start < 20_000 else { return }
        fades.append((NSRange(location: start, length: end - start), 0))
        paintFades()
    }

    /// Returns whether anything is still fading.
    func tick(_ dt: TimeInterval) -> Bool {
        guard !fades.isEmpty else { return false }
        for i in fades.indices { fades[i].age += dt }
        paintFades()
        fades.removeAll { $0.age >= Motion.textFade }
        return !fades.isEmpty
    }

    private func paintFades() {
        guard let lm = layoutManager else { return }
        for f in fades {
            // Closing markup can shorten a line after its fade began.
            let r = NSIntersectionRange(f.range, NSRange(location: 0, length: storage.length))
            guard r.length > 0 else { continue }
            let t = min(1, f.age / Motion.textFade)
            if t >= 1 {
                lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r)
                continue
            }
            let alpha = 1 - (1 - t) * (1 - t)
            storage.enumerateAttributes(in: r) { a, sub, _ in
                let c = a[.link] != nil ? NSColor.controlAccentColor : a[.foregroundColor] as? NSColor ?? .labelColor
                lm.addTemporaryAttribute(.foregroundColor, value: c.withAlphaComponent(c.alphaComponentSafe * alpha), forCharacterRange: sub)
            }
        }
    }

    func height(width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer, storage.length > 0 else { return 0 }
        if frame.width != width { frame.size.width = width }
        lm.ensureLayout(for: tc)
        // A block at the very end draws a little below its last line.
        let tail = storage.attribute(.codeBlock, at: storage.length - 1, effectiveRange: nil) != nil ? 6.0 : 0
        return ceil(lm.usedRect(for: tc).height + tail)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingKeys.perform(event, on: self) || super.performKeyEquivalent(with: event)
    }
}

extension NSColor {
    /// Alpha of any colour; dynamic ones have to be resolved first.
    var alphaComponentSafe: CGFloat { usingColorSpace(.sRGB)?.alphaComponent ?? 1 }
}
