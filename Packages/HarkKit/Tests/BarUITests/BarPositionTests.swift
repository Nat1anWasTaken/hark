import AppKit
import RunCore
import Testing
@testable import BarUI

private let screens = [
    NSRect(x: 0, y: 80, width: 1512, height: 870),
    // Left of the main screen, and small.
    NSRect(x: -1024, y: -200, width: 1024, height: 500),
]

@Test(arguments: BarPosition.allCases) func theTallestBarFitsOnTheScreen(_ position: BarPosition) {
    for area in screens {
        let (frame, maxHeight) = position.place(in: area)
        let surface = frame.insetBy(dx: BarView.margin, dy: BarView.margin)
        #expect(area.contains(surface))
        #expect(surface.height == maxHeight && maxHeight > 300)
    }
}

@Test(arguments: BarPosition.allCases) func theMaxHeightCanBeSet(_ position: BarPosition) {
    #expect(position.place(in: screens[0], tallest: 400).maxHeight == 400)
    #expect(position.place(in: screens[0], tallest: 0).maxHeight == BarPosition.maxHeights.lowerBound)
    for area in screens {
        let (frame, maxHeight) = position.place(in: area, tallest: 5000)
        let surface = frame.insetBy(dx: BarView.margin, dy: BarView.margin)
        #expect(area.contains(surface) && surface.height == maxHeight)
    }
}

@Test func positionsAreAtTheirEdges() {
    let area = screens[0], gap = BarPosition.gap
    func surface(_ p: BarPosition) -> NSRect { p.place(in: area).frame.insetBy(dx: BarView.margin, dy: BarView.margin) }
    #expect(surface(.topLeft).minX == area.minX + gap && surface(.topLeft).maxY == area.maxY - gap)
    #expect(surface(.bottomRight).maxX == area.maxX - gap && surface(.bottomRight).minY == area.minY + gap)
    #expect(surface(.bottom).midX == area.midX)
}

/// The prompt stays put while a reply opens on its far side from the edge.
@Test(arguments: [false, true]) func theReplyOpensAwayFromTheEdge(_ up: Bool) {
    let v = BarView(frame: NSRect(x: 0, y: 0, width: BarView.width + 2 * BarView.margin, height: 640))
    v.growsUp = up
    v.layoutSubtreeIfNeeded()
    v.snap()
    let prompt = v.convert(v.prompt.bounds, from: v.prompt)
    let empty = v.surface

    v.transcript.add(.text("one\n\ntwo\n\nthree"))
    v.transcript.layoutSubtreeIfNeeded()
    v.transcript.drain()
    v.notice.show("careful", isError: true)
    v.showFooter(.notice)
    let reply = v.convert(v.transcript.bounds, from: v.transcript)
    let notice = v.convert(v.notice.bounds, from: v.notice)
    #expect(v.convert(v.prompt.bounds, from: v.prompt) == prompt)
    #expect(v.surface.height > empty.height && v.surface.contains(reply) && v.surface.contains(notice))
    #expect(reply.height > 0 && reply.maxY <= notice.minY)
    #expect(up ? notice.maxY <= prompt.minY : reply.minY >= prompt.maxY)
    #expect(up ? v.surface.maxY == empty.maxY : v.surface.minY == empty.minY)
}

/// The ball stays in the corner the bar is in, and nothing else goes on.
@Test(arguments: BarPosition.allCases) func theBallIsWhereTheBarWas(_ position: BarPosition) {
    let v = BarView(frame: NSRect(x: 0, y: 0, width: BarView.width + 2 * BarView.margin, height: 640))
    v.growsUp = position.growsUp
    v.side = position.side
    v.layoutSubtreeIfNeeded()
    v.snap()
    let bar = v.surface
    v.setBall(true)
    let ball = v.surface
    #expect(ball.size == NSSize(width: Ball.diameter, height: Ball.diameter) && bar.contains(ball))
    #expect(position.growsUp ? ball.maxY == bar.maxY : ball.minY == bar.minY)
    #expect(ball.midX == bar.midX || ball.minX == bar.minX || ball.maxX == bar.maxX)
    #expect(v.ball.isMoving && !v.loop.isRunning)

    v.ball.show(.working, "a step that takes some room")
    let working = v.surface
    #expect(working.width > ball.width && working.height == ball.height && v.ball.isMoving)
    v.ball.show(.working, "short")
    #expect(v.surface == working, "it holds still")
    v.ball.show(.working, String(repeating: "word ", count: 200))
    #expect(v.surface.height == ball.height && bar.minX <= v.surface.minX && v.surface.maxX <= bar.maxX)

    v.transcript.add(.text("one\n\ntwo"))
    #expect(!v.transcript.isDrained, "kept for later")
    #expect(v.transcript.lastReply == "one\n\ntwo")
    v.ball.show(.done, String(repeating: "word ", count: 200))
    let card = v.surface
    #expect(bar.minX <= card.minX && card.maxX <= bar.maxX && card.width > 200 && card.height < 100)
    #expect(position.growsUp ? card.maxY == bar.maxY : card.minY == bar.minY)
    v.ball.show(.done, String(repeating: "line\n", count: 20))
    #expect(v.surface.height < 100, "however many paragraphs")
    #expect(!v.ball.isMoving)
    v.setBall(false)
    #expect(v.transcript.isDrained && v.surface.height > bar.height && v.surface.width == bar.width)
    #expect(!v.ball.isMoving)
}

@Test func theCometRepeatsWithoutAJump() {
    let path = CometPath.samples
    #expect(path[0].turns == 0)
    #expect(abs(path.last!.turns - path.last!.turns.rounded()) < 1e-9, "it ends where it began")
    #expect(abs(path[0].tail - path.last!.tail) < 1e-9 && abs(path[0].rush - path.last!.rush) < 1e-9)
    #expect(zip(path, path.dropFirst()).allSatisfy { $0.turns < $1.turns }, "it never stops")
    #expect(path.allSatisfy { $0.tail > 0 && $0.tail < 1 })
}

@Test(arguments: [false, true], ["", "a", "a\n\nb\n\nc"])
func theButtonsCanBeClicked(growsUp: Bool, reply: String) throws {
    let view = BarView(frame: NSRect(x: 0, y: 0, width: 720, height: 680))
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.growsUp = growsUp
    if !reply.isEmpty { view.restoreReply([.text(reply)]) }
    view.snap()
    view.layoutSubtreeIfNeeded()
    for button in [view.send, view.mic] {
        let middle = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
        let hit = try #require(view.hitTest(middle))
        #expect(hit.isDescendant(of: button), "\(hit) is in the way")
    }
}
