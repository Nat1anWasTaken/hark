import Foundation
import Launch
import Testing
@testable import HarkConfig

private func temporary() -> ProfileStore {
    ProfileStore(folder: FileManager.default.temporaryDirectory.appending(path: "hark-profiles-\(UUID())"))
}

@Test func templatesAllLoad() throws {
    let s = temporary()
    try s.installTemplates()
    defer { try? FileManager.default.removeItem(at: s.folder) }
    let entries = s.list()
    #expect(entries.count == Template.all.count)
    for e in entries { #expect(throws: Never.self) { try e.result.get() } }
    #expect(try s.load("claude-code").openWith == Opener.preferred.command)
    #expect(try s.load("opencode").protocol == .acp)
    #expect(try s.load("opencode").sessionTimeout == 60)
    let reply = try s.load("claude-reply").run
    #expect(reply.contains("-- \"$PROMPT\" | \njq -rj"))
    #expect(reply.contains(#"then "\n\n→ \(.content_block.name)\n\n""#))
}

/// The jq filter in the template, on events as Claude Code prints them.
@Test func streamTemplateShowsTextAndTools() async throws {
    let s = temporary()
    try s.installTemplates()
    defer { try? FileManager.default.removeItem(at: s.folder) }
    // Foundation keeps the line breaks of continued strings and the JSON5
    // standard drops them; the script has to work either way.
    let kept = try s.load("claude-reply").run
    for run in [kept, kept.replacing("\n", with: "")] { try await check(run) }
}

private func check(_ run: String) async throws {
    let lines = [
        #"{"type":"system","subtype":"init"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"先看"}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","name":"Bash"}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"x"}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"好了"}}}"#,
        #"{"type":"result","result":"好了"}"#,
    ].joined(separator: "\n")
    let fake = "claude() { printf '%s\\n' \"$LINES_\"; }\n" + run
    var env = ProcessInfo.processInfo.environment
    env["LINES_"] = lines
    let child = try ChildProcess("/bin/bash", ["-c", fake], environment: env)
    var out = Data()
    for await d in child.output { out.append(d) }
    #expect(await child.status == 0, "\(child.errorOutput)")
    #expect(String(decoding: out, as: UTF8.self) == "先看\n\n→ Bash\n\n好了")
}

@Test func savesAndNames() throws {
    let s = temporary()
    defer { try? FileManager.default.removeItem(at: s.folder) }
    let p = Profile(name: "My Agent!", cwd: "~/x", run: "a 'b' \"$PROMPT\"\nc", openWith: "o \"$COMMAND\"", placeholder: "echo \"$HARK_PROFILE_NAME\"")
    #expect(s.newID(for: p.name) == "my-agent")
    try s.save(p, as: "my-agent")
    #expect(try s.load("my-agent") == p)
    #expect(s.newID(for: p.name) == "my-agent-2")
    #expect(s.newID(for: "！") == "profile")
    #expect(!s.hasComments("my-agent"))
}

@Test func findsCommentsOnlyOutsideStrings() {
    #expect(!ProfileStore.hasComments(#"{ run: 'curl https://x.y // "z"', a: "\"//" }"#))
    #expect(ProfileStore.hasComments("{ a: 1, // why\n }"))
    #expect(ProfileStore.hasComments("{ /* why */ a: 1 }"))
}

@Test func brokenProfilesSayWhy() throws {
    let s = temporary()
    try FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: s.folder) }
    try Data("{ name: 'x' }".utf8).write(to: s.url("a"))
    #expect(throws: LaunchError("無法讀取 a.json5：缺少「run」。")) { try s.load("a") }
    #expect(s.list().first?.name == "a")
}
