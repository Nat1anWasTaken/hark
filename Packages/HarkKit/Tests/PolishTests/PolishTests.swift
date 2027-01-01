import Foundation
import STTCore
import Testing
@testable import Polish

/// A model that answers when told to.
@MainActor private final class Model {
    private(set) var asked: [String] = []
    private var waiting: [Int: CheckedContinuation<String, any Error>] = [:]
    private(set) var changes = 0
    private(set) lazy var live = LivePolish { [weak self] in try await self?.ask($0) ?? "" } onChange: { [weak self] in self?.changes += 1 }

    private func ask(_ s: String) async throws -> String {
        let n = asked.count
        asked.append(s)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting[n] = $0 }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: n)?.resume(throwing: CancellationError()) }
        }
    }

    func answer(_ n: Int, _ r: Result<String, any Error>) async {
        await until { self.waiting[n] != nil }
        waiting.removeValue(forKey: n)?.resume(with: r)
    }

    func until(_ done: () -> Bool) async {
        for _ in 0..<1000 where !done() { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(done())
    }
}

@MainActor @Test func correctsWhileTalking() async {
    let m = Model()
    m.live.add("Um, meet on Tuesday.")
    #expect(m.live.text == "Um, meet on Tuesday.")
    await m.until { m.asked.count == 1 }
    m.live.add("No, Wednesday.")
    m.live.add("At ten.")
    await m.answer(0, .success("Meet on Tuesday."))
    await m.until { m.asked.count == 2 }
    #expect(m.live.text == "Meet on Tuesday. No, Wednesday. At ten.")
    #expect(m.asked[1] == "Um, meet on Tuesday. No, Wednesday. At ten.", "all of it, as heard, in one pass")
    await m.answer(1, .success("Meet on Wednesday at ten."))
    await m.until { m.changes == 2 }
    #expect(m.live.text == "Meet on Wednesday at ten.")
    await m.live.finish()
    #expect(m.asked.count == 2, "nothing was left to see")
    #expect(m.live.heard == "Um, meet on Tuesday. No, Wednesday. At ten.")
}

@MainActor @Test func theLastPassSeesEverything() async {
    let m = Model()
    m.live.add("嗯，星期二。")
    await m.until { m.asked.count == 1 }
    m.live.add("不對，星期三。")
    async let end: Void = m.live.finish(patience: .seconds(20))
    await m.answer(1, .success("星期三。"))
    await end
    #expect(m.live.text == "星期三。" && m.changes == 1 && m.live.problem == nil)
}

@MainActor @Test func slowOrBrokenKeepsWhatWasHeard() async {
    let m = Model()
    m.live.add("one")
    await m.answer(0, .failure(STTError("no")))
    await m.until { m.live.problem == "no" }
    #expect(m.live.text == "one")
    m.live.add("two")
    await m.until { m.asked.count == 2 }
    await m.live.finish(patience: .milliseconds(20))
    #expect(m.live.text == "one two" && m.live.problem != nil && m.changes == 0)
}

@MainActor @Test func nothingChangesOnceCancelled() async {
    let m = Model()
    m.live.add("one")
    await m.until { m.asked.count == 1 }
    m.live.cancel()
    await m.answer(0, .success("ONE"))
    try? await Task.sleep(for: .milliseconds(30))
    #expect(m.live.text == "one" && m.changes == 0)
}

@Test func requests() throws {
    for p in PolishService.all {
        var s = p.filled(Settings())
        s[Field.apiKey] = "k"
        if p.base == nil {
            #expect(throws: STTError.self) { try p.request("hi", s, PolishStyle()) }
            s["model"] = "m"
        }
        let r = try p.request("hi", s, PolishStyle(words: ["Hark"], extra: "Be brief."))
        let body = try JSON(parsing: try #require(r.httpBody))
        #expect(r.url?.absoluteString.hasSuffix("/v1/chat/completions") == true)
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        #expect(body["messages"][1]["content"] == "<transcript>\nhi\n</transcript>")
        let system = try #require(body["messages"][0]["content"].string)
        #expect(system.contains("Hark") && system.contains("Be brief."))
        #expect(body["reasoning"]["effort"].string == (p.id == "openrouter" ? "minimal" : nil))
        #expect(body["reasoning_effort"].string == ["groq": "low", "openai": "none"][p.id])
    }
}

@Test func onlyTidierTextIsAccepted() {
    #expect(PolishService.accept("<think>hm</think>\n<transcript>Hi.</transcript>", for: "um hi") == "Hi.")
    #expect(PolishService.accept(" ", for: "um") == "um")
    #expect(PolishService.accept(String(repeating: "An answer. ", count: 30), for: "what is a monad") == "what is a monad")
}
