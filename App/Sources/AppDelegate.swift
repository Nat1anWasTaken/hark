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
    private lazy var notifier = Notifier { [bar] in bar.show() }
    private let agents = Agents()
    private var statusItem: NSStatusItem?
    /// The run whose processes are ours to stop when Hark quits.
    private var running: (session: any RunSession, abandon: () -> Void)?
    /// From the shortcut that opened the bar; nil is the default.
    private var profile: String?
    private var profileID: String { profile ?? model.settings.defaultProfile }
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
        if let mode = ProcessInfo.processInfo.environment["HARK_DEMO"], mode != "real" {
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
            return self.agents.goBack(to: choice, self.profileID, profile)
        }
        model.onHistoryCleared = { [agents] in agents.forgetPast() }
        bar.conversation = { [weak self] in
            guard let self else { return nil }
            let id = self.profileID
            let profile = try? self.model.profiles.load(id)
            return (id, profile.map { self.agents.goesOn(id, $0) } ?? false)
        }
        bar.onWantPlaceholder = { [weak self] in self?.offerPlaceholder() }
        bar.onSent = { [model] in model.history.add($0) }
        bar.history = { [model] in model.history.prompts }
        bar.onListen = { [weak self] in self?.dictation.set($0) }
        bar.onHiddenEvent = { [weak self] in self?.notifier.post($0) }
        model.tryOut = { [weak self] in self?.tryOut($0) }
        #if DEMO
        if ProcessInfo.processInfo.environment["HARK_DEMO"] == "real" {
            demo = Demo(real: bar)
            return
        }
        #endif
        model.shortcutCenter.onTrigger = { [weak self] in self?.use($0, $1) }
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
        guard let running else { return .terminateNow }
        // Even when it's over: something may still have a moment left to stop.
        guard bar.isRunning else { running.abandon(); return .terminateNow }
        Task {
            await running.session.cancel()
            try? await Task.sleep(for: .milliseconds(400))
            running.abandon()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// - Parameter id: nil for a profile that's only being tried out.
    private func start(_ profile: Profile, _ id: String?, _ prompt: String) -> any RunSession {
        LaunchScript.sweep()
        if profile.opensElsewhere {
            running = nil
            return OpenSession(profile, prompt: prompt) { [bar] message in
                Task { @MainActor in bar.giveBack(prompt, because: message) }
            }
        }
        if profile.protocol == .acp {
            let run = agents.run(profile, id, prompt)
            running = run
            return run.session
        }
        let session = StdoutSession(profile, prompt: prompt)
        running = (session, session.abandon)
        return session
    }

    /// What an empty prompt says, from the profile's script if it has one.
    private func offerPlaceholder() {
        // An answer for an earlier showing would be out of date.
        placeholding.forEach { $0.cancel() }
        placeholding = []
        let id = profileID
        let profile = try? model.profiles.load(id)
        let usual = profile.map { agents.goesOn(id, $0) } == true ? "繼續對話…" : "想做什麼？"
        guard let profile, profile.hasPlaceholder else { return bar.setPlaceholder(usual) }
        // Most scripts answer at once; showing the usual text first would
        // only make it flicker.
        bar.setPlaceholder("")
        let waiting = Task { [bar] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { bar.setPlaceholder(usual) }
        }
        let variables = agents.variables(id, profile)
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
            profile = shortcut.profile
            bar.show()
        case (.talk, .pressed):
            if bar.isListening { return bar.setListening(false) }
            fallthrough
        case (.talk, .holdBegan):
            closing?.cancel()
            // Talking into an open bar goes on with what it's there for.
            if !bar.isShown { profile = shortcut.profile }
            bar.show()
            bar.setListening(true)
        case (.talk, .holdEnded):
            bar.setListening(false)
        case (.open, .holdEnded):
            break
        }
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
        profile = nil
        bar.show()
    }

    @objc private func openSettings() { settingsWindow.show() }
}
