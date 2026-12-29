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
    v.transcript.flush()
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
