#if DEMO
import AppKit
import BarUI
import RunCore

/// Walks the bar through every state and reports on its frames.
/// `HARK_DEMO=tour` runs once and quits; without it the demo waits for you.
/// `HARK_SHOTS=<dir>` saves a picture at each stop.
/// `HARK_POSITION=bottom` opens the bar there, or at any other `BarPosition`.
final class Demo {
    private let bar: BarController
    private var frames: [Double] = []
    private var late = 0
    private var longest = 0.0

    init(_ bar: BarController) {
        self.bar = bar
        bar.takesFocus = ProcessInfo.processInfo.environment["HARK_DEMO"] == nil
        if let p = ProcessInfo.processInfo.environment["HARK_POSITION"].flatMap(BarPosition.init) { bar.position = { p } }
        if ProcessInfo.processInfo.environment["HARK_LIGHT"] != nil { NSApp.appearance = NSAppearance(named: .aqua) }
        bar.onSubmit = { prompt in
            if prompt.contains("throw") { throw DemoError() }
            return ScriptedSession(Self.script(for: prompt))
        }
        bar.onWantCommands = { bar.setCommands(Self.commands) }
        bar.onChoose = { _, _ in [.steered("這個 repo 的測試怎麼跑？"), .text("執行 `Scripts/test.sh` 就可以了。")] }
        bar.goesOn = { _ in true }
        bar.onListen = { [weak self] on in if on { self?.dictate() } else { bar.dictationEnded() } }
        bar.onFrame = { [weak self] dt, expected in
            guard let self, dt < 0.5 else { return }
            self.frames.append(dt)
            if dt > expected * 1.5 { self.late += 1 }
            self.longest = max(self.longest, dt)
        }
        switch ProcessInfo.processInfo.environment["HARK_DEMO"] {
        case "tour": Task { await tour() }
        case "look": Task { await look() }
        case "commands": Task { await commands() }
        case "ball": Task { await ball() }
        case "open": Task { await open() }
        case "tabs": Task { await tabs() }
        case "rest": Task { await rest() }
        default: break
        }
    }

    /// Everything as in the real app, but without the keyboard.
    init(plain bar: BarController) {
        self.bar = bar
        bar.takesFocus = false
    }

    /// `HARK_DEMO=real`: send `HARK_PROMPT` to the default profile for real,
    /// answer permission with `HARK_ANSWER` seconds' delay, and report.
    init(real bar: BarController) {
        self.bar = bar
        bar.takesFocus = false
        let env = ProcessInfo.processInfo.environment
        bar.onHiddenEvent = { event, _ in print("hidden:", event) }
        Task {
            await pause(0.3)
            bar.show()
            bar.type(env["HARK_PROMPT"] ?? "hi")
            let began = Date.now
            bar.submit()
            var asked = false
            while bar.isRunning, Date.now.timeIntervalSince(began) < 50 {
                await pause(0.1)
                if let q = bar.question, !asked {
                    asked = true
                    print("asked: \(q.title) | \(q.detail ?? "-") | \(q.options.map(\.label))")
                    await pause(0.6)
                    await shot((env["HARK_NAME"] ?? "real") + "-asked")
                    bar.allow()
                }
            }
            print(String(format: "ended after %.1f s, shown: %@", Date.now.timeIntervalSince(began), bar.isShown ? "yes" : "no"))
            print(bar.contents)
            await pause(0.6)
            await shot(env["HARK_NAME"] ?? "real")
            NSApp.terminate(nil)
        }
    }

    struct DemoError: LocalizedError {
        var errorDescription: String? { "找不到指令「claude」。請在設定裡檢查 profile 的指令。" }
    }

    private func report(_ name: String) {
        let ms = frames.map { $0 * 1000 }.sorted()
        if !ms.isEmpty {
            print(String(format: "%@  frames %d  median %.2f ms  p95 %.2f ms  longest %.1f ms  late %d",
                         name.padding(toLength: 12, withPad: " ", startingAt: 0), ms.count, ms[ms.count / 2], ms[Int(Double(ms.count) * 0.95)], longest * 1000, late))
        }
        frames = []; late = 0; longest = 0
        fflush(stdout)
    }

    private func shot(_ name: String) async {
        report(name)
        guard let dir = ProcessInfo.processInfo.environment["HARK_SHOTS"] else { return }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/sbin/screencapture")
        // screencapture counts from the top of the first screen.
        let r = bar.frame, top = NSScreen.screens[0].frame.maxY - r.maxY
        p.arguments = ["-x", "-R", "\(Int(r.minX)),\(Int(top)),\(Int(r.width)),\(Int(r.height))", "\(dir)/\(name).png"]
        try? p.run()
        while p.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
        frames = []; late = 0; longest = 0
    }

    private func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    private static var footprint: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// `HARK_DEMO=memory`: what's left behind after each thing is used.
    func memory(_ settings: SettingsWindow) async {
        func note(_ what: String) { print(String(format: "%6.1f MB  %@", Self.footprint, what)); fflush(stdout) }
        await pause(1.5); note("idle")
        for i in 1...5 {
            let t = CACurrentMediaTime()
            bar.show(); CATransaction.flush()
            print(String(format: "  show %d: %.1f ms", i, (CACurrentMediaTime() - t) * 1000))
            await pause(0.35); if i == 1 { note("bar open") }
            bar.hide(); await pause(0.3)
        }
        await pause(0.5); note("bar shown five times, closed")
        bar.show(); bar.type("fast"); bar.submit(); await pause(1); note("with a reply")
        bar.hide(); await pause(0.4); bar.show(); bar.hide(); await pause(0.6); note("reply dismissed")
        for _ in 0..<4 { await pause(2); note("  two seconds later") }
        bar.show(); bar.type("這個 repo 的測試怎麼跑？"); bar.submit()
        for _ in 0..<5 { await pause(1); note("  streaming") }
        await pause(4); bar.hide(); await pause(0.4); bar.show(); bar.hide(); await pause(6); note("streamed reply dismissed, settled")
        settings.show(activating: false); await pause(1); note("settings open")
        settings.close(); await pause(2); note("settings closed")
        NSApp.terminate(nil)
    }

    /// Just enough to judge colours and spacing, in a few seconds.
    private func look() async {
        await pause(0.3)
        bar.type("這個 repo 的測試怎麼跑？")
        bar.show()
        await pause(0.4); await shot("look-prompt")
        bar.type("fast"); bar.submit()
        await pause(1.2); await shot("look-reply")
        bar.type("permission"); bar.submit()
        await pause(1.4); await shot("look-permission")
        NSApp.terminate(nil)
    }

    private static let commands: [Command] = [
        .init(name: "new", description: "開始新對話，後面可以直接接第一句話", origin: "Hark"),
        .init(name: "clear", description: "開始新對話，後面可以直接接第一句話", origin: "Hark"),
        .init(name: "resume", description: "回到之前的對話", hint: "搜尋對話", origin: "Hark", choices: [
            .init(id: "1", title: "這個 repo 的測試怎麼跑？", detail: "5 分鐘前"),
            .init(id: "2", title: "Find out why the release workflow fails on Intel and suggest the smallest fix that keeps both architectures", detail: "3 小時前"),
            .init(id: "3", title: "幫我寫一封信給場地方", detail: "2 天前"),
        ]),
        .init(name: "compact", description: "Manually compact the session context", hint: "optional custom instructions"),
        .init(name: "session", description: "Show session stats (messages, tokens, cost, session file)"),
        .init(name: "review", description: "review changes [commit|branch|pr], defaults to uncommitted", hint: "commit"),
        .init(name: "export", description: "Export session to an HTML file in the session cwd"),
        .init(name: "skill:disk-cleanup", description: "Find and reclaim disk space on this Mac — fan out read-only investigation agents, merge their findings", hint: "optional arguments"),
        .init(name: "skill:murmur", description: "Read and answer questions about the live transcript in murmur, a terminal app that transcribes", hint: "optional arguments"),
        .init(name: "skill:reply-as-nathan", description: "依實際互動模式代擬或改寫訊息，包含工作長訊息、即時協作短訊息、朋友閒聊、技術討論", hint: "optional arguments"),
        .init(name: "skill:tmux", description: "Remote control tmux sessions for interactive CLIs", hint: "optional arguments"),
    ]

    /// The menu of commands, on its own and with a reply.
    private func commands() async {
        await pause(0.4); bar.show(); await pause(0.4); report("shown")
        bar.type("/"); await pause(0.09); await shot("c0-opening")
        await pause(0.5); await shot("c1-all")
        for _ in 0..<7 { bar.press(#selector(NSResponder.moveDown(_:))); await pause(0.12) }
        await pause(0.4); await shot("c2-scrolled")
        for s in ["/s", "/se", "/s", "/sk", "/skm"] { bar.type(s); await pause(0.12) }
        await pause(0.3); await shot("c3-fuzzy")
        bar.type("/re"); await pause(0.4); await shot("c4-ghost")
        bar.press(#selector(NSResponder.insertTab(_:))); await pause(0.4); await shot("c5-hint")
        bar.type("fast"); bar.submit(); await pause(1); report("reply")
        bar.type("/"); await pause(0.6); await shot("c6-reply")
        bar.press(#selector(NSResponder.cancelOperation(_:))); await pause(0.6); await shot("c7-closed")
        bar.type("/resume "); await pause(0.6); await shot("c8-resume")
        bar.press(#selector(NSResponder.insertNewline(_:))); await pause(0.6); await shot("c9-resumed")
        let before = frames.count
        await pause(2)
        print("frames while idle: \(frames.count - before)")
        fflush(stdout)
        NSApp.terminate(nil)
    }

    /// `HARK_DEMO=latency`: how soon the bar moves once it's told to open,
    /// with everything the default profile asks for.
    func latency(_ open: () -> Void) async {
        await pause(1.5)
        for i in 1...8 {
            var first: CFTimeInterval?
            bar.onFrame = { _, _ in if first == nil { first = CACurrentMediaTime() } }
            let began = CACurrentMediaTime()
            open()
            let returned = CACurrentMediaTime()
            await pause(0.6)
            print(String(format: "open %d: %.1f ms of work, first frame after %.1f ms", i, (returned - began) * 1000, ((first ?? .nan) - began) * 1000))
            fflush(stdout)
            bar.hide(); await pause(0.6)
        }
        NSApp.terminate(nil)
    }

    /// Opening and closing, empty and with a reply, and changing its mind.
    private func open() async {
        await pause(0.4)
        bar.expect(true); await pause(0.25); await shot("o-dot")
        bar.expect(false); await pause(0.4); report("dot gone")
        for name in ["empty", "reply"] {
            bar.show(); await pause(0.05); await shot("o-\(name)-opening")
            await pause(0.6); bar.hide(); await pause(0.5)
            bar.show(); await pause(0.6); report("\(name) open"); await shot("o-\(name)-open")
            bar.hide(); await shot("o-\(name)-closing")
            await pause(0.5)
            bar.show(); await pause(0.6); report("again")
            bar.hide(); await pause(0.08); bar.show(); await pause(0.5); report("turned round")
            if name == "empty" { bar.type("fast"); bar.submit(); await pause(1.2) }
            bar.hide(); await pause(0.5); report("closed")
        }
        NSApp.terminate(nil)
    }

    /// Into the ball and back. `HARK_REST` is how long it stays one, to
    /// measure what that costs.
    private func ball() async {
        let env = ProcessInfo.processInfo.environment
        await pause(0.4)
        if env["HARK_KEYS"] != nil { bar.takesFocus = true }
        bar.show(); bar.type("這個 repo 的測試怎麼跑？"); bar.submit()
        await pause(1.2); report("running")
        print("keyboard in the bar:", NSApp.keyWindow != nil)
        bar.hide(); await pause(0.12); await shot("b0-shrinking")
        await pause(0.8); await shot("b1-ball")
        bar.hover(true); await pause(0.6); await shot("b1-hover"); bar.hover(false)
        print("keyboard in the ball:", NSApp.keyWindow != nil)
        bar.takesFocus = false
        bar.show(); await pause(0.12); await shot("b2-growing")
        bar.hide(); bar.show(); bar.hide(); await pause(1); report("interrupted")
        while bar.isRunning { await pause(0.1) }
        await pause(1); await shot("b3-reply")
        print("opened itself:", bar.isShown, "says:", bar.ballText)
        bar.hover(true); await pause(0.5); await shot("b3-hover"); bar.hover(false)
        bar.show(); await pause(0.8); await shot("b3-open")
        bar.hide(); await pause(0.4)
        bar.show(); bar.type("permission"); bar.submit(); bar.hide()
        await pause(1.6); await shot("b4-question")
        if let rest = env["HARK_REST"].flatMap(Double.init) {
            bar.show(); await pause(0.6); bar.allow()
            while bar.isRunning { await pause(0.1) }
            bar.type("sleep"); bar.submit(); await pause(0.3); bar.hide(); await pause(1); report("before rest")
            var from = rusage(), to = rusage()
            getrusage(RUSAGE_SELF, &from)
            await pause(rest)
            getrusage(RUSAGE_SELF, &to)
            func ms(_ r: rusage) -> Double { Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1000 + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1000 }
            print(String(format: "ball for %.0f s: %.1f ms of CPU, %d frames", rest, ms(to) - ms(from), frames.count))
        }
        fflush(stdout)
        NSApp.terminate(nil)
    }

    /// Several conversations at once: the strip, switching, and the ball.
    private func tabs() async {
        await pause(0.4); bar.show()
        bar.type("這個 repo 的測試怎麼跑？"); bar.submit(); await pause(1); report("one tab")
        bar.newTab(); await pause(0.09); await shot("t0-opening")
        await pause(0.6); await shot("t1-new")
        bar.type("fast 整理 release notes"); bar.submit(); await pause(0.8); await shot("t2-two")
        bar.newTab(); bar.type("permission 部署到測試機"); bar.submit(); await pause(1.4); await shot("t3-question")
        bar.pick(1); await pause(0.07); await shot("t4-switching")
        await pause(0.6); await shot("t5-first")
        for round in 1...2 {
            var took: [Double] = []
            for i in 0..<16 {
                let t = CACurrentMediaTime()
                bar.pick(i % 3 + 1)
                let picked = CACurrentMediaTime()
                CATransaction.flush()
                took += [(picked - t) * 1000, (CACurrentMediaTime() - picked) * 1000]
                await pause(0.06)
            }
            await pause(0.8); report("switching \(round)")
            print("  pick, draw (ms):", stride(from: 0, to: 32, by: 2).map { String(format: "%.1f+%.1f", took[$0], took[$0 + 1]) }.joined(separator: " "))
        }
        bar.hint(true); await pause(0.3); await shot("t6-numbers"); bar.hint(false)
        bar.newTab(); bar.type("sleep 翻譯文件"); bar.submit(); await pause(0.4)
        bar.closeTab(); await pause(0.5); await shot("t7-close")
        await pause(3.2)
        bar.hide(); await pause(1); await shot("t8-ball-question")
        bar.list(true); await pause(0.1); await shot("t9-list-opening")
        await pause(0.7); await shot("t10-list"); bar.list(false); await pause(0.6); report("list")
        bar.show(); bar.pick(3); await pause(0.7); bar.allow(); await pause(0.5)
        bar.pick(1); bar.type("這個 repo 的測試怎麼跑？"); bar.submit(); await pause(0.2)
        bar.hide(); await pause(1.2); await shot("t11-two-working")
        while bar.isRunning { await pause(0.1) }
        await pause(0.6); await shot("t12-done-card")
        await pause(8.5); await shot("t13-mark")
        let before = frames.count
        await pause(2)
        print("frames while a ball: \(frames.count - before)")
        fflush(stdout)
        NSApp.terminate(nil)
    }

    /// What a ball costs with `HARK_AGENTS` at work, for `HARK_REST` seconds.
    private func rest() async {
        let env = ProcessInfo.processInfo.environment
        let count = env["HARK_AGENTS"].flatMap(Int.init) ?? 1, seconds = env["HARK_REST"].flatMap(Double.init) ?? 12
        await pause(0.4); bar.show()
        for i in 0..<count { if i > 0 { bar.newTab() }; bar.type("sleep \(i)"); bar.submit(); await pause(0.3) }
        bar.hide(); await pause(1.5); await shot("r-\(count)")
        let from = Self.cpu
        await pause(seconds)
        print(String(format: "%d at work for %.0f s: %.1f ms of CPU per second, %d frames, %.1f MB", count, seconds, (Self.cpu - from) / seconds, frames.count, Self.footprint))
        fflush(stdout)
        NSApp.terminate(nil)
    }

    private static var cpu: Double {
        var r = rusage()
        getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1000 + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1000
    }

    private func tour() async {
        await pause(0.8)
        let t0 = CACurrentMediaTime()
        bar.show()
        CATransaction.flush()
        print(String(format: "show() took %.1f ms", (CACurrentMediaTime() - t0) * 1000))
        await pause(0.6); await shot("1-empty")
        bar.setListening(true)
        await pause(0.9); await shot("2-connecting")
        await pause(1.1); await shot("2-listening")
        await pause(1.6); bar.setListening(false)
        await pause(0.4); await shot("3-dictated")
        bar.type("這個專案的測試怎麼跑？\n順便看一下 CI 的設定，\n然後把結果整理成表格"); await pause(0.5); await shot("4-multiline")
        bar.type("這個 repo 的測試怎麼跑？")
        bar.submit()
        await pause(0.25); await shot("5-running")
        await pause(1.6); await shot("6-streaming")
        await pause(6.5); await shot("7-reply")
        bar.type("permission"); bar.submit()
        await pause(1.6); await shot("8-permission")
        bar.stop(); await pause(0.6); await shot("9-stopped")
        bar.type("throw 修好登入頁"); bar.submit()
        await pause(0.7); await shot("10-error")
        bar.hide(); await pause(0.4)
        for _ in 0..<6 { bar.toggle(); await pause(0.07) }
        await pause(0.4); report("interrupted")
        bar.hide(); await pause(0.4)
        NSApp.terminate(nil)
    }

    private func dictate() {
        let words = ["幫我", "看一下", "這個 PR", "為什麼", " CI 會", "失敗"]
        // Long enough to see it connecting.
        bar.setConnecting(true)
        Task {
            await pause(1.5)
            bar.setConnecting(false)
        }
        Task {
            var said = ""
            for (i, w) in words.enumerated() where bar.isListening {
                for step in 0..<9 {
                    guard bar.isListening else { return }
                    bar.setLevel(Float(abs(sin(Double(i * 9 + step) * 0.7))) * 0.9)
                    try? await Task.sleep(for: .milliseconds(50))
                }
                bar.setDictation(finalized: said, volatile: w)
                try? await Task.sleep(for: .milliseconds(60))
                said += w
                bar.setDictation(finalized: said, volatile: i + 1 < words.count ? words[i + 1] : "")
            }
        }
    }

    private static func script(for prompt: String) -> [ScriptedSession.Step] {
        if prompt.contains("permission") {
            return [
                .wait(.milliseconds(300)),
                .emit(.activity(.init(id: "1", title: "讀取 login.test.ts", state: .running))),
                .wait(.milliseconds(400)),
                .emit(.activity(.init(id: "1", title: "讀取 login.test.ts", state: .done))),
                .ask(.init(id: "p", title: "bash", detail: "cd ~/Developments/web && npm test -- --filter login\n~/Developments/web/login.test.ts", options: [
                    .init(id: "a", label: "允許一次", kind: .allowOnce),
                    .init(id: "b", label: "一律允許", kind: .allowAlways),
                    .init(id: "c", label: "拒絕", kind: .rejectOnce),
                ])),
                .emit(.text("測試都通過了。")),
                .emit(.finished),
            ]
        }
        if prompt.contains("sleep") {
            return (0..<4000).flatMap { [.emit(.text("word \($0) ")), .wait(.milliseconds(50))] }
        }
        let reply = """
        在根目錄執行 `make test` 就會跑完**所有**測試。

        ## 只跑其中一部分

        - `swift test --filter BarUITests` 只跑介面
        - `swift test --filter RunCore` 只跑核心，速度快很多
        - 加上 `--parallel` 可以平行執行

        ```sh
        cd Packages/HarkKit
        swift test --filter RunCore --parallel
        ```

        CI 用的是同一組指令，設定在 [ci.yml](https://example.com)。如果本機會過、CI 不會過，通常是 Xcode 版本不同，可以先比對 `xcodebuild -version` 的輸出。

        1. 確認版本一致
        2. 清掉 `.build` 再試一次
        3. 還是不行就看 CI 的完整紀錄

        > 第一次執行會比較久，因為要先編譯所有相依的模組。

        需要的話，我可以直接幫你把失敗的測試修好。
        """
        if prompt.contains("fast") { return [.emit(.text(reply)), .emit(.finished)] }
        var steps: [ScriptedSession.Step] = [.wait(.milliseconds(500))]
        for t in ["讀取 Makefile", "搜尋 swift test"] {
            steps += [.emit(.activity(.init(id: t, title: t, state: .running))), .wait(.milliseconds(350)),
                      .emit(.activity(.init(id: t, title: t, state: .done)))]
        }
        var rest = Substring(reply)
        while !rest.isEmpty {
            let n = Int.random(in: 1...7)
            steps += [.emit(.text(String(rest.prefix(n)))), .wait(.milliseconds(22))]
            rest = rest.dropFirst(n)
        }
        return steps + [.emit(.finished)]
    }
}
#endif
