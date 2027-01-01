import AppKit

/// The text field of the bar. Grows with its text up to a few lines.
final class PromptView: NSView, NSTextViewDelegate {
    static let font = NSFont.systemFont(ofSize: 20)
    static let lineHeight: CGFloat = 26
    static let maxLines: CGFloat = 6

    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}
    /// The text was edited by hand, not by dictation.
    var onEdit: () -> Void = {}
    var onHeightChange: () -> Void = {}
    /// The caret or the selection moved, by hand or with the text.
    var onSelect: () -> Void = {}
    /// Asked before a key does anything here. True if that was all.
    var onKey: (Selector) -> Bool = { _ in false }
    /// ↑ on the first line or ↓ on the last. False leaves the key to the text.
    var onOlder: () -> Bool = { false }
    var onNewer: () -> Bool = { false }

    private let scroll = NSScrollView()
    private let text = PromptTextView(usingTextLayoutManager: false)
    /// Whether the text was last changed by typing, rather than put here.
    private(set) var isTyped = false
    /// Where dictated text goes while listening.
    private var dictation: NSRange?
    private var applyingDictation = false
    var isDictating: Bool { dictation != nil }

    override var isFlipped: Bool { true }

    init(placeholder: String) {
        super.init(frame: .zero)
        text.placeholder = placeholder
        text.delegate = self
        text.onCompose = { [weak self] in self?.onHeightChange() }
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.font = Self.font
        text.textColor = .labelColor
        text.insertionPointColor = .controlAccentColor
        text.defaultParagraphStyle = Self.paragraph
        text.typingAttributes = Self.attributes(.labelColor)
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        // A prompt is often a command or a path; leave it as typed.
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.setAccessibilityLabel(placeholder)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = text
        addSubview(scroll)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        if text.frame.width != bounds.width { text.frame.size.width = bounds.width }
        // Whatever was scrolled away for want of room comes back.
        if bounds.height >= fittingHeight(width: bounds.width), bounds.height < Self.lineHeight * Self.maxLines {
            scroll.contentView.scroll(to: .zero)
        }
    }

    // MARK: Content

    var string: String {
        get { text.string }
        set {
            dictation = nil
            isTyped = false
            text.ghost = ""
            text.textStorage?.setAttributedString(NSAttributedString(string: newValue, attributes: Self.attributes(.labelColor)))
            text.setSelectedRange(NSRange(location: (newValue as NSString).length, length: 0))
            text.undoManager?.removeAllActions(withTarget: text)
            text.needsDisplay = true
            onHeightChange()
        }
    }

    /// Shown while there's no text.
    var placeholder: String {
        get { text.placeholder }
        set {
            text.placeholder = newValue
            // Empty only until it's known; the field still needs a name.
            if !newValue.isEmpty { text.setAccessibilityLabel(newValue) }
        }
    }

    var isEditable: Bool {
        get { text.isEditable }
        set {
            guard newValue != text.isEditable else { return }
            text.isEditable = newValue
            text.animator().alphaValue = newValue ? 1 : 0.6
        }
    }

    func focus() { window?.makeFirstResponder(text) }
    func selectAll() { text.selectAll(nil) }

    /// Settle for what an input method has so far.
    func endComposing() {
        guard text.hasMarkedText() else { return }
        text.unmarkText()
        text.inputContext?.discardMarkedText()
    }

    /// Put another text in place of this one, with the caret where it was.
    func swap(to string: String, _ selection: NSRange) {
        if !Motion.reduced, window?.isVisible == true, string != self.string || string.isEmpty {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Motion.swap
            text.wantsLayer = true
            text.layer?.add(fade, forKey: "swap")
        }
        self.string = string
        if NSMaxRange(selection) <= string.utf16.count { self.selection = selection }
    }

    /// As if `string` had just been typed.
    func type(_ string: String) {
        self.string = string
        isTyped = true
    }

    func press(_ key: Selector) { text.doCommand(by: key) }

    var selection: NSRange {
        get { text.selectedRange() }
        set { text.setSelectedRange(newValue) }
    }

    var isAtEnd: Bool { selection == NSRange(location: text.string.utf16.count, length: 0) }
    /// An input method hasn't settled on the text yet.
    var isComposing: Bool { text.hasMarkedText() }

    /// Shown after the text, but not part of it.
    var ghost: String {
        get { text.ghost }
        set { text.ghost = newValue }
    }

    /// Change part of the text in a way that can be undone by itself. What's
    /// already there stays, or undoing would leave all of it selected.
    func replace(_ range: NSRange, with new: String) {
        let same = (text.string as NSString).substring(with: range).commonPrefix(with: new, options: .literal)
        let range = NSRange(location: range.location + same.utf16.count, length: range.length - same.utf16.count)
        let new = String(new.dropFirst(same.count))
        text.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
        text.breakUndoCoalescing()
        text.insertText(new, replacementRange: range)
        text.breakUndoCoalescing()
    }

    /// Height for the current text, between one and `maxLines` lines.
    func fittingHeight(width: CGFloat) -> CGFloat {
        guard let lm = text.layoutManager, let tc = text.textContainer else { return Self.lineHeight }
        if tc.size.width != width { tc.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let h = max(lm.usedRect(for: tc).height, Self.lineHeight)
        return min(ceil(h), Self.lineHeight * Self.maxLines)
    }

    // MARK: Dictation

    func beginDictation() {
        guard dictation == nil else { return }
        text.breakUndoCoalescing()
        let at = text.selectedRange()
        let before = at.location > 0 ? (text.string as NSString).substring(with: NSRange(location: at.location - 1, length: 1)) : ""
        if at.length > 0 { text.textStorage?.replaceCharacters(in: at, with: "") }
        var start = at.location
        // Keep dictated words apart from what's typed before them.
        if let c = before.unicodeScalars.first, c.isASCII, !CharacterSet.whitespacesAndNewlines.contains(c) {
            text.textStorage?.insert(NSAttributedString(string: " ", attributes: Self.attributes(.labelColor)), at: start)
            start += 1
        }
        dictation = NSRange(location: start, length: 0)
    }

    /// Show what was heard: settled text in full colour, the rest lighter.
    func updateDictation(finalized: String, volatile: String) {
        guard let range = dictation, let storage = text.textStorage else { return }
        let new = NSMutableAttributedString(string: finalized, attributes: Self.attributes(.labelColor))
        new.append(NSAttributedString(string: volatile, attributes: Self.attributes(.tertiaryLabelColor)))
        if !Motion.reduced {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            text.wantsLayer = true
            text.layer?.add(fade, forKey: "dictation")
        }
        applyingDictation = true
        storage.replaceCharacters(in: range, with: new)
        applyingDictation = false
        dictation = NSRange(location: range.location, length: new.length)
        text.setSelectedRange(NSRange(location: range.location + new.length, length: 0))
        text.needsDisplay = true
        onHeightChange()
        text.scrollRangeToVisible(text.selectedRange())
    }

    /// - Parameter heard: what was actually said, if the text was changed from
    ///   it. Undoing brings it back.
    func endDictation(heard: String? = nil) {
        guard let range = dictation else { return }
        dictation = nil
        text.textStorage?.addAttributes(Self.attributes(.labelColor), range: range)
        text.typingAttributes = Self.attributes(.labelColor)
        guard let heard, heard != (text.string as NSString).substring(with: range) else { return }
        offer(heard, in: range)
    }

    /// Let undo, or redo, swap this part of the text for another version.
    private func offer(_ other: String, in range: NSRange) {
        text.undoManager?.registerUndo(withTarget: text) { [weak self] _ in
            MainActor.assumeIsolated { self?.swap(in: range, for: other) }
        }
    }

    private func swap(in range: NSRange, for other: String) {
        guard let storage = text.textStorage, NSMaxRange(range) <= storage.length else { return }
        let now = (text.string as NSString).substring(with: range)
        storage.replaceCharacters(in: range, with: NSAttributedString(string: other, attributes: Self.attributes(.labelColor)))
        let new = NSRange(location: range.location, length: other.utf16.count)
        offer(now, in: new)
        text.setSelectedRange(NSRange(location: NSMaxRange(new), length: 0))
        isTyped = true
        text.needsDisplay = true
        onHeightChange()
        onEdit()
    }

    // MARK: Delegate

    func textDidChange(_ notification: Notification) {
        if !applyingDictation { isTyped = true }
        text.needsDisplay = true
        onHeightChange()
        if !applyingDictation { onEdit() }
    }

    func textViewDidChangeSelection(_ notification: Notification) { onSelect() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if onKey(selector) { return true }
        // Input methods handle these keys first while composing, so they only
        // get here when they are meant for the bar.
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // Holding Enter must not send twice.
            if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true { return true }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSubmit()
            }
            return true
        case #selector(NSResponder.moveUp(_:)):
            return isOnEdgeLine(first: true) && onOlder()
        case #selector(NSResponder.moveDown(_:)):
            return isOnEdgeLine(first: false) && onNewer()
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel()
            return true
        // Home and End (fn-← and fn-→) only scroll by default, and with shift
        // select to the ends of the whole text. Keep them to the line.
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            textView.moveToBeginningOfLine(nil)
            return true
        case #selector(NSResponder.scrollToEndOfDocument(_:)):
            textView.moveToEndOfLine(nil)
            return true
        // ⇧⌘↑ and ⇧⌘↓ send these too, and still mean the whole text.
        case #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:))
            where text.pressed == .home:
            textView.moveToBeginningOfLineAndModifySelection(nil)
            return true
        case #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:))
            where text.pressed == .end:
            textView.moveToEndOfLineAndModifySelection(nil)
            return true
        // Page Up and Page Down take the caret along.
        case #selector(NSResponder.scrollPageUp(_:)):
            textView.pageUp(nil)
            return true
        case #selector(NSResponder.scrollPageDown(_:)):
            textView.pageDown(nil)
            return true
        // ⌃↩ would insert a line separator, which a command won't take for a newline.
        case #selector(NSResponder.insertLineBreak(_:)):
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        default:
            return false
        }
    }

    /// Whether the caret is on the first or last line, as wrapped. A selection
    /// counts from the end the key would move to.
    private func isOnEdgeLine(first: Bool) -> Bool {
        guard let lm = text.layoutManager, let tc = text.textContainer else { return false }
        let string = text.string as NSString, selection = text.selectedRange()
        guard string.length > 0 else { return true }
        lm.ensureLayout(for: tc)
        // After a final newline there's a line without any characters.
        let hasEmptyLastLine = lm.extraLineFragmentTextContainer != nil
        var at = first ? selection.location : NSMaxRange(selection)
        if at == string.length, hasEmptyLastLine { return !first }
        if !first, hasEmptyLastLine { return false }
        // Where a line wraps, the caret can be at the end of the upper one.
        if selection.length == 0, at > 0, text.selectionAffinity == .upstream, string.character(at: at - 1) != 10 { at -= 1 }
        func line(_ character: Int) -> CGFloat {
            lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
        }
        return line(min(at, string.length - 1)) == line(first ? 0 : string.length - 1)
    }

    // MARK: Style

    private static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        return p
    }()

    static func attributes(_ color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: paragraph, .baselineOffset: 1.5]
    }

    /// For text drawn beside what's typed: cut short instead of wrapped.
    static func oneLine(_ color: NSColor) -> [NSAttributedString.Key: Any] {
        let p = paragraph.mutableCopy() as! NSMutableParagraphStyle
        p.lineBreakMode = .byTruncatingTail
        return attributes(color).merging([.paragraphStyle: p]) { $1 }
    }
}

private final class PromptTextView: NSTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var ghost = "" { didSet { if ghost != oldValue { needsDisplay = true } } }
    /// Text that an input method hasn't settled on changed. The delegate only
    /// hears of it once it's settled.
    var onCompose: () -> Void = {}
    /// The key being handled, for commands that more than one key sends.
    private(set) var pressed: NSEvent.SpecialKey?

    override func keyDown(with event: NSEvent) {
        pressed = event.specialKey
        defer { pressed = nil }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawGhost()
        guard string.isEmpty, !hasMarkedText() else { return }
        (placeholder as NSString).draw(
            in: NSRect(origin: textContainerOrigin, size: bounds.size),
            withAttributes: PromptView.oneLine(.placeholderTextColor)
        )
    }

    private func drawGhost() {
        guard !ghost.isEmpty, !hasMarkedText(), let lm = layoutManager, let tc = textContainer, lm.numberOfGlyphs > 0 else { return }
        let last = lm.numberOfGlyphs - 1
        let x = lm.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: tc).maxX
        let line = lm.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        let origin = textContainerOrigin
        // There's only room for one line; say so if there are more.
        let first = ghost.prefix { !$0.isNewline }
        let shown = first.count < ghost.count ? first + "…" : first
        (String(shown) as NSString).draw(
            in: NSRect(x: origin.x + x, y: origin.y + line.minY, width: max(0, bounds.width - x), height: line.height),
            withAttributes: PromptView.oneLine(.tertiaryLabelColor)
        )
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
        onCompose()
    }

    /// The panel floats over other apps, so the menu bar isn't there to
    /// handle the usual editing keys.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingKeys.perform(event, on: self) || super.performKeyEquivalent(with: event)
    }
}

/// ⌘C and friends for text in a panel whose app has no visible menu bar.
enum EditingKeys {
    static func perform(_ event: NSEvent, on view: NSTextView) -> Bool {
        guard view.window?.firstResponder === view else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (flags, key) {
        case (.command, "c"): view.copy(nil)
        case (.command, "x") where view.isEditable: view.cut(nil)
        case (.command, "v") where view.isEditable,
             ([.command, .shift], "v") where view.isEditable,
             ([.command, .shift, .option], "v") where view.isEditable: view.pasteAsPlainText(nil)
        case (.command, "a"): view.selectAll(nil)
        case (.command, "z") where view.isEditable: view.undoManager?.undo()
        case ([.command, .shift], "z") where view.isEditable: view.undoManager?.redo()
        default: return view.isEditable && !view.hasMarkedText() && move(event.specialKey, flags, in: view)
        }
        return true
    }

    /// Keys macOS leaves unbound: Home and End with ⌘ or ⌃ go to the ends of
    /// the whole text, and ⌘⌦ mirrors ⌘⌫.
    private static func move(_ key: NSEvent.SpecialKey?, _ flags: NSEvent.ModifierFlags, in view: NSTextView) -> Bool {
        switch (key, flags) {
        case (.home, .command), (.home, .control): view.moveToBeginningOfDocument(nil)
        case (.end, .command), (.end, .control): view.moveToEndOfDocument(nil)
        case (.home, [.command, .shift]), (.home, [.control, .shift]): view.moveToBeginningOfDocumentAndModifySelection(nil)
        case (.end, [.command, .shift]), (.end, [.control, .shift]): view.moveToEndOfDocumentAndModifySelection(nil)
        case (.deleteForward, .command): view.deleteToEndOfLine(nil)
        default: return false
        }
        return true
    }
}
