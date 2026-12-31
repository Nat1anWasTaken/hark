import AppKit
import RunCore
import Testing
@testable import BarUI

private func names(_ query: String, _ commands: [String]) -> [String] {
    CommandMatch.find(query, in: commands.map { Command(name: $0) }).map(\.command.name)
}

@Test func theBestMatchComesFirst() {
    #expect(names("", ["b", "a"]) == ["b", "a"])
    #expect(names("re", ["compare", "skill:review", "report", "RE"]) == ["RE", "report", "skill:review", "compare"])
    #expect(names("pcc", ["pi-control-chrome", "topccx"]) == ["topccx", "pi-control-chrome"])
    #expect(names("ew", ["review"]) == ["review"])
    #expect(names("vw", ["review"]) == [], "letters in order only count from the start of a word")
    #expect(names("usr/bin", ["review"]) == [])
    let found = CommandMatch.find("會議", in: [Command(name: "murmur", description: "回答會議的問題")])
    #expect(found.count == 1 && found[0].typed.isEmpty)
    #expect(names("re", ["review"]) == ["review"])
    #expect(CommandMatch.find("re", in: [Command(name: "report"), Command(name: "x", description: "read")]).count == 1)
    #expect(CommandMatch.find("rv", in: [Command(name: "review")])[0].typed == IndexSet([0, 2]))
}

@Test func onlyTheFirstWordIsACommand() {
    func token(_ s: String, _ at: Int) -> CommandToken? { CommandToken(in: s, caret: NSRange(location: at, length: 0)) }
    #expect(token("/review", 3)?.query == "re" && token("/review", 3)?.name == "review")
    #expect(token("/", 1)?.query == "")
    #expect(token("/", 0) == nil && token("", 0) == nil)
    #expect(token("  /a b", 4)?.range == NSRange(location: 2, length: 2))
    #expect(token("/a b", 2) != nil && token("/a b", 3) == nil && token("see /a", 6) == nil)
    #expect(CommandToken(in: "/ab", caret: NSRange(location: 1, length: 1)) == nil)
    #expect(CommandToken.awaitingInput(in: "/a ") == "a")
    for s in ["/a", "/ ", "/a b ", "a ", "/a  "] { #expect(CommandToken.awaitingInput(in: s) == nil) }
}

/// A bar that is never shown, with its keys sent as commands.
private final class Typist {
    let bar = BarController()
    let prompt: PromptView
    let menu: CommandMenu
    let text: NSTextView
    var sent: [String] = []
    var asked = 0

    init(_ commands: [Command] = Typist.commands) throws {
        func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
            view as? V ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        let panel = try #require(Mirror(reflecting: bar).descendant("panel") as? NSPanel)
        let content = try #require(panel.contentView)
        prompt = try #require(find(PromptView.self, in: content))
        menu = try #require(find(CommandMenu.self, in: content))
        text = try #require(find(NSTextView.self, in: prompt))
        bar.onSubmit = { [unowned self] in sent.append($0); return ScriptedSession([.wait(.seconds(60))]) }
        bar.onWantCommands = { [unowned self] in asked += 1; bar.setCommands(commands) }
        bar.history = { ["/old"] }
    }

    static let commands = [
        Command(name: "review", description: "看看改了什麼", hint: "commit"), Command(name: "report"),
        Command(name: "compact"), Command(name: "skill:tmux", hint: ""),
    ]

    func type(_ s: String) { for c in s { text.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) } }
    func press(_ keys: Selector...) { keys.forEach { text.doCommand(by: $0) } }
    var shown: [String] { menu.isOpen ? menu.matches.map(\.command.name) : [] }
    var chosen: String? { menu.isOpen ? menu.matches[menu.selected].command.name : nil }
}

private nonisolated let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))
private nonisolated let left = #selector(NSResponder.moveLeft(_:)), right = #selector(NSResponder.moveRight(_:))
private nonisolated let tab = #selector(NSResponder.insertTab(_:)), enter = #selector(NSResponder.insertNewline(_:))
private nonisolated let back = #selector(NSResponder.deleteBackward(_:)), escape = #selector(NSResponder.cancelOperation(_:))

@Test func typingNarrowsAndDeletingWidens() throws {
    let t = try Typist()
    t.type("hi")
    #expect(!t.menu.isOpen && t.asked == 0)
    t.press(back, back)
    t.type("/")
    #expect(t.shown == ["review", "report", "compact", "skill:tmux"] && t.asked == 1)
    t.type("rep")
    #expect(t.shown == ["report"] && t.prompt.ghost == "ort" && t.asked == 1)
    t.press(back)
    #expect(t.shown == ["review", "report"] && t.prompt.ghost == "view")
    t.type("zzz")
    #expect(t.shown == [] && t.prompt.ghost == "")
    t.press(back, back, back, back, back, back)
    #expect(t.prompt.string == "" && t.shown == [])
}

@Test func theCaretDecidesWhatIsSearched() throws {
    let t = try Typist()
    t.type("/rep")
    t.press(left)
    #expect(t.shown == ["review", "report"] && t.prompt.ghost == "", "nothing may be drawn over the rest")
    t.press(right)
    #expect(t.shown == ["report"] && t.prompt.string == "/rep", "it only moved")
    t.press(left, left, left, left)
    #expect(t.shown == [])
    t.press(right)
    #expect(t.shown.count == 4)
}

@Test(arguments: [tab, right, #selector(NSResponder.moveToEndOfLine(_:)), #selector(NSResponder.moveWordRight(_:))])
func completing(key: Selector) throws {
    let t = try Typist()
    t.type("/rev")
    t.press(key)
    #expect(t.prompt.string == "/review " && t.shown == [] && t.sent == [])
    #expect(t.prompt.ghost == "commit", "what may follow")
    t.type("x")
    #expect(t.prompt.ghost == "")
    // Going back brings the menu back.
    t.press(back, back)
    #expect(t.shown == ["review"])
}

@Test func completingKeepsWhatFollows() throws {
    let t = try Typist()
    t.type("/rep main.swift")
    #expect(t.shown == [])
    t.prompt.selection = NSRange(location: 3, length: 0)
    #expect(t.shown == ["review", "report"])
    t.press(down, tab)
    #expect(t.prompt.string == "/report main.swift" && t.prompt.selection == NSRange(location: 8, length: 0))
}

@Test func arrowsGoRoundAndHistoryWaits() throws {
    let t = try Typist()
    t.type("/")
    t.press(up)
    #expect(t.chosen == "skill:tmux")
    t.press(down, down)
    #expect(t.chosen == "report" && t.prompt.ghost == "report" && t.prompt.string == "/")
    t.press(#selector(NSResponder.scrollPageDown(_:)))
    #expect(t.chosen == "skill:tmux")
    // Closed, the arrows are for history again, which doesn't open it.
    t.press(escape, up)
    #expect(t.prompt.string == "/old" && t.shown == [])
}

@Test func enterSendsUnlessThereIsMoreToSay() throws {
    let t = try Typist()
    t.type("/rev")
    t.press(enter)
    #expect(t.sent == [] && t.prompt.string == "/review ")
    t.press(enter)
    #expect(t.sent == ["/review"] && t.shown == [])

    let u = try Typist()
    u.type("/com")
    u.press(enter)
    #expect(u.sent == ["/compact"] && !u.menu.isOpen)

    let v = try Typist()
    v.type("/review")
    v.press(enter)
    #expect(v.sent == ["/review"], "typed out, there's nothing left to complete")

    let w = try Typist()
    w.type("/nothing like it")
    w.press(enter)
    #expect(w.sent == ["/nothing like it"])
}

@Test func escapeClosesItUntilSomethingIsDeleted() throws {
    let t = try Typist()
    t.type("/r")
    t.press(escape)
    #expect(t.shown == [] && t.prompt.string == "/r")
    t.type("e")
    #expect(t.shown == [])
    t.press(back)
    #expect(t.shown == ["review", "report"])
    t.press(escape, tab)
    #expect(t.shown == ["review", "report"] && t.prompt.string == "/r")
}

@Test func undoTakesTheCompletionBack() async throws {
    let t = try Typist()
    t.type("/rev")
    // Changes within one event are undone together.
    try await Task.sleep(for: .milliseconds(20))
    t.press(tab)
    t.text.undoManager?.undo()
    #expect(t.prompt.string == "/rev")
    #expect(t.prompt.selection == NSRange(location: 4, length: 0))
    #expect(t.shown == ["review"])
}

@Test func aNewerListKeepsTheChoice() throws {
    let t = try Typist()
    t.type("/")
    t.press(down)
    t.bar.setCommands([Command(name: "added")] + Typist.commands)
    #expect(t.shown.first == "added" && t.chosen == "report")
}

@Test func speakingAndRunningCloseIt() throws {
    let t = try Typist()
    t.type("/r")
    t.bar.setListening(true)
    #expect(t.shown == [])
    t.bar.setListening(false)
    t.bar.dictationEnded()
    t.type("e")
    t.bar.submit()
    // Dictation leaves a space for what comes next.
    #expect(t.sent == ["/r e"] && t.shown == [] && t.prompt.ghost == "")
}

@Test func onlyRowsInViewExist() throws {
    let t = try Typist((0..<1000).map { Command(name: "c\($0)") })
    t.type("/")
    func rows() -> Int { t.menu.subviews.first!.subviews.flatMap(\.subviews).flatMap(\.subviews).count }
    #expect(t.menu.frame.height < 250 && rows() < 14, "\(rows()) rows")
    for _ in 0..<300 { t.press(down) }
    #expect(t.chosen == "c300" && rows() < 14)
}

private let resume = Command(name: "resume", hint: "search", origin: "Hark", choices: [
    .init(id: "1", title: "Fix the tests", detail: "now"), .init(id: "2", title: "寫一封信"), .init(id: "3", title: "Fix the build"),
])

@Test(arguments: [enter, tab]) func choicesComeAfterTheCommand(key: Selector) throws {
    let t = try Typist([resume, Command(name: "review")])
    var picked: [String] = []
    t.bar.onChoose = { picked += [$0, $1]; return [.text("last reply")] }
    t.bar.goesOn = { _ in !picked.isEmpty }
    t.type("/res")
    t.press(enter)
    #expect(t.prompt.string == "/resume " && t.shown == ["1", "2", "3"] && t.prompt.ghost == "search")
    t.type("build fix")
    #expect(t.shown == ["3"])
    t.press(right)
    #expect(picked == [], "only moving")
    t.press(back, back, back, back, back, back, back, back, back)
    t.press(down, key)
    #expect(picked == ["resume", "2"] && t.sent == [])
    #expect(t.prompt.string == "" && t.shown == [] && !t.bar.isRunning)
    #expect(t.bar.contents.contains("last reply"))
}

@Test func theRestOfAConversationMayComeLater() throws {
    let t = try Typist([resume])
    t.bar.onChoose = { _, _ in [.text("loading")] }
    t.bar.goesOn = { _ in true }
    func pick() { t.type("/resume "); t.press(enter) }
    pick()
    let tab = t.bar.tab
    t.type("next")
    t.bar.restore([.steered("question"), .text("whole answer")], in: tab)
    #expect(t.bar.contents.contains("whole answer") && !t.bar.contents.contains("loading"))
    #expect(t.prompt.string == "next", "what's being written stays")

    t.bar.submit()
    t.bar.restore([.text("too late")], in: tab)
    #expect(t.bar.isRunning && !t.bar.contents.contains("too late"))
}

@Test func choicesCanBeClosedOrMissing() throws {
    let t = try Typist([resume])
    t.type("/resume")
    t.press(enter)
    #expect(t.sent == [] && t.shown.count == 3, "typed out, there's still something to pick")
    t.press(escape)
    #expect(t.shown == [])
    t.press(tab)
    #expect(t.shown.count == 3)
    t.type("zzz")
    #expect(t.shown == [])
    t.press(enter)
    #expect(t.sent == ["/resume zzz"])

    let v = try Typist([resume])
    v.type("/r")
    v.press(escape)
    v.type("esume")
    #expect(v.shown == [])
    v.type(" ")
    #expect(v.shown.count == 3, "closing the commands doesn't close these")

    let u = try Typist([Command(name: "resume", choices: [])])
    u.type("/res")
    u.press(enter)
    #expect(u.sent == ["/resume"])
}
