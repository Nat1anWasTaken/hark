import AppKit
import RunCore

/// Runs the bar: shows it, sends prompts, and follows the runs behind it. The
/// bar is about one conversation at a time, its current tab; the others go on
/// by themselves. Closed, all of them share the ball.
///
/// Whatever is asked of the app here is about the current tab.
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
    /// choice's id. What's returned is shown as the conversation so far; if
    /// there's more to come, `restore` takes its place.
    public var onChoose: (String, String) -> [RunEvent] = { _, _ in [] }
    /// The bar was opened, or what a prompt goes on with changed while it is.
    /// Say what an empty prompt says with `setPlaceholder`, right away or
    /// whenever it's known.
    public var onWantPlaceholder: () -> Void = {}
    /// Whether a prompt from that tab would go on with what was said before.
    /// The last reply stays for as long as it does.
    public var goesOn: (Int) -> Bool = { _ in false }
    /// The current tab is to begin a conversation of its own, whatever its
    /// owner's last one was.
    public var onFresh: (Int) -> Void = { _ in }
    /// That tab is gone and won't come back.
    public var onForget: (Int) -> Void = { _ in }
    /// Start or stop recording. After stopping, `dictationEnded` must follow
    /// once the last words are in.
    public var onListen: (Bool) -> Void = { _ in }
    /// Something needs attention while the bar is hidden.
    public var onHiddenEvent: (HiddenEvent, _ tab: Int) -> Void = { _, _ in }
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

    private let panel: BarPanel
    private let view: BarView
    private let completion: CommandCompletion
    /// In the order they were opened, so that each keeps its number. There's
    /// always at least one.
    private var tabs: [Tab]
    private var current: Tab
    /// Closed by hand, to bring back: the last one last, and where it was.
    private var closed: [(tab: Tab, index: Int)] = []
    private static let mostClosed = 10
    private var uses = 0
    /// Keeps the ball from saying the next thing too soon.
    private var glance: Task<Void, Never>?
    /// For when what the ball says now has been there for long enough.
    private var turningOver: Task<Void, Never>?
    /// The tab the ball has news of or a question from; nil while it only says
    /// what's going on, as that's no reason to go anywhere but back.
    private var spokenFor: Int?
    /// ⌘ is being held.
    private var hinting: Task<Void, Never>?
    private var usualPlaceholder: String
    private var questionShown = Date.distantPast
    /// The tab the question on show is from; agents number theirs alike.
    private var asker: Int?
    /// Answers this soon after a question appeared were meant for something
    /// else: nobody reads that fast.
    var readingTime: TimeInterval = 0.4
    public private(set) var isShown = false
    /// Not shown, but still there as a ball, because an
    /// agent is at work or has something to say.
    public private(set) var isBall = false
    /// Only a dot so far: a key is down that may open the bar.
    private var isExpected = false
    /// On its way out, but still to be seen.
    private var isLeaving = false
    /// Tells the latest fade from those it took over from.
    private var fades = 0
    /// Tests turn this off, so nothing comes up on the screen.
    var appears = true
    public var isRunning: Bool { current.phase == .running }
    public func isRunning(_ tab: Int) -> Bool { (tabs + closed.map(\.tab)).contains { $0.id == tab && $0.phase == .running } }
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
        current = Tab(nil, transcript: view.transcript)
        tabs = [current]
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
        completion.isAllowed = { [weak self] in self.map { $0.current.phase != .running && $0.dictation == .off } ?? false }
        view.send.onPress = { [weak self] in self?.sendPressed() }
        view.mic.onPress = { [weak self] in
            guard let self else { return }
            self.setListening(!self.isListening)
        }
        view.ball.onPress = { [weak self] in self?.show(tab: self?.spokenFor) }
        view.ball.onPick = { [weak self] in self?.show(tab: $0) }
        view.ball.onList = { [weak self] in self?.rows ?? [] }
        view.strip.onPick = { [weak self] id in self?.tabs.first { $0.id == id }.map { self?.activate($0) } }
        view.strip.onClose = { [weak self] id in self?.tabs.first { $0.id == id }.map { self?.close($0) } }
        panel.onFlags = { [weak self] in self?.flagsChanged($0) }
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

    /// Back to the current tab.
    public func show() { show(tab: nil) }

    /// - Parameter id: the tab to show; the current one if it's gone.
    public func show(tab id: Int?) {
        if !isShown {
            // An empty tab that was opened and left is nothing to go back to.
            let isLeft = current.isBlank && trimmed.isEmpty
            clearExpired()
            if id == nil, isLeft, let last = tabs.filter({ !$0.isBlank }).max(by: { $0.used < $1.used }) { activate(last) }
        }
        if let tab = tabs.first(where: { $0.id == id }) { activate(tab) }
        appear()
    }

    /// Go to the conversation with that owner that was used last, or begin one.
    public func open(_ owner: String) {
        if !isShown { clearExpired() }
        // What's written in the current one isn't in its draft yet.
        func used(_ tab: Tab) -> Int { tab.isBlank && (tab !== current || trimmed.isEmpty) ? 0 : tab.used }
        let theirs = tabs.filter { $0.owner == owner }.max { used($0) < used($1) }
        if let theirs {
            activate(theirs)
        } else if current.phase == .idle {
            // Nothing was sent from it, so what's written there comes along.
            current.owner = owner
        } else {
            add(Tab(owner))
        }
        appear()
    }

    private func appear() {
        if !isShown { tidy() }
        if !current.unseen { turnToConversation() }
        current.unseen = false
        glance?.cancel()
        glance = nil
        turningOver?.cancel()
        turningOver = nil
        panel.takesKeys = true
        onWantPlaceholder()
        showTabs(animated: isShown)
        if isBall {
            completion.ask()
            grow()
        } else if !isShown {
            isShown = true
            completion.ask()
            if isLeaving || isExpected, panel.isVisible, panel.screen != nil {
                // From the dot it's one movement to the size it needs by now.
                if isExpected { view.snap() }
                // Back from where it got to.
                if view.isBall { view.setBall(false) } else { view.unfold(fresh: false) }
            } else {
                view.setBall(false, animated: false)
                place()
                view.snap()
                // There from the first frame: fading in would hide the start.
                panel.alphaValue = Motion.reduced ? 0 : 1
                if appears { view.unfold(fresh: true) }
            }
            isLeaving = false
            isExpected = false
            fade(to: 1, Motion.plainFade)
        }
        // First, so that the text is there for the very first key.
        view.prompt.focus()
        guard appears else { return }
        guard takesFocus else { panel.orderFrontRegardless(); return }
        panel.makeKeyAndOrderFront(nil)
    }

    /// A key went down that may be about to open the bar, or turned out not
    /// to. Shows a dot meanwhile, which leaves the keyboard where it is.
    public func expect(_ on: Bool) {
        guard on != isExpected, !on || (!isShown && !isBall && appears && !Motion.reduced) else { return }
        isExpected = on
        guard on else {
            isLeaving = true
            view.hideDot()
            return vanish(after: Motion.undot, Motion.undot / 2)
        }
        panel.takesKeys = false
        if isLeaving, panel.isVisible, panel.screen != nil, !view.isBall {
            view.showDot(fresh: false)
        } else {
            view.setBall(false, animated: false)
            place()
            view.snap()
            view.showDot(fresh: true)
        }
        isLeaving = false
        fade(to: 1, 0)
        panel.orderFrontRegardless()
    }

    /// Something is still going on, or was never seen.
    private var needsBall: Bool { tabs.contains { $0.isWorking || $0.unseen } }

    /// Close the bar, or leave a ball if there's an agent still at work.
    public func hide() {
        guard isShown else { return }
        isShown = false
        flagsChanged([])
        setListening(false)
        if needsBall {
            isBall = true
            panel.giveUpKeys()
            tell()
            view.setBall(true)
            return
        }
        leave()
    }

    private func leave() {
        isBall = false
        isLeaving = true
        // What's typed from here on is for the app in front.
        panel.giveUpKeys()
        turningOver?.cancel()
        turningOver = nil
        let folds = !view.isBall && !Motion.reduced
        view.fold()
        vanish(after: folds ? Motion.folding : 0, folds ? Motion.foldFade : Motion.plainFade)
    }

    private func vanish(after delay: TimeInterval, _ duration: TimeInterval) {
        fade(to: 0, duration, after: delay) { [weak self] in
            guard let self, self.isLeaving else { return }
            self.isLeaving = false
            self.panel.orderOut(nil)
            self.view.left()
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

    private func fade(to alpha: CGFloat, _ duration: TimeInterval, after delay: TimeInterval = 0, then: (@MainActor () -> Void)? = nil) {
        fades += 1
        let this = fades
        guard delay > 0 else { return fade(this, to: alpha, duration, then) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if let self, self.fades == this { self.fade(this, to: alpha, duration, then) }
        }
    }

    private func fade(_ this: Int, to alpha: CGFloat, _ duration: TimeInterval, _ then: (@MainActor () -> Void)?) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if self?.fades == this { then?() } }
        })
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
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // By their place, as some layouts need ⇧ for digits.
        if flags.subtracting(.shift) == .control, event.keyCode == 48 {
            step(flags.contains(.shift) ? -1 : 1)
            return true
        }
        if flags == .command, let digit = Self.digits[event.keyCode] {
            pick(digit)
            return true
        }
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (flags, key) {
        case (.command, "."?) where current.phase == .running:
            stop()
        case (.command, "\r"?) where view.footer == .permission:
            // Held down, it would go on to answer the next question.
            if !event.isARepeat, let request = current.questions.first, let option = view.permission.primary { answer(request.id, option.id) }
        // Held down, these would open or close one after the other.
        case (.command, "t"?):
            if !event.isARepeat { newTab() }
        case (.command, "w"?):
            if !event.isARepeat { closeTab() }
        case ([.command, .shift], "t"?):
            if !event.isARepeat { reopenTab() }
        default:
            return false
        }
        return true
    }

    private static let digits: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    /// Holding ⌘ alone shows which number leads where.
    private func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        hinting?.cancel()
        hinting = nil
        guard flags.intersection([.command, .shift, .option, .control]) == .command, isShown, tabs.count > 1 else {
            view.strip.showsNumbers = false
            return
        }
        hinting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.hint))
            if !Task.isCancelled { self?.view.strip.showsNumbers = true }
        }
    }

    // MARK: Tabs

    /// The current tab, and who a prompt from it goes to.
    public var tab: Int { current.id }
    public var owner: String? { current.owner }
    public func owner(of tab: Int) -> String? { (tabs + closed.map(\.tab)).first { $0.id == tab }?.owner }
    public func isOpen(_ tab: Int) -> Bool { tabs.contains { $0.id == tab } }

    /// Call the current conversation something else; nil until the next prompt.
    public func rename(_ title: String?) { rename(current, title) }

    /// Call a tab's conversation what its agent calls it.
    public func rename(tab id: Int, _ title: String) {
        guard let tab = (tabs + closed.map(\.tab)).first(where: { $0.id == id }) else { return }
        rename(tab, title)
        // It's the conversation's, whatever comes of this prompt.
        tab.earlierTitle = tab.title
    }

    private func rename(_ tab: Tab, _ title: String?) {
        tab.title = title.flatMap(Tab.title)
        showPlaceholder()
        changed()
    }

    /// Begin another conversation with the same owner; the others go on.
    public func newTab() {
        guard isShown else { return }
        if current.isBlank, dictation == .off, trimmed.isEmpty {
            // Already an empty one, but it might go on with an earlier one.
            onFresh(current.id)
            onWantPlaceholder()
            return
        }
        let tab = Tab(current.owner)
        add(tab)
        onFresh(tab.id)
        onWantPlaceholder()
    }

    private func add(_ tab: Tab) {
        tabs.append(tab)
        activate(tab)
    }

    /// The nth tab, or the last one for 9, however many there are.
    public func pick(_ number: Int) {
        guard tabs.count > 1 else { return }
        if number == 9 { return activate(tabs[tabs.count - 1]) }
        if tabs.indices.contains(number - 1) { activate(tabs[number - 1]) }
    }

    /// The next tab, or the one before, going round at the ends.
    public func step(_ by: Int) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0 === current }) else { return }
        activate(tabs[(i + by + tabs.count) % tabs.count], forward: by > 0)
    }

    /// Show another tab. What's being written stays with the one it's for.
    private func activate(_ next: Tab, forward: Bool? = nil) {
        guard next !== current else { return }
        finishDictation()
        view.prompt.endComposing()
        let old = current
        old.draft = view.prompt.string
        old.selection = view.prompt.selection
        let isRight = (tabs.firstIndex { $0 === next } ?? 0) > (tabs.firstIndex { $0 === old } ?? 0)
        current = next
        uses += 1
        next.used = uses
        recalled = nil
        view.show(next.transcript, forward: forward ?? isRight, animated: isShown)
        view.prompt.swap(to: next.draft, next.selection)
        // From here on it's what is in the prompt.
        next.draft = ""
        // Answered meanwhile, so what's typed is what comes next.
        if next.unseen, next.phase == .done, !next.keepsPrompt, trimmed == next.sent { view.prompt.selectAll() }
        showFooter()
        if isShown {
            next.unseen = false
            onWantPlaceholder()
        }
        completion.ask()
        refresh()
        showTabs()
    }

    /// Close the current tab. An agent at work is only stopped if that's
    /// asked for twice.
    public func closeTab() {
        guard isShown else { return }
        close(current)
    }

    private static let askToClose = "還在進行中，再按一次 ⌘W 停止並關閉。"

    private func close(_ tab: Tab) {
        if tab.isWorking, tab.closeAsked == nil {
            activate(tab)
            let asked = Date.now
            tab.closeAsked = asked
            showFooter()
            Task { [weak self, weak tab] in
                try? await Task.sleep(for: .seconds(Motion.confirm))
                guard let self, let tab, tab.closeAsked == asked else { return }
                tab.closeAsked = nil
                if tab === self.current { self.showFooter() }
            }
            return
        }
        if tab === current {
            finishDictation(sends: false)
            view.prompt.endComposing()
            tab.draft = view.prompt.string
            tab.selection = view.prompt.selection
        }
        giveUp(tab)
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        let isLast = tabs.count == 1
        if isLast {
            let next = Tab(tab.owner)
            tabs.append(next)
            onFresh(next.id)
        }
        // The one to the right takes its place, as in browsers.
        if tab === current { activate(tabs[i + 1 < tabs.count ? i + 1 : i - 1], forward: i + 1 < tabs.count) }
        tabs.remove(at: i)
        if tab.isBlank { onForget(tab.id) } else { closed.append((tab, i)) }
        if closed.count > Self.mostClosed {
            let old = closed.removeFirst().tab
            view.drop(old.transcript)
            onForget(old.id)
        }
        showTabs()
        if isLast { hide() }
    }

    /// Stop what goes on in a tab, without waiting for how it ends.
    private func giveUp(_ tab: Tab) {
        guard tab.phase == .running else { return }
        if let session = tab.session { Task { await session.cancel() } }
        tab.run += 1
        tab.phase = tab.transcript.hasReply ? .done : .idle
        tab.session = nil
        tab.questions = []
        tab.notice = nil
        tab.closeAsked = nil
        tab.isStopping = false
        if tab.phase == .idle {
            // Nothing came of it, so it's still wanted.
            if tab.draft.trimmingCharacters(in: .whitespacesAndNewlines) != tab.sent { tab.returned.insert(tab.sent, at: 0) }
            tab.transcript.reset()
        } else {
            tab.transcript.settle()
        }
    }

    /// Bring back the tab that was closed last, where it was.
    public func reopenTab() {
        guard isShown, let (tab, index) = closed.popLast() else { return }
        let blank = current
        tabs.insert(tab, at: min(index, tabs.count))
        activate(tab)
        if blank.isBlank { remove(blank) }
    }

    /// Take a tab away that nobody needs any more.
    private func remove(_ tab: Tab) {
        guard tab !== current, tabs.contains(where: { $0 === tab }) else { return }
        tabs.removeAll { $0 === tab }
        view.drop(tab.transcript)
        onForget(tab.id)
        showTabs()
    }

    /// Conversations that were read and won't go on make room.
    private func clearExpired() {
        for tab in tabs where tab.phase == .done && !tab.unseen && (tab.isTrial || !goesOn(tab.id)) { clear(tab) }
    }

    /// Only while the bar is closed, so that no number changes under anyone's
    /// fingers.
    private func tidy() {
        for tab in tabs where tab !== current && tab.isBlank { remove(tab) }
    }

    private func showTabs(animated: Bool = true) {
        view.showTabs(tabs.map { TabLook(id: $0.id, title: $0.name, state: $0.state) }, selected: current.id, animated: animated && isShown)
    }

    /// Something about a tab changed that others can see.
    private func changed() {
        if isShown { if tabs.count > 1 { showTabs() } } else { tell() }
    }

    // MARK: The ball

    private var rows: [BallList.Row] {
        tabs.filter { !$0.isBlank }.map { tab in
            let detail: String = switch tab.state {
            case .waiting: tab.questions.first?.title ?? ""
            case .working: tab.work.text
            case .failed: tab.notice?.message ?? ""
            case .done, .idle: tab.summary
            }
            return .init(id: tab.id, title: tab.name, detail: detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? "", state: tab.state)
        }
    }

    /// Have the ball say what matters most by now: a question, then what went
    /// wrong or is done, then what's going on.
    private func tell() {
        guard isBall else { return }
        let working = tabs.filter { $0.isWorking && $0.questions.isEmpty }
        let ball = view.ball, isOnly = tabs.count == 1
        // Asked for every bit of text that comes in.
        if glance != nil, ball.state == .working, ball.workers == working.count, !tabs.contains(where: { !$0.questions.isEmpty }) { return }
        ball.hasList = tabs.count { !$0.isBlank } > 1
        let unseen = tabs.filter(\.unseen)
        let mark: Ball.Mark? = unseen.isEmpty ? nil : unseen.contains(where: \.hasFailed) ? .failed : .done
        func say(_ state: Ball.State, _ tab: Tab, _ text: String, mark: Ball.Mark? = nil) {
            spokenFor = tab.id
            ball.show(state, isOnly ? text : tab.name.prefix(40) + "\n" + text, workers: working.count, mark: mark)
        }

        if let tab = tabs.first(where: { !$0.questions.isEmpty }), let question = tab.questions.first {
            return say(.waiting, tab, [question.title, question.detail ?? ""].joined(separator: "\n"), mark: mark)
        }
        // While others work, each only gets its moment.
        let news = working.isEmpty ? unseen : unseen.filter { Date.now.timeIntervalSince($0.ended) < Motion.card }
        if !news.isEmpty {
            let failed = news.filter(\.hasFailed)
            let (state, some, word): (Ball.State, [Tab], String) = failed.isEmpty ? (.done, news, "完成") : (.failed, failed, "失敗")
            if some.count > 1 {
                spokenFor = some.last?.id
                ball.show(state, "\(some.count) 個\(word)", workers: working.count)
            } else {
                say(state, some[0], failed.isEmpty ? some[0].summary : some[0].notice?.message ?? "")
            }
            if !working.isEmpty, turningOver == nil, let next = news.map(\.ended).min() {
                let left = Motion.card - Date.now.timeIntervalSince(next)
                turningOver = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, left) + 0.05))
                    guard !Task.isCancelled else { return }
                    self?.turningOver = nil
                    self?.tell()
                }
            }
            return
        }
        let only = working.count == 1 ? working[0] : nil
        spokenFor = nil
        let text = only?.work.text ?? (working.isEmpty ? "" : "\(working.count) 個進行中")
        guard text != ball.text || ball.state != .working || ball.workers != working.count || ball.mark != mark else { return }
        ball.show(.working, text, isStep: only?.work.isStep ?? false, workers: working.count, mark: mark)
        glance?.cancel()
        glance = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.glance))
            guard !Task.isCancelled else { return }
            self?.glance = nil
            self?.tell()
        }
    }

    /// There may be nothing left to say.
    private func settleBall() { needsBall ? tell() : leave() }

    // MARK: Sending

    private var trimmed: String { view.prompt.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func sendPressed() { view.send.isRunning ? stop() : submit() }

    public func submit() {
        guard current.phase != .running || current.canSteer else { return }
        if dictation != .off {
            submitAfterDictation = true
            setListening(false)
            return
        }
        recalled = nil
        if current.phase == .running { return steer() }
        if !trimmed.isEmpty { onSent(trimmed) }
        send(onSubmit)
    }

    static let waitingForAgent = "已送出，agent 做到下一步就會看到。"

    /// Tell the agent at work what's in the prompt.
    private func steer() {
        let text = trimmed, tab = current
        guard !text.isEmpty, let session = tab.session else { return }
        // Commands are for the start of a turn, and Hark's own would reach the
        // agent as mere words. A path may still come first.
        let first = text.prefix { !$0.isWhitespace }
        if first.hasPrefix("/"), !first.dropFirst().contains("/") {
            return fail("工作進行中不能使用指令。請等這一輪結束，或先停止。")
        }
        onSent(text)
        tab.steers.append((text, false))
        view.prompt.string = ""
        dismissNotice()
        refresh()
        tab.steering = Task { [steering = tab.steering] in
            await steering?.value
            await session.steer(text)
        }
        Task { [weak self, weak tab] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, let tab, tab.canSteer, tab.steers.contains(where: { !$0.isTaken }), tab.questions.isEmpty, tab.notice == nil else { return }
            self.showNotice(Self.waitingForAgent, isError: false, in: tab)
        }
    }

    private func steerSettled(_ text: String, taken: Bool, in tab: Tab) {
        guard let i = tab.steers.firstIndex(where: { $0.text == text && !$0.isTaken }) else { return }
        if taken { tab.steers[i].isTaken = true } else { tab.steers.remove(at: i) }
        if tab.notice?.message == Self.waitingForAgent, tab.steers.allSatisfy(\.isTaken) {
            tab.notice = nil
            if tab === current { showFooter() }
        }
    }

    /// Run a prompt in some other way than `onSubmit`, this once.
    public func run(_ prompt: String, _ start: (String) throws -> any RunSession) {
        guard dictation == .off else { return }
        if current.phase == .running { add(Tab(nil)) }
        view.prompt.string = prompt
        send(start, isTrial: true)
    }

    private func send(_ start: (String) throws -> any RunSession, isTrial: Bool = false) {
        guard !trimmed.isEmpty else { return }
        let text = trimmed, tab = current
        tab.isTrial = isTrial
        tab.questions = []
        tab.notice = nil
        tab.unseen = false
        showFooter()
        view.resetReply()
        // Before it starts, as the app may know a better one.
        tab.earlierTitle = tab.title
        if tab.title == nil || isTrial || !goesOn(tab.id) { tab.title = Tab.title(of: text) }
        do {
            let session = try start(text)
            tab.sent = text
            tab.session = session
            tab.phase = .running
            tab.keepsPrompt = false
            tab.isStopping = false
            tab.isSteerable = false
            tab.hasFailed = false
            tab.steers = []
            tab.steering = nil
            tab.work = LatestWork()
            tab.summary = ""
            tab.run += 1
            let run = tab.run
            uses += 1
            tab.used = uses
            refresh()
            showTabs()
            Task { [weak self] in
                var last: RunEvent?
                for await event in session.events {
                    self?.handle(event, in: tab, run)
                    last = event
                }
                if case .finished? = last { return }
                if case .failed? = last { return }
                // The source went away without saying how it ended.
                self?.handle(.finished, in: tab, run)
            }
        } catch {
            tab.title = tab.earlierTitle
            fail(error.localizedDescription, in: tab)
        }
    }

    public func stop() {
        let tab = current
        guard tab.phase == .running, let session = tab.session else { return }
        tab.isStopping = true
        submitAfterDictation = false
        setListening(false)
        refresh()
        Task { await session.cancel() }
    }

    /// What's in the prompt of a tab, whether or not it's on show.
    private func prompt(of tab: Tab) -> String { tab === current ? view.prompt.string : tab.draft }
    private func trimmed(_ tab: Tab) -> String { prompt(of: tab).trimmingCharacters(in: .whitespacesAndNewlines) }
    private func setPrompt(_ text: String, of tab: Tab) {
        if tab === current { view.prompt.string = text } else { (tab.draft, tab.selection) = (text, NSRange(location: text.utf16.count, length: 0)) }
    }
    private func isWriting(in tab: Tab) -> Bool { !trimmed(tab).isEmpty || tab === current && dictation != .off }

    private func handle(_ event: RunEvent, in tab: Tab, _ run: Int) {
        // It may have been closed meanwhile.
        guard tab.run == run, tab.phase == .running else { return }
        let isCurrent = tab === current, isVisible = isCurrent && isShown
        tab.work.add(event)
        defer {
            // Hidden, it's asked at the next showing.
            if tab.phase != .running, isVisible, isShown { onWantPlaceholder() }
            changed()
        }
        switch event {
        case .text, .rewriteLine, .activity:
            tab.transcript.add(event)
        case .permission(let request):
            tab.questions.append(request)
            if isCurrent { showFooter() }
            if !isShown, !isBall { onHiddenEvent(.permission(prompt: tab.sent, title: request.title), tab.id) }
            if isShown, !isCurrent { announce("\(tab.name)，\(TabState.waiting.name)") }
        case .permissionWithdrawn(let id):
            tab.questions.removeAll { $0.id == id }
            if isCurrent { showFooter() }
        case .steerable:
            // Make room for what's to be said next.
            tab.isSteerable = true
            if trimmed(tab) == tab.sent { setPrompt("", of: tab) }
            if isCurrent { refresh() }
        case .steered(let text):
            steerSettled(text, taken: true, in: tab)
            tab.transcript.add(event)
        case .steerRefused(let text, let message):
            steerSettled(text, taken: false, in: tab)
            tab.returned.append(text)
            if isCurrent { refresh() }
            fail(message, in: tab)
        case .finished:
            let isUndone = tab.isStopping && !tab.transcript.hasReply
            if isUndone, tab.isSteerable {
                tab.returned += [tab.sent] + tab.steers.map(\.text)
            } else {
                returnSteers(of: tab)
            }
            tab.summary = MarkdownStyle.summary(tab.transcript.lastReply)
            ended(tab)
            if isUndone {
                // Stopped before anything came of it: back to editing.
                tab.phase = .idle
                tab.title = tab.earlierTitle
                if !tab.transcript.isEmpty { resetReply(of: tab) }
                if isBall { settleBall() }
            } else if tab.transcript.isEmpty {
                // Handed over to a terminal, or nothing to say.
                clear(tab)
                if isBall {
                    settleBall()
                } else if isVisible {
                    if !isWriting(in: tab) { hide() }
                } else if tab.isBlank {
                    remove(tab)
                }
            } else if isVisible {
                // Anything else is what comes next, and typing on mustn't
                // replace it.
                if trimmed == tab.sent { view.prompt.selectAll() }
                announce(tab.transcript.plainText)
            } else {
                tab.unseen = true
                if isBall {
                    announce(tab.summary)
                } else if isShown {
                    announce("\(tab.name)，\(TabState.done.name)")
                } else {
                    onHiddenEvent(.finished(prompt: tab.sent, reply: tab.transcript.plainText), tab.id)
                }
            }
        case .failed(let message):
            returnSteers(of: tab)
            if tab.isSteerable, tab.returned.isEmpty, !isWriting(in: tab) { tab.returned = [tab.sent] }
            ended(tab)
            tab.keepsPrompt = true
            tab.hasFailed = true
            fail(message, in: tab)
            if !isVisible { tab.unseen = true }
            if isBall {
                announce(message)
            } else if isShown, !isCurrent {
                announce("\(tab.name)，\(TabState.failed.name)")
            } else if !isShown {
                onHiddenEvent(.failed(prompt: tab.sent, message: message), tab.id)
            }
        }
    }

    /// The run is over, and the agent never took these.
    private func returnSteers(of tab: Tab) { tab.returned += tab.steers.filter { !$0.isTaken }.map(\.text) }

    /// Before whatever is being written by now.
    private func putReturnedBack() {
        let tab = current
        guard !tab.returned.isEmpty, tab.phase != .running || tab.canSteer, dictation == .off, !view.prompt.isComposing else { return }
        let texts = tab.returned + (trimmed.isEmpty ? [] : [view.prompt.string])
        tab.returned = []
        view.prompt.string = texts.joined(separator: "\n")
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private func ended(_ tab: Tab) {
        tab.phase = .done
        tab.session = nil
        tab.questions = []
        tab.notice = nil
        tab.closeAsked = nil
        tab.ended = .now
        tab.transcript.settle()
        guard tab === current else { return }
        showFooter()
        refresh()
    }

    // MARK: Under the reply

    /// What the current tab has there: a question before anything else, as the
    /// agent waits for it.
    private func showFooter() {
        let tab = current
        if tab.closeAsked != nil {
            // Only for a moment, so the question comes back by itself.
            view.notice.show(Self.askToClose, isError: false)
            view.showFooter(.notice)
        } else if let first = tab.questions.first {
            if view.permission.request?.id != first.id || view.footer != .permission || asker != tab.id {
                view.permission.show(first)
                questionShown = .now
                asker = tab.id
            }
            view.showFooter(.permission)
        } else if let notice = tab.notice {
            view.notice.show(notice.message, isError: notice.isError)
            view.showFooter(.notice)
        } else {
            view.showFooter(nil)
        }
    }

    private func showNotice(_ message: String, isError: Bool, in tab: Tab) {
        tab.notice = (message, isError)
        if tab === current { showFooter() }
    }

    private func dismissNotice() {
        guard current.notice != nil || current.closeAsked != nil else { return }
        current.notice = nil
        current.closeAsked = nil
        showFooter()
    }

    private func fail(_ message: String, in tab: Tab? = nil) {
        let tab = tab ?? current
        // Never in place of a question: it would still be waiting, unseen.
        guard tab.questions.isEmpty else { return }
        showNotice(message, isError: true, in: tab)
    }

    /// Get ready for a new prompt. The last reply stays if the prompt would go
    /// on from it.
    private func turnToConversation() {
        let tab = current
        guard tab.phase == .done else { return }
        guard !tab.isTrial, !tab.transcript.isEmpty, goesOn(tab.id) else { return clear(tab) }
        putPromptAway(of: tab)
        tab.notice = nil
        showFooter()
        refresh()
    }

    private func putPromptAway(of tab: Tab) {
        if !tab.keepsPrompt, trimmed(tab) == tab.sent { setPrompt("", of: tab) }
        tab.keepsPrompt = false
        // The same words typed again are a new prompt.
        tab.sent = ""
    }

    private func resetReply(of tab: Tab) { tab === current ? view.resetReply() : tab.transcript.reset() }

    /// Back to a tab without a reply, and without the prompt that led to it.
    /// Anything else in there is something the user still wants.
    private func clear(_ tab: Tab) {
        putPromptAway(of: tab)
        tab.phase = .idle
        tab.notice = nil
        tab.isTrial = false
        tab.title = nil
        resetReply(of: tab)
        guard tab === current else { return }
        showFooter()
        refresh()
    }

    /// What an empty prompt says.
    public func setPlaceholder(_ text: String) {
        usualPlaceholder = text
        showPlaceholder()
    }

    private func showPlaceholder() {
        view.prompt.placeholder = !current.canSteer ? usualPlaceholder
            : tabs.count > 1 ? "補充或更正「\(current.name.prefix(16))」…" : "補充或更正…"
    }

    // MARK: History

    /// Put an older or newer prompt in place of this one. Past the newest is
    /// whatever was being written.
    private func recall(older: Bool) -> Bool {
        guard current.phase != .running, dictation == .off else { return false }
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
        guard current.phase != .running, dictation == .off else { return }
        recalled = nil
        view.prompt.string = ""
        clear(current)
        let reply = onChoose(command, choice)
        if !reply.isEmpty {
            current.phase = .done
            view.restoreReply(reply)
            current.summary = MarkdownStyle.summary(current.transcript.lastReply)
        }
        turnToConversation()
        refresh()
        showTabs()
        onWantPlaceholder()
    }

    /// Show more of the conversation a tab went back to, unless something was
    /// sent there since.
    public func restore(_ events: [RunEvent], in id: Int) {
        guard let tab = (tabs + closed.map(\.tab)).first(where: { $0.id == id }), tab.phase == .done, !tab.isTrial, !events.isEmpty else { return }
        if tab === current { view.restoreReply(events) } else { tab.transcript.restore(events) }
        tab.summary = MarkdownStyle.summary(tab.transcript.lastReply)
        changed()
    }

    // MARK: Permission

    private func answer(_ request: PermissionRequest.ID, _ option: PermissionOption.ID) {
        let tab = current
        guard let session = tab.session, tab.questions.first?.id == request, Date.now.timeIntervalSince(questionShown) >= readingTime else { return }
        tab.questions.removeFirst()
        Task { await session.respond(to: request, with: option) }
        showFooter()
        changed()
    }

    // MARK: Dictation

    public func setListening(_ on: Bool) {
        if on {
            guard dictation != .listening, current.phase != .running || current.canSteer else { return }
            // Still waiting for the last words of the one before: keep what
            // there is and go on after it.
            if dictation == .settling { view.prompt.endDictation() }
            // Speaking after a reply starts a new prompt, as typing does.
            turnToConversation()
            dismissNotice()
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
    /// - Parameter heard: what was actually said, if the text shown was
    ///   changed from it.
    public func dictationEnded(_ error: String? = nil, heard: String? = nil) {
        guard dictation != .off else { return }
        dictation = .off
        view.prompt.endDictation(heard: heard)
        refresh()
        if let error {
            fail(error)
        } else if submitAfterDictation {
            submit()
        }
        submitAfterDictation = false
    }

    /// Going elsewhere: what was heard so far stays, and is sent if that was
    /// already asked for.
    private func finishDictation(sends: Bool = true) {
        guard dictation != .off else { return }
        let wasListening = isListening, submits = submitAfterDictation && sends
        dictation = .off
        submitAfterDictation = false
        view.prompt.endDictation()
        if wasListening { onListen(false) }
        if submits { submit() }
    }

    /// Show an error that isn't about a run, such as a missing microphone.
    public func showError(_ message: String) { fail(message) }

    /// A prompt that seemed to be on its way didn't make it after all. Bring
    /// it back, unless the bar is being used for something else by now.
    public func giveBack(_ prompt: String, because message: String) {
        guard current.phase != .running, dictation == .off, trimmed.isEmpty else { return }
        clear(current)
        view.prompt.string = prompt
        refresh()
        show()
        fail(message)
    }

    /// Say what's being waited for; nil takes it away again.
    public func showStatus(_ message: String?) {
        guard current.questions.isEmpty else { return }
        if let message {
            showNotice(message, isError: false, in: current)
        } else if current.notice?.isError == false {
            current.notice = nil
            showFooter()
        }
    }

    /// Say something worth knowing in passing.
    public func mention(_ message: String, in tab: Int) {
        guard let tab = tabs.first(where: { $0.id == tab }), tab.questions.isEmpty, tab.notice == nil else { return }
        showNotice(message, isError: false, in: tab)
        Task { [weak self, weak tab] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, let tab, tab.notice?.message == message else { return }
            tab.notice = nil
            if tab === self.current { self.showFooter() }
        }
    }

    private func edited() {
        // Typing takes over from dictation: what was heard so far stays, and
        // nothing more is put in.
        finishDictation(sends: false)
        dismissNotice()
        refresh()
    }

    private func refresh() {
        putReturnedBack()
        showPlaceholder()
        let isLocked = current.phase == .running && !current.canSteer
        // With something to say, the button says it; ⌘. still stops.
        view.send.isRunning = current.phase == .running && (isLocked || trimmed.isEmpty)
        view.send.isEnabled = current.phase == .running || !trimmed.isEmpty
        view.mic.isEnabled = !isLocked && dictation != .settling
        view.mic.isListening = dictation == .listening
        view.mic.isConnecting = dictation == .listening && connecting
        view.mic.isSettling = dictation == .settling
        view.prompt.isEditable = !isLocked
        completion.update()
    }

    // MARK: For the demo build

    public var frame: NSRect { panel.frame }
    public var question: PermissionRequest? { current.questions.first }
    public func allow() { if let q = current.questions.first, let o = view.permission.primary { answer(q.id, o.id) } }
    public var contents: String { [view.transcript.plainText, view.footer == .notice ? view.notice.message : ""].joined(separator: "\n") }
    public var ballText: String { view.ball.text }
    public func hover(_ on: Bool) { view.ball.hover(on) }
    public func list(_ on: Bool) { on ? view.ball.openList() : view.ball.closeList() }
    public var names: [String] { tabs.map(\.name) }
    public var states: [String] { tabs.map(\.state.name) }
    public func hint(_ on: Bool) { view.strip.showsNumbers = on }
    public func press(_ key: Selector) { view.prompt.press(key) }
    public func type(_ s: String) {
        view.prompt.type(s)
        refresh()
    }
}
