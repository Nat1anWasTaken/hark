import AppKit
import BarUI
import HarkConfig
import Hotkeys
import Launch
import RunCore
import RunStdout

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let bar = BarController()
    private let model = SettingsModel()
    private lazy var settingsWindow = SettingsWindow(model)
    private lazy var dictation = Dictation(bar) { [model] in model.settings }
    private lazy var notifier = Notifier { [bar] in bar.show(tab: $0) }
    private let agents = Agents()
    private var statusItem: NSStatusItem?
    /// The last run of each tab, whose processes are ours to stop when Hark
    /// quits, and the folder it works in.
    private var running: [Int: (session: any RunSession, abandon: () -> Void, folder: String)] = [:]
    /// Whose agent gets what's in the bar.
    private var profileID: String { bar.owner ?? model.settings.defaultProfile }
    /// A press that may yet turn into a hold.
    private var closing: DispatchWorkItem?
    /// Finding out what an empty prompt says.
    private var placeholding: [Task<Void, Never>] = []
    #if DEMO
    private var demo: Demo?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeStatusItem()
        bar.position = { [model] in BarPosition(rawValue: model.settings.barPosition) ?? .center }
        bar.maxHeight = { [model] in CGFloat(model.settings.barMaxHeight) }
        #if DEMO
        if ProcessInfo.processInfo.environment["HARK_DEMO"] == "settings" {
            try? model.profiles.installTemplates()
            Task {
                await settingsWindow.pictures(ProcessInfo.processInfo.environment["HARK_SHOTS"]!)
                NSApp.terminate(nil)
            }
            return
        }
        if ProcessInfo.processInfo.environment["HARK_DEMO"] == "memory" {
            demo = Demo(bar)
            Task { await demo?.memory(settingsWindow) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["HARK_DEMO"], mode != "real", mode != "latency" {
            demo = Demo(bar)
            return
        }
        #endif
        bar.onSubmit = { [weak self] in
            guard let self else { throw CancellationError() }
            let id = self.profileID
            return self.start(try self.model.profiles.load(id), id, $0)
        }
        bar.onWantCommands = { [weak self] in
            guard let self else { return }
            let id = self.profileID
            guard let profile = try? self.model.profiles.load(id) else { return self.bar.setCommands([]) }
            self.agents.offer(id, profile, to: self.bar) { [weak self] in self?.profileID == id }
        }
        bar.onChoose = { [weak self] _, choice in
            guard let self, let profile = try? self.model.profiles.load(self.profileID) else { return [] }
            let tab = self.bar.tab
            let (events, title) = self.agents.goBack(to: choice, in: tab, self.profileID, profile) { [bar = self.bar] in bar.restore($0, in: tab) }
            self.bar.rename(title)
            return events
        }
        model.onHistoryCleared = { [agents] in agents.forgetPast() }
        bar.goesOn = { [weak self] tab in
            // Only the current tab may lack an owner, before it's ever opened.
            guard let self, let id = self.bar.owner(of: tab) ?? (tab == self.bar.tab ? self.profileID : nil),
                  let profile = try? self.model.profiles.load(id) else { return false }
            return self.agents.goesOn(tab, id, profile)
        }
        bar.onFresh = { [weak self] tab in
            guard let self, let id = self.bar.owner(of: tab) ?? Optional(self.profileID), let profile = try? self.model.profiles.load(id) else { return }
            self.agents.startOver(tab, id, profile)
        }
        bar.onForget = { [weak self] in self?.forget($0) }
        agents.isOpen = { [bar] in bar.isOpen($0) }
        agents.onTitle = { [bar] in bar.rename(tab: $0, $1) }
        bar.onWantPlaceholder = { [weak self] in self?.offerPlaceholder() }
        bar.onSent = { [model] in model.history.add($0) }
        bar.history = { [model] in model.history.prompts }
        bar.onListen = { [weak self] in self?.dictation.set($0) }
        bar.onHiddenEvent = { [weak self] in self?.notifier.post($0, $1) }
        model.tryOut = { [weak self] in self?.tryOut($0) }
        #if DEMO
        if ProcessInfo.processInfo.environment["HARK_DEMO"] == "real" {
            demo = Demo(real: bar)
            return
        }
        if ProcessInfo.processInfo.environment["HARK_DEMO"] == "latency" {
            demo = Demo(plain: bar)
            Task { await demo?.latency { [bar, model] in bar.open(model.settings.defaultProfile) } }
            return
        }
        #endif
        model.shortcutCenter.onTrigger = { [weak self] in self?.use($0, $1) }
        model.shortcutCenter.onPromise = { [bar] in bar.expect($0) }
        model.applyShortcuts()
        // Nothing below is needed for the first showing.
        Task(priority: .utility) { [model] in
            _ = await LoginEnvironment.shared.values()
            try? model.profiles.installTemplates()
            LaunchScript.sweep()
        }
    }

    /// Hark was opened again while running, from Finder or by a second copy.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // A click on the Dock icon, which is there while settings are open.
        if settingsWindow.isOpen { settingsWindow.show(); return false }
        openBar()
        return false
    }

    /// An agent may have work going on outside its own processes, so it's
    /// told to stop before they are.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        agents.abandon()
        placeholding.forEach { $0.cancel() }
        // Even when they're over: something may still have a moment left to stop.
        let all = running
        let busy = all.filter { bar.isRunning($0.key) }
        guard !busy.isEmpty else { all.values.forEach { $0.abandon() }; return .terminateNow }
        Task {
            for run in busy.values { await run.session.cancel() }
            try? await Task.sleep(for: .milliseconds(400))
            all.values.forEach { $0.abandon() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// A tab is gone. Its agent was told to stop, and gets the time to.
    private func forget(_ tab: Int) {
        agents.forget(tab)
        Task {
            try? await Task.sleep(for: .seconds(10))
            running[tab]?.abandon()
            running[tab] = nil
        }
    }

    /// - Parameter id: nil for a profile that's only being tried out.
    private func start(_ profile: Profile, _ id: String?, _ prompt: String) -> any RunSession {
        LaunchScript.sweep()
        let tab = bar.tab
        if profile.opensElsewhere {
            running[tab] = nil
            return OpenSession(profile, prompt: prompt) { [bar] message in
                Task { @MainActor in bar.giveBack(prompt, because: message) }
            }
        }
        let folder = URL(filePath: (profile.cwd as NSString).expandingTildeInPath).standardizedFileURL.path
        warn(about: folder, in: tab)
        if profile.protocol == .acp {
            let run = agents.run(profile, id, in: tab, prompt) { [bar] in bar.rename($0) }
            running[tab] = (run.session, run.abandon, folder)
            return run.session
        }
        let session = StdoutSession(profile, prompt: prompt)
        running[tab] = (session, session.abandon, folder)
        return session
    }

    /// Two agents at work in one folder may get in each other's way. In the
    /// home folder they're most likely only answering questions.
    private func warn(about folder: String, in tab: Int) {
        guard folder != URL.homeDirectory.standardizedFileURL.path,
              running.contains(where: { $0.key != tab && $0.value.folder == folder && bar.isRunning($0.key) }) else { return }
        let name = (folder as NSString).abbreviatingWithTildeInPath
        // Once the run has begun, which takes away what was said before.
        Task { [bar] in bar.mention("另一個 agent 也在 \(name) 工作，可能會改到相同的檔案。", in: tab) }
    }

    /// What an empty prompt says, from the profile's script if it has one.
    private func offerPlaceholder() {
        // An answer for an earlier showing would be out of date.
        placeholding.forEach { $0.cancel() }
        placeholding = []
        let id = profileID, tab = bar.tab
        let profile = try? model.profiles.load(id)
        let usual = profile.map { agents.goesOn(tab, id, $0) } == true ? "繼續對話…" : "想做什麼？"
        guard let profile, profile.hasPlaceholder else { return bar.setPlaceholder(usual) }
        // Most scripts answer at once; showing the usual text first would
        // only make it flicker.
        bar.setPlaceholder("")
        let waiting = Task { [bar] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { bar.setPlaceholder(usual) }
        }
        let variables = agents.variables(tab, id, profile)
        let asking = Task { [bar] in
            let text = await PlaceholderScript.run(profile, variables: variables)
            guard !Task.isCancelled else { return }
            waiting.cancel()
            bar.setPlaceholder(text ?? usual)
        }
        placeholding = [waiting, asking]
    }

    private func use(_ shortcut: Shortcut, _ phase: ShortcutCenter.Phase) {
        switch (shortcut.action, phase) {
        case (.open, .pressed) where bar.isShown:
            // Holding the same keys to talk starts with a press too. Give it
            // the chance before closing the bar.
            let mayBeHeld = model.settings.shortcuts.contains { $0.keys == shortcut.keys && $0.hold == true }
            let close = DispatchWorkItem { [bar] in bar.hide() }
            closing = close
            DispatchQueue.main.asyncAfter(deadline: .now() + (mayBeHeld ? model.shortcutCenter.holdDelay + 0.03 : 0), execute: close)
        case (.open, .pressed), (.open, .holdBegan):
            open(shortcut.profile)
        case (.talk, .pressed):
            if bar.isListening { return bar.setListening(false) }
            fallthrough
        case (.talk, .holdBegan):
            closing?.cancel()
            // Talking into an open bar goes on with what it's there for.
            if bar.isShown { bar.show() } else { open(shortcut.profile) }
            bar.setListening(true)
        case (.talk, .holdEnded):
            bar.setListening(false)
        case (.open, .holdEnded):
            break
        }
    }

    /// - Parameter profile: nil for the default one, or for whichever the bar
    ///   was closed on while there's still a ball to go back from.
    private func open(_ profile: String?) {
        if profile == nil, bar.isBall { bar.show() } else { bar.open(profile ?? model.settings.defaultProfile) }
    }

    private func tryOut(_ profile: Profile) {
        bar.show()
        bar.run("用一句話介紹你自己。") { [weak self] in
            guard let self else { throw CancellationError() }
            return self.start(profile, nil, $0)
        }
    }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "ear", accessibilityDescription: "Hark")
        let menu = NSMenu()
        menu.addItem(withTitle: "打開 Hark", action: #selector(openBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "結束 Hark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func openBar() {
        open(nil)
    }

    @objc private func openSettings() { settingsWindow.show() }
}
