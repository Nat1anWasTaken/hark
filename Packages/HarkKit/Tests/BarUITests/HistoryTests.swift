import AppKit
import RunCore
import Testing
@testable import BarUI

/// A bar that is never shown, with its keys sent as commands.
@MainActor private final class Recaller {
    let bar = BarController()
    let prompt: PromptView
    let text: NSTextView
    var history: [String]
    var sent: [String] = []

    init(_ history: [String]) throws {
        self.history = history
        func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
            view as? V ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        let panel = try #require(Mirror(reflecting: bar).descendant("panel") as? NSPanel)
        let content = try #require(panel.contentView)
        prompt = try #require(find(PromptView.self, in: content))
        text = try #require(find(NSTextView.self, in: prompt))
        bar.history = { [unowned self] in self.history }
        bar.onSent = { [unowned self] in sent.append($0); self.history.append($0) }
        bar.onSubmit = { _ in ScriptedSession([.emit(.text("hi")), .emit(.finished)]) }
    }

    func up() { text.doCommand(by: #selector(NSResponder.moveUp(_:))) }
    func down() { text.doCommand(by: #selector(NSResponder.moveDown(_:))) }
}

@MainActor @Test func arrowsGoThroughHistoryAndBackToTheDraft() throws {
    let r = try Recaller(["one", "two"])
    r.bar.type("draft")
    r.down()
    #expect(r.prompt.string == "draft")
    r.up()
    #expect(r.prompt.string == "two")
    r.up()
    r.up()
    #expect(r.prompt.string == "one", "nothing is older")
    r.down()
    #expect(r.prompt.string == "two")
    r.down()
    #expect(r.prompt.string == "draft")
}

@MainActor @Test func arrowsStayInTheTextUntilItsEdge() throws {
    let r = try Recaller(["old"])
    r.bar.type("a\nb\n")
    for expected in ["a\nb\n", "a\nb\n", "old"] {
        r.up()
        #expect(r.prompt.string == expected)
    }
    r.down()
    #expect(r.prompt.string == "a\nb\n")
}

@MainActor @Test func wrappedLinesCountAsLines() throws {
    let r = try Recaller(["old"])
    r.bar.type(String(repeating: "word ", count: 40))
    r.up()
    #expect(r.prompt.string != "old")
    r.text.setSelectedRange(NSRange(location: 2, length: 0))
    r.up()
    #expect(r.prompt.string == "old")
}

@MainActor @Test func anEditedRecallIsANewDraft() throws {
    let r = try Recaller(["one", "two"])
    r.up()
    r.text.insertText("!", replacementRange: NSRange(location: 3, length: 0))
    r.up()
    #expect(r.prompt.string == "two")
    r.down()
    #expect(r.prompt.string == "two!")
}

@MainActor @Test func clearedHistoryIsGoneWhileLookingAtIt() throws {
    let r = try Recaller(["one", "two", "three"])
    r.bar.type("draft")
    r.up()
    r.up()
    r.history = []
    r.up()
    #expect(r.prompt.string == "two")
    r.down()
    #expect(r.prompt.string == "draft")
}

@MainActor @Test func theAnsweredPromptIsSkipped() async throws {
    let r = try Recaller(["one"])
    r.bar.type(" two ")
    r.bar.submit()
    r.up()
    #expect(r.prompt.string == " two ", "nothing changes during a run")
    for _ in 0..<400 where r.bar.isRunning { try? await Task.sleep(for: .milliseconds(5)) }
    r.bar.type("two")
    r.up()
    #expect(r.sent == ["two"] && r.prompt.string == "one")
}
