import AppKit
import RunCore

/// Runs the bar: shows it, sends prompts, and follows the run behind it.
public final class BarController: NSObject, NSWindowDelegate {
    /// Start working on a prompt. Throwing shows the error and keeps the text.
    public var onSubmit: (String) throws -> any RunSession = { _ in throw CancellationError() }
    /// A prompt was sent from the bar, whether or not it could be started.
    public var onSent: (String) -> Void = { _ in }
    /// Prompts to go back to with ↑, oldest first; asked at every press.
    public var history: () -> [String] = { [] }
    /// A command is being typed. Answer with `setCommands`, right away or
    /// whenever there is something newer.
    public var onWantCommands: () -> Void = {}
    /// One of a command's choices was picked: the command's name, and the
    /// choice's id. What's returned is shown as the conversation's last reply.
    public var onChoose: (String, String) -> [RunEvent] = { _, _ in [] }
    /// The bar was opened, or what a prompt goes on with changed while it is.
    /// Say what an empty prompt says with `setPlaceholder`, right away or
    /// whenever it's known.
    public var onWantPlaceholder: () -> Void = {}
    /// Whose conversation a prompt from the bar belongs to, and whether it
    /// would go on with an earlier one. The last reply stays for as long as
    /// it does.
    public var conversation: () -> (id: String, goesOn: Bool)? = { nil }
    /// Start or stop recording. After stopping, `dictationEnded` must follow
    /// once the last words are in.
    public var onListen: (Bool) -> Void = { _ in }
    /// Something needs attention while the bar is hidden.
    public var onHiddenEvent: (HiddenEvent) -> Void = { _ in }
    /// The demo turns this off, so it never takes keys from whoever is typing.
    public var takesFocus = true
    /// Where the bar opens; asked at every showing.
    public var position: () -> BarPosition = { .center }
    /// How tall the bar may get, if the screen has room; asked at every showing.
    public var maxHeight: () -> CGFloat = { BarPosition.defaultMaxHeight }
    /// Demo builds measure frames through this.
    public var onFrame: ((CFTimeInterval, CFTimeInterval) -> Void)? {
        get { view.loop.onFrame }
        set { view.loop.onFrame = newValue }
    }

    public enum HiddenEvent {
        case finished(prompt: String, reply: String)
        case failed(prompt: String, message: String)
        case permission(prompt: String, title: String)
    }

    private enum Phase { case idle, running, done }

    private let panel: BarPanel
    private let view: BarView
    private let completion: CommandCompletion
    private var phase = Phase.idle
    private var session: (any RunSession)?
    private var following: Task<Void, Never>?
    private var questions: [PermissionRequest] = []
    /// What the ball says while the agent works.
    private var work = LatestWork()
    /// Keeps the ball from saying the next thing too soon.
    private var glance: Task<Void, Never>?
    private var sent = ""
    /// The conversation the reply on show belongs to.
    private var owner: String?
    /// The last reply in each conversation, to bring back after the bar was
    /// used for another one.
    private var replies: [String: [RunEvent]] = [:]
    /// The last run failed or was stopped, so its prompt is still wanted.
    private var keepsPrompt = false
    private var isStopping = false
    /// The agent takes what it's told while it works.
    private var isSteerable = false
    private var canSteer: Bool { phase == .running && isSteerable && !isStopping }
    /// What it was told during this run, and whether it took it.
    private var steers: [(text: String, isTaken: Bool)] = []
    /// The last one on its way, so that they arrive in order.
    private var steering: Task<Void, Never>?
    /// Texts that didn't get anywhere, to put back into the prompt as soon as
    /// that doesn't get in the way of writing.
    private var returned: [String] = []
    private var usualPlaceholder: String
    private var questionShown = Date.distantPast
    /// Answers this soon after a question appeared were meant for something
    /// else: nobody reads that fast.
    var readingTime: TimeInterval = 0.4
    /// A result that came in while hidden; keep it for the next showing.
    private var unseen = false
    public private(set) var isShown = false
    /// Not shown, but still there as a ball, because an
    /// agent is at work or has something to say.
    public private(set) var isBall = false
    /// Tests turn this off, so nothing comes up on the screen.
    var appears = true
    public var isRunning: Bool { phase == .running }
    private enum Dictation { case off, listening, settling }
    private var dictation = Dictation.off
    /// Recording, but nobody is on the other end yet.
    private var connecting = false
    /// The place in `history` being looked at, what it put in the prompt, and
    /// what was there before.
    private var recalled: (index: Int, shown: String, draft: String)?
    /// Enter was pressed while words were still on their way.
    private var submitAfterDictation = false
    public var isListening: Bool { dictation == .listening }

    public override init() {
        view = BarView(frame: .zero)
        usualPlaceholder = view.prompt.placeholder
        completion = CommandCompletion(view.prompt, view.commandMenu)
        panel = BarPanel(size: NSSize(width: BarView.width + 2 * BarView.margin, height: 600 + 2 * BarView.margin))
        super.init()
        panel.contentView = view
        panel.delegate = self
        panel.onKeyEquivalent = { [weak self] in self?.keyEquivalent($0) ?? false }
        view.prompt.onSubmit = { [weak self] in self?.submit() }
        view.prompt.onCancel = { [weak self] in self?.hide() }
        view.prompt.onEdit = { [weak self] in self?.edited() }
        view.prompt.onOlder = { [weak self] in self?.recall(older: true) ?? false }
        view.prompt.onNewer = { [weak self] in self?.recall(older: false) ?? false }
        view.prompt.onKey = { [weak self] in self?.completion.handle($0) ?? false }
        view.prompt.onSelect = { [weak self] in self?.completion.update() }
        completion.onWant = { [weak self] in self?.onWantCommands() }
        completion.onSubmit = { [weak self] in self?.submit() }
        completion.onChoose = { [weak self] in self?.choose($0, $1) }
        completion.onChange = { [weak self] in self?.view.retarget() }
        completion.history = { [weak self] in self?.history() ?? [] }
        completion.isAllowed = { [weak self] in self.map { $0.phase != .running && $0.dictation == .off } ?? false }
        view.send.onPress = { [weak self] in self?.sendPressed() }
        view.mic.onPress = { [weak self] in
            guard let self else { return }
            self.setListening(!self.isListening)
        }
        view.ball.onPress = { [weak self] in self?.show() }
        view.permission.onAnswer = { [weak self] in self?.answer($0, $1) }
        refresh()
        // Lay out and render once now, so the first showing is as quick as
        // the rest.
        place()
        view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
    }

    // MARK: Showing

    public func toggle() { isShown ? hide() : show() }

    public func show() {
        if !unseen { turnToConversation() }
        unseen = false
        panel.takesKeys = true
        onWantPlaceholder()
        if isBall {
            completion.ask()
            grow()
        } else if !isShown {
            isShown = true
            completion.ask()
            view.setBall(false, animated: false)
            place()
            view.snap()
            if !panel.isVisible { panel.alphaValue = 0 }
            view.animateScale(shown: true)
            fade(to: 1, Motion.showFade)
        }
        // First, so that the text is there for the very first key.
        view.prompt.focus()
        guard appears else { return }
        guard takesFocus else { panel.orderFrontRegardless(); return }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Close the bar, or leave a ball if an agent is still at work.
    public func hide() {
        guard isShown else { return }
        isShown = false
        setListening(false)
        if phase == .running, !isStopping {
            isBall = true
            panel.giveUpKeys()
            if questions.isEmpty { view.ball.show(.working, work.text, isStep: work.isStep) }
            view.setBall(true)
            return
        }
        leave()
    }

    private func leave() {
        isBall = false
        view.animateScale(shown: false)
        fade(to: 0, Motion.hideFade) { [weak self] in
            guard let self, !self.isShown, !self.isBall else { return }
            self.panel.orderOut(nil)
            self.view.setBall(false, animated: false)
            self.view.loop.stop()
        }
    }

    /// From the ball back to the bar.
    private func grow() {
        isBall = false
        isShown = true
        // The screen it was on may be gone.
        if panel.isVisible, panel.screen == nil { place() }
        view.setBall(false)
    }

    private func fade(to alpha: CGFloat, _ duration: TimeInterval, then: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { then?() } })
    }

    /// On the screen with the pointer.
    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let position = position()
        let (frame, maxHeight) = position.place(in: screen.visibleFrame, tallest: self.maxHeight())
        panel.setFrame(frame, display: false)
        view.growsUp = position.growsUp
        view.side = position.side
        view.maxHeight = maxHeight
    }

    public func windowDidResignKey(_ notification: Notification) { hide() }

    public func windowDidChangeOcclusionState(_ notification: Notification) {
        view.isSeen = panel.occlusionState.contains(.visible)
    }

    // MARK: Keys

    private func keyEquivalent(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case "." where phase == .running:
            stop()
            return true
        case "\r" where view.footer == .permission:
            // Held down, it would go on to answer the next question.
            if !event.isARepeat, let request = questions.first, let option = view.permission.primary { answer(request.id, option.id) }
            return true
        default:
            return false
        }
    }

    // MARK: Sending

    private var trimmed: String { view.prompt.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func sendPressed() { view.send.isRunning ? stop() : submit() }

    public func submit() {
        guard phase != .running || canSteer else { return }
        if dictation != .off {
            submitAfterDictation = true
            setListening(false)
            return
        }
        recalled = nil
        if phase == .running { return steer() }
        if !trimmed.isEmpty { onSent(trimmed) }
        send(onSubmit, in: conversation()?.id)
    }

    static let waitingForAgent = "已送出，agent 做到下一步就會看到。"

    /// Tell the agent at work what's in the prompt.
    private func steer() {
        let text = trimmed
        guard !text.isEmpty, let session else { return }
        // Commands are for the start of a turn, and Hark's own would reach the
        // agent as mere words. A path may still come first.
        let first = text.prefix { !$0.isWhitespace }
        if first.hasPrefix("/"), !first.dropFirst().contains("/") {
            return fail("工作進行中不能使用指令。請等這一輪結束，或先停止。")
        }
        onSent(text)
        steers.append((text, false))
        view.prompt.string = ""
        if view.footer == .notice { view.showFooter(nil) }
        refresh()
        steering = Task { [steering] in
            await steering?.value
            await session.steer(text)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.canSteer, self.steers.contains(where: { !$0.isTaken }), self.view.footer == nil else { return }
            self.showStatus(Self.waitingForAgent)
        }
    }

    private func steerSettled(_ text: String, taken: Bool) {
        guard let i = steers.firstIndex(where: { $0.text == text && !$0.isTaken }) else { return }
        if taken { steers[i].isTaken = true } else { steers.remove(at: i) }
        if view.notice.message == Self.waitingForAgent, steers.allSatisfy(\.isTaken) { showStatus(nil) }
    }

    /// Run a prompt in some other way than `onSubmit`, this once.
    public func run(_ prompt: String, _ start: (String) throws -> any RunSession) {
        guard phase != .running, dictation == .off else { return }
        view.prompt.string = prompt
        send(start)
    }

    private func send(_ start: (String) throws -> any RunSession, in conversation: String? = nil) {
        guard !trimmed.isEmpty else { return }
        let text = trimmed
        owner = conversation
        if let owner { replies[owner] = nil }
        questions = []
        view.showFooter(nil)
        view.resetReply()
        do {
            let session = try start(text)
            sent = text
            self.session = session
            phase = .running
            keepsPrompt = false
            isStopping = false
            isSteerable = false
            steers = []
            steering = nil
            work = LatestWork()
            view.ball.show(.working)
            refresh()
            following = Task { [weak self] in
                var last: RunEvent?
                for await event in session.events {
                    self?.handle(event)
                    last = event
                }
                if case .finished? = last { return }
                if case .failed? = last { return }
                // The source went away without saying how it ended.
                self?.handle(.finished)
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    public func stop() {
        guard phase == .running, let session else { return }
        isStopping = true
        submitAfterDictation = false
        setListening(false)
        refresh()
        Task { await session.cancel() }
    }

    private func handle(_ event: RunEvent) {
        guard phase == .running else { return }
        work.add(event)
        sayWork()
        defer {
            // Hidden, it's asked at the next showing.
            if phase != .running, isShown { onWantPlaceholder() }
        }
        switch event {
        case .text, .rewriteLine, .activity:
            view.transcript.add(event)
            if let owner { replies[owner, default: []].append(event) }
        case .permission(let request):
            questions.append(request)
            showQuestion()
            if !isShown, !isBall { onHiddenEvent(.permission(prompt: sent, title: request.title)) }
        case .permissionWithdrawn(let id):
            questions.removeAll { $0.id == id }
            showQuestion()
        case .steerable:
            // Make room for what's to be said next.
            isSteerable = true
            if trimmed == sent { view.prompt.string = "" }
            refresh()
        case .steered(let text):
            steerSettled(text, taken: true)
            view.transcript.add(event)
            if let owner { replies[owner, default: []].append(event) }
        case .steerRefused(let text, let message):
            steerSettled(text, taken: false)
            returned.append(text)
            refresh()
            fail(message)
        case .finished:
            let isUndone = isStopping && !view.transcript.hasReply
            if isUndone, isSteerable {
                returned += [sent] + steers.map(\.text)
            } else {
                returnSteers()
            }
            ended()
            if isUndone {
                // Stopped before anything came of it: back to editing.
                phase = .idle
                if !view.transcript.isEmpty {
                    view.resetReply()
                    if let owner { replies[owner] = nil }
                }
                if isBall { leave() }
            } else if view.transcript.isEmpty {
                // Handed over to a terminal, or nothing to say.
                clearRun()
                if isBall {
                    leave()
                } else if trimmed.isEmpty, dictation == .off {
                    hide()
                }
            } else if isBall {
                unseen = true
                let reply = MarkdownStyle.summary(view.transcript.lastReply)
                view.ball.show(.done, reply)
                announce(reply)
            } else if isShown {
                // Anything else is what comes next, and typing on mustn't
                // replace it.
                if trimmed == sent { view.prompt.selectAll() }
                announce(view.transcript.plainText)
            } else {
                unseen = true
                onHiddenEvent(.finished(prompt: sent, reply: view.transcript.plainText))
            }
        case .failed(let message):
            returnSteers()
            if isSteerable, returned.isEmpty, trimmed.isEmpty, dictation == .off { returned = [sent] }
            ended()
            keepsPrompt = true
            fail(message)
            view.ball.show(.failed, message)
            if isBall { announce(message) }
            if !isShown { unseen = true }
            if !isShown, !isBall {
                onHiddenEvent(.failed(prompt: sent, message: message))
            }
        }
    }

    /// Have the ball say what the agent is doing by now.
    private func sayWork() {
        guard isBall, phase == .running, questions.isEmpty, glance == nil else { return }
        let text = work.text
        guard text != view.ball.text else { return }
        view.ball.show(.working, text, isStep: work.isStep)
        glance = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.glance))
            self?.glance = nil
            self?.sayWork()
        }
    }

    /// The run is over, and the agent never took these.
    private func returnSteers() { returned += steers.filter { !$0.isTaken }.map(\.text) }

    /// Before whatever is being written by now.
    private func putReturnedBack() {
        guard !returned.isEmpty, phase != .running || canSteer, dictation == .off, !view.prompt.isComposing else { return }
        let texts = returned + (trimmed.isEmpty ? [] : [view.prompt.string])
        returned = []
        view.prompt.string = texts.joined(separator: "\n")
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func ended() {
        phase = .done
        session = nil
        questions = []
        view.transcript.settle()
        view.showFooter(nil)
        refresh()
    }

    private func fail(_ message: String) {
        // Never in place of a question: it would still be waiting, unseen.
        guard questions.isEmpty else { return }
        view.notice.show(message, isError: true)
        view.showFooter(.notice)
    }

    /// Get ready for a new prompt. The last reply stays, or comes back, if
    /// the prompt would go on from it.
    private func turnToConversation() {
        guard phase != .running else { return }
        let next = conversation()
        if let next, !next.goesOn { replies[next.id] = nil }
        let reply = next.flatMap { replies[$0.id] }
        if phase == .done {
            if reply != nil, owner == next?.id {
                putPromptAway()
                view.showFooter(nil)
                return refresh()
            }
            clearRun()
        }
        guard let next, let reply else { return }
        owner = next.id
        phase = .done
        view.restoreReply(reply)
        refresh()
    }

    private func putPromptAway() {
        if !keepsPrompt, trimmed == sent { view.prompt.string = "" }
        keepsPrompt = false
        // The same words typed again are a new prompt.
        sent = ""
    }

    /// Back to a bar without a reply, and without the prompt that led to it.
    /// Anything else in there is something the user still wants.
    private func clearRun() {
        putPromptAway()
        phase = .idle
        view.showFooter(nil)
        view.resetReply()
        refresh()
    }

    /// What an empty prompt says.
    public func setPlaceholder(_ text: String) {
        usualPlaceholder = text
        showPlaceholder()
    }

    private func showPlaceholder() { view.prompt.placeholder = canSteer ? "補充或更正…" : usualPlaceholder }

    // MARK: History

    /// Put an older or newer prompt in place of this one. Past the newest is
    /// whatever was being written.
    private func recall(older: Bool) -> Bool {
        guard phase != .running, dictation == .off else { return false }
        let prompts = history(), current = view.prompt.string
        // Once edited, a recalled prompt is a new one.
        let place = recalled?.shown == current ? recalled : nil
        let draft = place?.draft ?? current
        var index = min(place?.index ?? prompts.count, prompts.count)
        if older {
            // After a reply, the last prompt is still there; go past it.
            repeat { index -= 1 } while index >= 0 && prompts[index] == current
            guard index >= 0 else { return false }
        } else {
            guard place != nil else { return false }
            index += 1
        }
        let shown = index < prompts.count ? prompts[index] : draft
        view.prompt.string = shown
        recalled = index < prompts.count ? (index, shown, draft) : nil
        edited()
        return true
    }

    // MARK: Commands

    /// The commands of whoever gets the prompt.
    public func setCommands(_ commands: [Command]) { completion.commands = commands }

    /// Nothing runs for it, so the bar is ready for a prompt right away.
    private func choose(_ command: String, _ choice: String) {
        guard phase != .running, dictation == .off else { return }
        let reply = onChoose(command, choice)
        recalled = nil
        view.prompt.string = ""
        clearRun()
        if let id = conversation()?.id { replies[id] = reply.isEmpty ? nil : reply }
        turnToConversation()
        onWantPlaceholder()
    }

    // MARK: Permission

    private func showQuestion() {
        view.ball.show(
            questions.isEmpty ? .working : .waiting,
            questions.first.map { [$0.title, $0.detail ?? ""].joined(separator: "\n") } ?? work.text,
            isStep: work.isStep
        )
        if let first = questions.first {
            if view.permission.request?.id != first.id || view.footer != .permission {
                view.permission.show(first)
                questionShown = .now
            }
            view.showFooter(.permission)
        } else {
            view.showFooter(nil)
        }
    }

    private func answer(_ request: PermissionRequest.ID, _ option: PermissionOption.ID) {
        guard let session, questions.first?.id == request, Date.now.timeIntervalSince(questionShown) >= readingTime else { return }
        questions.removeFirst()
        Task { await session.respond(to: request, with: option) }
        showQuestion()
    }

    // MARK: Dictation

    public func setListening(_ on: Bool) {
        if on {
            guard dictation != .listening, phase != .running || canSteer else { return }
            // Still waiting for the last words of the one before: keep what
            // there is and go on after it.
            if dictation == .settling { view.prompt.endDictation() }
            // Speaking after a reply starts a new prompt, as typing does.
            turnToConversation()
            if view.footer == .notice { view.showFooter(nil) }
            dictation = .listening
            connecting = false
            submitAfterDictation = false
            view.prompt.beginDictation()
        } else {
            guard dictation == .listening else { return }
            dictation = .settling
        }
        refresh()
        onListen(on)
    }

    public func setLevel(_ level: Float) { view.mic.setLevel(CGFloat(level)) }

    /// Whether the speech service is still being reached. What's said
    /// meanwhile is kept, so the bar goes on listening.
    public func setConnecting(_ on: Bool) {
        guard dictation != .off else { return }
        connecting = on
        refresh()
    }

    public func setDictation(finalized: String, volatile: String) {
        guard dictation != .off else { return }
        view.prompt.updateDictation(finalized: finalized, volatile: volatile)
        refresh()
    }

    /// The last words are in, or it failed.
    public func dictationEnded(_ error: String? = nil) {
        guard dictation != .off else { return }
        dictation = .off
        view.prompt.endDictation()
        refresh()
        if let error {
            fail(error)
        } else if submitAfterDictation {
            submit()
        }
        submitAfterDictation = false
    }

    /// Show an error that isn't about a run, such as a missing microphone.
    public func showError(_ message: String) { fail(message) }

    /// A prompt that seemed to be on its way didn't make it after all. Bring
    /// it back, unless the bar is being used for something else by now.
    public func giveBack(_ prompt: String, because message: String) {
        guard phase != .running, dictation == .off, trimmed.isEmpty else { return }
        clearRun()
        view.prompt.string = prompt
        refresh()
        show()
        fail(message)
    }

    /// Say what's being waited for; nil takes it away again.
    public func showStatus(_ message: String?) {
        guard questions.isEmpty else { return }
        if let message {
            view.notice.show(message, isError: false)
            view.showFooter(.notice)
        } else if view.footer == .notice, !view.notice.isError {
            view.showFooter(nil)
        }
    }

    private func edited() {
        // Typing takes over from dictation: what was heard so far stays, and
        // nothing more is put in.
        if dictation != .off {
            let wasListening = isListening
            dictation = .off
            submitAfterDictation = false
            view.prompt.endDictation()
            if wasListening { onListen(false) }
        }
        if view.footer == .notice { view.showFooter(nil) }
        refresh()
    }

    private func refresh() {
        putReturnedBack()
        showPlaceholder()
        let isLocked = phase == .running && !canSteer
        // With something to say, the button says it; ⌘. still stops.
        view.send.isRunning = phase == .running && (isLocked || trimmed.isEmpty)
        view.send.isEnabled = phase == .running || !trimmed.isEmpty
        view.mic.isEnabled = !isLocked && dictation != .settling
        view.mic.isListening = dictation == .listening
        view.mic.isConnecting = dictation == .listening && connecting
        view.mic.isSettling = dictation == .settling
        view.prompt.isEditable = !isLocked
        completion.update()
    }

    // MARK: For the demo build

    public var frame: NSRect { panel.frame }
    public var question: PermissionRequest? { questions.first }
    public func allow() { if let q = questions.first, let o = view.permission.primary { answer(q.id, o.id) } }
    public var contents: String { [view.transcript.plainText, view.footer == .notice ? view.notice.message : ""].joined(separator: "\n") }
    public var ballText: String { view.ball.text }
    public func hover(_ on: Bool) { view.ball.hover(on) }
    public func press(_ key: Selector) { view.prompt.press(key) }
    public func type(_ s: String) {
        view.prompt.type(s)
        refresh()
    }
}
