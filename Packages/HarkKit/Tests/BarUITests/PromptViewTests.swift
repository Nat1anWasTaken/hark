import AppKit
import Testing
@testable import BarUI

/// A prompt in a panel that is never shown; text outside a window gets no
/// key commands.
@MainActor private final class Typist {
    let prompt = PromptView(placeholder: "")
    let panel: BarPanel
    let text: NSTextView

    init() throws {
        prompt.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
        panel = BarPanel(size: prompt.frame.size)
        panel.contentView = prompt
        prompt.layoutSubtreeIfNeeded()
        let scroll = try #require(prompt.subviews.first as? NSScrollView)
        text = try #require(scroll.documentView as? NSTextView)
        prompt.focus()
    }

    func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        if !text.performKeyEquivalent(with: event) { text.keyDown(with: event) }
    }
}

private nonisolated struct Press: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let key: String
    let code: UInt16
    let flags: NSEvent.ModifierFlags
    let start: NSRange
    let selection: NSRange
    let string: String

    static let sample = "one\ntwo words\nthree"

    /// Starts in the middle of "two" unless told otherwise.
    init(_ name: String, _ key: NSEvent.SpecialKey, _ code: Int, _ flags: NSEvent.ModifierFlags = [],
         from start: Int = 5, to location: Int, _ length: Int = 0, leaves string: String = sample) {
        testDescription = name
        self.key = String(key.unicodeScalar)
        self.code = UInt16(code)
        self.flags = flags
        self.start = NSRange(location: start, length: 0)
        selection = NSRange(location: location, length: length)
        self.string = string
    }
}

private nonisolated let presses: [Press] = [
    Press("Home", .home, 115, .function, to: 4),
    Press("End", .end, 119, .function, to: 13),
    Press("⇧Home", .home, 115, [.function, .shift], to: 4, 1),
    Press("⇧End", .end, 119, [.function, .shift], to: 5, 8),
    Press("⌘Home", .home, 115, [.function, .command], to: 0),
    Press("⌘End", .end, 119, [.function, .command], to: 19),
    Press("⌃Home", .home, 115, [.function, .control], to: 0),
    Press("⌃End", .end, 119, [.function, .control], to: 19),
    Press("⇧⌘Home", .home, 115, [.function, .command, .shift], to: 0, 5),
    Press("⇧⌘End", .end, 119, [.function, .command, .shift], to: 5, 14),
    Press("⇧⌘↑", .upArrow, 126, [.function, .command, .shift], to: 0, 5),
    Press("⇧⌘↓", .downArrow, 125, [.function, .command, .shift], to: 5, 14),
    Press("⌘←", .leftArrow, 123, [.function, .command], to: 4),
    Press("⌘→", .rightArrow, 124, [.function, .command], to: 13),
    Press("⌘↑", .upArrow, 126, [.function, .command], to: 0),
    Press("⌘↓", .downArrow, 125, [.function, .command], to: 19),
    Press("⌥←", .leftArrow, 123, [.function, .option], to: 4),
    Press("⌥→", .rightArrow, 124, [.function, .option], to: 7),
    Press("⇧⌥→", .rightArrow, 124, [.function, .option, .shift], to: 5, 2),
    Press("⌥⌫", .delete, 51, .option, from: 13, to: 8, leaves: "one\ntwo \nthree"),
    Press("⌘⌫", .delete, 51, .command, from: 7, to: 4, leaves: "one\n words\nthree"),
    Press("⌥⌦", .deleteForward, 117, [.function, .option], from: 4, to: 4, leaves: "one\n words\nthree"),
    Press("⌘⌦", .deleteForward, 117, [.function, .command], from: 7, to: 7, leaves: "one\ntwo\nthree"),
    Press("⌃↩", .carriageReturn, 36, .control, from: 7, to: 8, leaves: "one\ntwo\n words\nthree"),
]

@MainActor @Test(arguments: presses) private func editingKeys(_ press: Press) throws {
    let typist = try Typist()
    typist.prompt.string = Press.sample
    typist.text.setSelectedRange(press.start)
    try typist.press(press.key, press.code, press.flags)
    #expect(typist.prompt.string == press.string)
    #expect(typist.text.selectedRange() == press.selection)
}

/// Which column the caret lands in is up to AppKit.
@MainActor @Test func pagingTakesTheCaretAlong() throws {
    let typist = try Typist()
    typist.prompt.string = Press.sample
    typist.text.setSelectedRange(NSRange(location: 5, length: 0))
    try typist.press(String(NSEvent.SpecialKey.pageDown.unicodeScalar), 121, .function)
    #expect(typist.text.selectedRange().location >= 14)
    try typist.press(String(NSEvent.SpecialKey.pageUp.unicodeScalar), 116, .function)
    #expect(typist.text.selectedRange().location <= 3)
}

/// The delegate isn't told about text that is still being composed.
@MainActor @Test func composingAsksForRoomToo() throws {
    let typist = try Typist()
    var heights: [CGFloat] = []
    typist.prompt.onHeightChange = { heights.append(typist.prompt.fittingHeight(width: 400)) }
    let long = String(repeating: "字", count: 30)
    typist.text.setMarkedText(long, selectedRange: NSRange(location: 30, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(heights.last == 2 * PromptView.lineHeight)
    typist.text.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(heights.last == PromptView.lineHeight)
}

/// Only a bar that's on screen animates, so this one is, but out of sight.
@MainActor @Test func typedLinesComeAndGoAtOnce() throws {
    let view = BarView(frame: NSRect(x: 0, y: 0, width: BarView.width + 2 * BarView.margin, height: 680))
    view.growsUp = true
    let panel = BarPanel(size: view.frame.size)
    panel.contentView = view
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    defer { panel.orderOut(nil) }
    try #require(panel.isVisible)
    let scroll = try #require(view.prompt.subviews.first as? NSScrollView)
    let text = try #require(scroll.documentView as? NSTextView)
    let line = PromptView.lineHeight

    view.prompt.type("a")
    view.snap()
    let bar = view.surface
    text.insertText("\n", replacementRange: text.selectedRange())
    #expect(view.prompt.frame.height == 2 * line)
    #expect(view.surface.height == bar.height + line)
    text.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(view.prompt.string == "a")
    #expect(view.prompt.frame.height == line)
    #expect(view.surface == bar)

    // What isn't typed still moves there.
    guard !Motion.reduced else { return }
    view.prompt.type("a\nb")
    view.snap()
    view.prompt.string = ""
    #expect(view.prompt.frame.height == 2 * line)
}

@MainActor @Test func undoingBringsBackWhatWasSaid() throws {
    let typist = try Typist()
    typist.prompt.string = ""
    typist.prompt.beginDictation()
    typist.prompt.updateDictation(finalized: "Wednesday.", volatile: "")
    typist.prompt.endDictation(heard: "Tuesday, no, Wednesday.")
    try typist.press("z", 6, .command)
    #expect(typist.prompt.string == "Tuesday, no, Wednesday.")
    try typist.press("z", 6, [.command, .shift])
    #expect(typist.prompt.string == "Wednesday.")
}
