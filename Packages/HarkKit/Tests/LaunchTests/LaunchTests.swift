import Foundation
import RunCore
import Synchronization
import Testing
@testable import Launch
@testable import RunStdout

private let env = ProcessInfo.processInfo.environment

private func collect(_ s: some RunSession) async -> [RunEvent] {
    var out: [RunEvent] = []
    for await e in s.events { out.append(e) }
    return out
}

private func text(_ events: [RunEvent]) -> String {
    events.reduce(into: "") { if case .text(let t) = $1 { $0 += t } }
}

/// The prompt must reach the command exactly, and never run.
@Test(arguments: [
    "it's \"quoted\" and \\backslashed\\",
    "$(touch /tmp/hark-pwned) `touch /tmp/hark-pwned` $HOME ${PATH}",
    "line one\nline two\n\n  indented",
    "'; touch /tmp/hark-pwned; '",
    "a'\u{200D}; touch /tmp/hark-pwned; echo '\u{200D}b", "a'\u{301}; touch /tmp/hark-pwned; echo '\u{FE0F}b",
    "'\u{200C}$(touch /tmp/hark-pwned)'\u{200C}", "-rf --help", "繁體中文 👩‍👩‍👧‍👦 !! !$ #tag * ? [a-z] ~", "trailing newline\n", "\\", "'", "", "a\tb\r\nc",
], ["/bin/bash", "/bin/zsh", "/bin/sh"])
func promptArrivesIntact(prompt: String, shell: String) async throws {
    let p = Profile(name: "t", cwd: "/", run: "printf '%s' \"$PROMPT\"", shell: shell)
    let script = try LaunchScript(p, prompt: prompt, path: env["PATH"]!)
    #expect(try FileManager.default.attributesOfItem(atPath: script.url.path)[.posixPermissions] as? Int == 0o700)
    let child = try ChildProcess(script.url.path, environment: env)
    var data = Data()
    for await d in child.output { data.append(d) }
    #expect(await child.status == 0)
    #expect(String(decoding: data, as: UTF8.self) == prompt)
    #expect(!FileManager.default.fileExists(atPath: script.url.path), "deletes itself")
    #expect(!FileManager.default.fileExists(atPath: "/tmp/hark-pwned"))
}

@Test func readsJSON5AndChecksIt() throws {
    let p = try Profile.parse(Data("""
    { // comment
      name: 'Claude', run: 'claude "$PROMPT"', openWith: 'open -a Ghostty "$COMMAND"', }
    """.utf8))
    #expect(p.cwd == "~" && p.opensElsewhere)
    #expect(throws: LaunchError.self) { try Profile.parse(Data("{name:'a',run:'x',protocol:'acp',openWith:'y'}".utf8)) }
    #expect(throws: LaunchError.self) { try Profile.parse(Data("{name:'a',run:'x',shell:'/opt/homebrew/bin/fish'}".utf8)) }
    #expect(throws: LaunchError.self) { try Profile.parse(Data("{name:'a',run:'  '}".utf8)) }
    #expect(try Profile.parse(Data("{name:'a',run:'x',protocol:'acp',sessionTimeout:15}".utf8)).sessionTimeout == 15)
    #expect(throws: LaunchError.self) { try Profile.parse(Data("{name:'a',run:'x',sessionTimeout:15}".utf8)) }
    #expect(throws: LaunchError.self) { try Profile.parse(Data("{name:'a',run:'x',protocol:'acp',sessionTimeout:-1}".utf8)) }
}

@Test func missingFolderIsExplained() {
    #expect(throws: LaunchError("找不到工作目錄「/no/such」。")) {
        try LaunchScript(Profile(name: "t", cwd: "/no/such", run: "true"), prompt: "", path: "/bin")
    }
}

@Test func sweepsOnlyOldScripts() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "hark-sweep-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for (name, age) in [("old.command", 7200.0), ("new.command", 60), ("old.txt", 7200)] {
        let f = dir.appending(path: name)
        try Data().write(to: f)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: f.path)
    }
    LaunchScript.sweep(in: dir)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["new.command", "old.txt"])
}

@Test func parsesEnvironmentAfterNoise() {
    let d = Data("Welcome!\nPATH=/wrong\u{0}\u{1}hark\u{1}PATH=/a:/b\u{0}X=1=2\nmore\u{0}SHLVL=3\u{0}".utf8)
    #expect(LoginEnvironment.parse(d) == ["PATH": "/a:/b", "X": "1=2\nmore"])
    #expect(LoginEnvironment.parse(Data("nothing".utf8)) == nil)
}

// MARK: Placeholder

private func say(_ source: String?, _ variables: [String: String] = [:], shell: String? = nil, cwd: String = "/", timeout: Duration = .seconds(5)) async -> String? {
    await PlaceholderScript.run(Profile(name: "t", cwd: cwd, run: "true", shell: shell, placeholder: source), variables: variables, timeout: timeout)
}

@Test(arguments: ["/bin/bash", "/bin/zsh", "/bin/sh"])
func placeholderSeesItsVariablesAndFolder(shell: String) async {
    let title = "it's \"$(x)\" 繁體"
    #expect(await say("echo \"$HARK_CONVERSATION_TITLE in $PWD\"", ["HARK_CONVERSATION_TITLE": title], shell: shell, cwd: "/usr") == title + " in /usr")
}

@Test func placeholderIsTheFirstLineWithText() async {
    #expect(await say("echo; echo '  one  '; echo two") == "one")
    #expect(await say("echo one; false") == "one", "`[ … ] && echo` at the end isn't a failure")
    #expect(await say("echo oops >&2; exit 1") == nil)
    #expect(await say("echo one", cwd: "/no/such") == nil)
    #expect(await say(" \n") == nil)
    #expect(await say(nil) == nil)
    #expect(await say("yes")?.isEmpty == false, "endless output is cut off")
    #expect(PlaceholderScript.firstLine(Data(String(repeating: "x", count: 999).utf8))?.count == PlaceholderScript.maxLength)
}

@Test func slowPlaceholdersAreStopped() async throws {
    let tag = uniqueTag()
    #expect(await say("echo one; sleep \(tag)", timeout: .milliseconds(500)) == "one")
    #expect(try await goes(tag, within: 3))

    let other = uniqueTag()
    let asking = Task { await say("echo one; sleep \(other)", timeout: .seconds(60)) }
    for _ in 0..<100 where try await !isAlive(other) { try await Task.sleep(for: .milliseconds(100)) }
    asking.cancel()
    #expect(await asking.value == nil, "nobody wants it any more")
    #expect(try await goes(other, within: 3))
}

// MARK: Output

private func events(_ chunks: String...) -> [RunEvent] {
    var t = TerminalOutput()
    return chunks.flatMap { t.add($0.utf8) } + t.finish()
}

/// What a terminal would show in the end.
private func screen(_ events: [RunEvent]) -> String {
    events.reduce(into: "") { s, e in
        switch e {
        case .text(let t): s += t
        case .rewriteLine(let l): s = (s.lastIndex(of: "\n").map { String(s[...$0]) } ?? "") + l
        default: break
        }
    }
}

@Test func dropsColoursEvenWhenCutInHalf() {
    #expect(screen(events("\u{1B}[1;3", "1mred\u{1B}", "[0m \u{1B}]8;;http://x\u{1B}", "\\link\u{1B}]8;;\u{7}!")) == "red link!")
}

@Test func carriageReturnRedrawsTheLine() {
    #expect(screen(events("a\n10%\r20%", "\r", "\u{1B}[K30%\nb")) == "a\n30%\nb")
    #expect(screen(events("a\r", "\nb\r\nc")) == "a\nb\nc")
    #expect(screen(events("x\r", "y\r", "z")) == "z")
    #expect(screen(events("1%\r2%\r\n3%\r4%")) == "2%\n4%")
}

@Test func keepsCharactersCutBetweenReads() {
    var t = TerminalOutput()
    let out = Array("繁👩‍👧é".utf8).flatMap { t.add([$0]) } + t.finish()
    #expect(text(out) == "繁👩‍👧é")
}

@Test func manyRedrawsBecomeOne() {
    var t = TerminalOutput()
    let e = t.add((0..<50_000).map { "\($0)%" }.joined(separator: "\r").utf8)
    #expect(e.count <= 2 && e.last == .rewriteLine("49999%"))
}

@Test func stopsAfterTooManyLines() {
    var t = TerminalOutput()
    _ = t.add(String(repeating: "\n", count: TerminalOutput.maxLines + 1).utf8)
    #expect(t.isFull)
}

@Test func stopsAtTheLimit() {
    var t = TerminalOutput()
    let mb = String(repeating: "x", count: TerminalOutput.limit)
    #expect(t.add(mb.utf8) == [.text(mb)])
    #expect(t.add("y".utf8).count == 2)
    #expect(t.add("z".utf8).isEmpty)
}

// MARK: Sessions

@Test func showsOutputThenFinishes() async {
    let e = await collect(StdoutSession(Profile(name: "t", cwd: "/", run: "echo \"$PROMPT\" | tr a-z A-Z; read x; echo \"[$x]\""), prompt: "hi"))
    #expect(text(e) == "HI\n[]\n")
    #expect(e.last == .finished)
}

@Test func failureShowsStandardError() async {
    let e = await collect(StdoutSession(Profile(name: "t", cwd: "/", run: "echo partial; no_such_command_x \"$PROMPT\""), prompt: "hi"))
    guard case .failed(let m)? = e.last else { Issue.record("\(e)"); return }
    #expect(m.contains("no_such_command_x: command not found"))
    #expect(!m.contains(".command:"))
    #expect(text(e) == "partial\n")
}

@Test func cancelStopsEverythingItStarted() async throws {
    let tag = "3\(Int.random(in: 1000...9999)).25"
    let s = StdoutSession(Profile(name: "t", cwd: "/", run: "echo go; sleep \(tag) & sleep \(tag); echo no"), prompt: "")
    var seen: [RunEvent] = []
    let began = Date.now
    for await e in s.events {
        seen.append(e)
        if case .text = e { await s.cancel() }
    }
    #expect(seen == [.text("go\n"), .finished])
    #expect(Date.now.timeIntervalSince(began) < 5)
    // A child forked just as the group was told to stop can miss that; it
    // goes with the forced stop two seconds later.
    var gone = false
    for _ in 0..<30 where !gone {
        gone = try await ChildProcess("/usr/bin/pgrep", ["-f", "sleep \(tag)"], environment: env).status == 1
        if !gone { try await Task.sleep(for: .milliseconds(100)) }
    }
    #expect(gone, "no sleep left behind")
}

/// `server &` keeps the pipe open after the command itself is done.
@Test func backgroundChildrenDoNotHoldItOpen() async {
    let began = Date.now
    let e = await collect(StdoutSession(Profile(name: "t", cwd: "/", run: "sleep 15 & echo done"), prompt: ""))
    #expect(e == [.text("done\n"), .finished])
    #expect(Date.now.timeIntervalSince(began) < 10)
}

@Test func openingReportsFailureAndCleansUp() async {
    let ok = await collect(OpenSession(Profile(name: "t", cwd: "/", run: "true", openWith: "\"$COMMAND\""), prompt: ""))
    #expect(ok == [.finished])
    let bad = await collect(OpenSession(Profile(name: "t", cwd: "/", run: "true", openWith: "echo \"$COMMAND\" >&2; exit 3"), prompt: ""))
    guard case .failed(let path)? = bad.last else { Issue.record("\(bad)"); return }
    #expect(path.hasSuffix(".command") && !FileManager.default.fileExists(atPath: path))
}

@Test func childInputAndEcho() async throws {
    let c = try ChildProcess("/bin/cat", environment: env, input: true)
    c.write(Data("one ".utf8))
    c.write(Data("two".utf8))
    c.closeInput()
    var data = Data()
    for await d in c.output { data.append(d) }
    #expect(String(decoding: data, as: UTF8.self) == "one two")
    #expect(await c.status == 0)
}

// MARK: Leaving nothing behind

private func isAlive(_ tag: String) async throws -> Bool {
    try await ChildProcess("/usr/bin/pgrep", ["-f", "sleep \(tag)"], environment: env).status == 0
}

private func goes(_ tag: String, within seconds: Double) async throws -> Bool {
    for _ in 0..<Int(seconds * 10) {
        if try await !isAlive(tag) { return true }
        try await Task.sleep(for: .milliseconds(100))
    }
    return false
}

private func uniqueTag() -> String { "3\(Int.random(in: 100_000...999_999)).5" }

/// Job control puts each job in a process group of its own.
@Test func stopReachesJobsInOtherGroups() async throws {
    let tag = uniqueTag()
    let s = StdoutSession(Profile(name: "t", cwd: "/", run: "set -m; sleep \(tag) & echo go; wait"), prompt: "")
    for await e in s.events { if case .text = e { await s.cancel() } }
    #expect(try await goes(tag, within: 3))
}

@Test func quittingForcesWhatIgnoresStopping() async throws {
    let tag = uniqueTag()
    let c = try ChildProcess("/bin/bash", ["-c", "(trap '' TERM; sleep \(tag); sleep \(tag)) & echo go; sleep 0.2"], environment: env)
    for await _ in c.output { break }
    c.terminate()
    _ = await c.status
    c.killNow()
    #expect(try await goes(tag, within: 0.8), "didn't wait for the two seconds")
}

@Test func whatWasLeftRunningOnPurposeStays() async throws {
    let tag = uniqueTag()
    let c = try ChildProcess("/bin/bash", ["-c", "sleep \(tag) >/dev/null 2>&1 & echo done"], environment: env)
    #expect(await c.status == 0)
    c.killNow()
    #expect(try await isAlive(tag))
    _ = await (try ChildProcess("/usr/bin/pkill", ["-f", "sleep \(tag)"], environment: env)).status
}

// MARK: Opening a terminal

@Test func terminalsThatStayOpenDoNotHoldTheBar() async {
    let began = Date.now
    let e = await collect(OpenSession(Profile(name: "t", cwd: "/", run: "true", openWith: "\"$COMMAND\"; sleep 15"), prompt: ""))
    #expect(e == [.finished] && Date.now.timeIntervalSince(began) < 10)
}

@Test func lateFailuresAreStillReported() async throws {
    let late = Mutex<String?>(nil)
    let s = OpenSession(Profile(name: "t", cwd: "/", run: "true", openWith: "sleep 1.2; echo \"$COMMAND\" >&2; exit 1"), prompt: "") { m in late.withLock { $0 = m } }
    #expect(await collect(s) == [.finished])
    for _ in 0..<30 where late.withLock({ $0 }) == nil { try await Task.sleep(for: .milliseconds(100)) }
    let path = try #require(late.withLock { $0 })
    #expect(!FileManager.default.fileExists(atPath: path), "the prompt isn't left on disk")
}

@Test func openingCanBeCalledOff() async throws {
    let mark = FileManager.default.temporaryDirectory.appending(path: "hark-\(UUID())").path
    let s = OpenSession(Profile(name: "t", cwd: "/", run: "true", openWith: "sleep 0.5; touch \(mark)"), prompt: "")
    try await Task.sleep(for: .milliseconds(50))
    await s.cancel()
    #expect(await collect(s) == [.finished])
    try await Task.sleep(for: .milliseconds(700))
    #expect(!FileManager.default.fileExists(atPath: mark))
}
