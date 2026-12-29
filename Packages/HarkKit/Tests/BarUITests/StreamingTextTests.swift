import AppKit
import Testing
@testable import BarUI

private func shown(_ pieces: String...) -> StreamingText {
    let t = StreamingText.make()
    pieces.forEach(t.add)
    return t
}

/// However the text is cut up, it must come out the same.
@Test func piecesDoNotChangeTheResult() {
    let whole = "# Title\n\nSome **bold** and `code`.\n\n- one\n- two\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\nEnd."
    let once = shown(whole).attributedString()
    let t = StreamingText.make()
    whole.forEach { t.add(String($0)) }
    #expect(t.string == once.string)
    #expect(t.attributedString().isEqual(to: once))
    #expect(t.raw == whole)
    #expect(!t.string.contains("```"))
    #expect(!t.string.contains("**"))
}

@Test func noBlankLinesAtTheEnds() {
    #expect(shown("\n\nhello\n\n\n").string == "hello")
}

@Test func plainOutputStaysAsItIs() {
    #expect(shown("my_file_name.txt 3 * 4 * 5\n~/a_b/c_d").string == "my_file_name.txt 3 * 4 * 5\n~/a_b/c_d")
}

@Test func rewritesOnlyTheCurrentLine() {
    let t = shown("first\n10%")
    t.rewriteLine("55%")
    t.rewriteLine("100%")
    #expect(t.string == "first\n100%")
    #expect(t.raw == "first\n100%")
    t.add("\nnext")
    #expect(t.string == "first\n100%\nnext")
}

@Test func veryLongLinesKeepEverything() {
    let t = StreamingText.make()
    for _ in 0..<100 { t.add(String(repeating: "x", count: 100)) }
    t.add("\nend")
    #expect(t.string == String(repeating: "x", count: 10_000) + "\nend")
}

@Test func springSettlesOnTarget() {
    var s = Spring(0, Motion.resize)
    s.target = 100
    var frames = 0
    while !s.settled || s.value != 100, frames < 1000 { s.step(1 / 60); frames += 1 }
    #expect(s.value == 100)
    #expect(frames < 60)
}

/// A link can call itself anything, so only those to the web work.
@Test func onlyWebLinksCanBeClicked() {
    let t = shown("[a](https://x.y) [b](file:///tmp/x.command) [c](x-apple.systempreferences:) [d](mailto:a@b.c)")
    var links: [String] = []
    t.attributedString().enumerateAttribute(.link, in: NSRange(location: 0, length: t.string.count)) { v, _, _ in
        if let u = v as? URL { links.append(u.absoluteString) }
    }
    #expect(t.string == "a b c d" && links == ["https://x.y", "mailto:a@b.c"])
}
