import Foundation
import Testing
@testable import HarkConfig

@Test func historyIsKeptUntilCleared() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())/history.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var history = PromptHistory(url: url)
    try history.clear()
    for prompt in ["a", "b\nc", "b\nc", "a"] { history.add(prompt) }
    #expect(PromptHistory(url: url).prompts == ["a", "b\nc", "a"])
    try history.clear()
    #expect(history.prompts.isEmpty && PromptHistory(url: url).prompts.isEmpty)
    for n in 0...PromptHistory.limit { history.add("\(n)") }
    #expect(PromptHistory(url: url).prompts.count == PromptHistory.limit)
    #expect(history.prompts.first == "1")
}
