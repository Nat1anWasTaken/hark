import AppKit
import BarUI
import Launch
import RunACP
import RunCore

/// What the ACP profiles' agents can do, and the conversations with them.
final class Agents {
    private var memory = AgentMemory()
    /// Those being asked for their commands right now.
    private var asking: [String: ACPSession] = [:]
    /// Asking didn't work, so not again at every slash.
    private var askedInVain: [String: Date] = [:]

    /// The conversation in each tab. Two tabs never share one: the agent would
    /// be running twice in the same session.
    private struct Thread {
        var owner: String
        /// Another agent wouldn't know the session.
        var profile: Profile
        var session: String?
        var date = Date.now
        /// It was picked, so no other will do.
        var isPicked = false
        /// Counts what was sent, to tell late notes from newer ones.
        var turn = 0
    }
    private var threads: [Int: Thread] = [:]
    /// The agent has a title for the conversation in a tab.
    var onTitle: (Int, String) -> Void = { _, _ in }
    /// Whether a tab is there for the user, and not only kept to be reopened.
    var isOpen: (Int) -> Bool = { _ in true }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    // MARK: Conversations

    /// What Hark does itself, because agents leave it to whoever runs them.
    private static let startOver = ["new", "clear"].map {
        Command(name: $0, description: "開始新對話，後面可以直接接第一句話", origin: "Hark")
    }

    /// Also Hark's own, in place of the agent's: only Hark knows which
    /// sessions were its.
    private func resume(_ id: String, _ profile: Profile) -> Command {
        let time = RelativeDateTimeFormatter()
        time.locale = Locale(identifier: "zh_Hant_TW")
        let choices = memory.past(of: id, profile, except: inUse).map {
            Command.Choice(id: $0.id, title: $0.title, detail: time.localizedString(for: min($0.date, .now), relativeTo: .now))
        }
        return Command(name: "resume", description: "回到之前的對話", hint: choices.isEmpty ? nil : "搜尋對話", origin: "Hark", choices: choices)
    }

    /// Go on with an earlier conversation.
    /// - Returns: what to show of it, and what it's called.
    func goBack(to session: String, in tab: Int, _ id: String, _ profile: Profile) -> (events: [RunEvent], title: String?) {
        guard let (past, reply) = memory.goBack(to: session, of: id, profile, except: inUse) else { return ([.text("找不到這個對話。")], nil) }
        // A closed tab may still have it; reopened, that one begins anew.
        for (other, thread) in threads where thread.session == session { threads[other]?.session = nil }
        threads[tab] = Thread(owner: id, profile: profile, session: session, isPicked: true, turn: (threads[tab]?.turn ?? 0) + 1)
        return ([.text(reply ?? "已回到「\(past.title)」。")], past.title)
    }

    private var inUse: Set<String> { Set(threads.filter { isOpen($0.key) }.values.compactMap(\.session)) }

    /// The session a prompt from that tab would go on with.
    private func session(_ tab: Int, _ id: String, _ profile: Profile) -> String? {
        guard Self.keepsSessions(profile) else { return nil }
        if let t = threads[tab], t.owner == id, t.profile.run == profile.run, t.profile.cwd == profile.cwd, t.profile.shell == profile.shell {
            return t.session.flatMap { AgentMemory.goesOn(since: t.date, profile) ? $0 : nil }
        }
        // A tab that's new goes on with the last conversation, unless that's
        // in another one, or was closed by hand.
        let last = memory.current(of: id, profile).flatMap { last in threads.values.contains { $0.session == last.id } ? nil : last }
        threads[tab] = Thread(owner: id, profile: profile, session: last?.id, date: last?.date ?? .now, isPicked: last != nil && memory.isPicked(id, profile))
        return last?.id
    }

    /// Begin anew in that tab.
    func startOver(_ tab: Int, _ id: String, _ profile: Profile) {
        threads[tab] = Thread(owner: id, profile: profile, turn: (threads[tab]?.turn ?? 0) + 1)
    }

    /// The tab is gone.
    func forget(_ tab: Int) { threads[tab] = nil }

    /// The history was cleared.
    func forgetPast() { memory.forgetPast() }

    /// What comes after the command, if the prompt is that command.
    private static func rest(of prompt: String, after name: String) -> String? {
        guard prompt.hasPrefix("/" + name) else { return nil }
        let rest = prompt.dropFirst(name.count + 1)
        return rest.first?.isWhitespace ?? true ? rest.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    private static func say(_ text: String) -> (session: any RunSession, abandon: () -> Void) {
        (ScriptedSession([.emit(.text(text)), .emit(.finished)]), {})
    }

    private static func keepsSessions(_ profile: Profile) -> Bool { profile.protocol == .acp && profile.sessionTimeout ?? 0 > 0 }

    /// Whether a prompt sent now goes on with an earlier conversation.
    func goesOn(_ tab: Int, _ id: String, _ profile: Profile) -> Bool { session(tab, id, profile) != nil }

    /// What a profile's placeholder script is told. Everything is always there,
    /// empty if there's nothing to say, so scripts may use `set -u`.
    func variables(_ tab: Int, _ id: String, _ profile: Profile) -> [String: String] {
        let last: (past: AgentMemory.Past, goesOn: Bool)? = if let current = session(tab, id, profile) {
            (memory.past(current, of: id, profile) ?? .init(id: current, title: "", date: threads[tab]?.date ?? .now), true)
        } else {
            memory.last(of: id, profile).map { ($0.past, false) }
        }
        return [
            "HARK_PROFILE": id,
            "HARK_PROFILE_NAME": profile.name,
            "HARK_RESUMING": last?.goesOn == true ? "1" : "",
            "HARK_CONVERSATION_ID": last?.past.id ?? "",
            "HARK_CONVERSATION_TITLE": last?.past.title ?? "",
            // Seconds since 1970, to compare with `date +%s`.
            "HARK_CONVERSATION_DATE": last.map { String(Int($0.past.date.timeIntervalSince1970)) } ?? "",
        ]
    }

    /// A session for the prompt, in the conversation it belongs to.
    /// - Parameter id: nil for a profile that's only being tried out.
    /// - Parameter rename: called if the prompt itself begins a conversation.
    func run(
        _ profile: Profile, _ id: String?, in tab: Int, _ prompt: String, rename: (String?) -> Void
    ) -> (session: any RunSession, abandon: () -> Void) {
        guard let id else {
            let session = ACPSession(profile, prompt: prompt, clientVersion: Self.version)
            return (session, session.abandon)
        }
        var prompt = prompt
        let earlier = session(tab, id, profile)
        if Self.keepsSessions(profile) {
            if let rest = Self.startOver.lazy.compactMap({ Self.rest(of: prompt, after: $0.name) }).first {
                if let earlier { memory.forgetSession(of: id, earlier) }
                startOver(tab, id, profile)
                rename(rest)
                if rest.isEmpty { return Self.say("已開始新對話。") }
                prompt = rest
            } else if Self.rest(of: prompt, after: "resume") != nil {
                // Picking one doesn't get here, only sending it as it is.
                return Self.say(memory.past(of: id, profile, except: inUse).isEmpty ? "沒有其他對話可以回去。" : "請輸入 /resume 和空格，再從清單中選擇對話。")
            }
        }
        threads[tab]?.turn += 1
        let turn = threads[tab]?.turn
        let session = ACPSession(
            profile, prompt: prompt, resuming: session(tab, id, profile), insisting: threads[tab]?.isPicked ?? false, clientVersion: Self.version
        ) { [weak self, prompt] note in
            Task { @MainActor in
                guard let self else { return }
                self.memory.add(note, about: id, profile, prompt: prompt)
                guard self.threads[tab]?.turn == turn else { return }
                self.add(note, to: tab)
            }
        }
        return (session, session.abandon)
    }

    private func add(_ note: AgentNote, to tab: Int) {
        switch note {
        case .session(let session):
            threads[tab]?.session = session
            threads[tab]?.date = .now
            threads[tab]?.isPicked = false
        case .lost(let session):
            if threads[tab]?.session == session { threads[tab]?.session = nil }
        case .title(let title, let session):
            if threads[tab]?.session == session, let title, title.contains(where: { !$0.isWhitespace }) { onTitle(tab, title) }
        case .commands, .reply:
            break
        }
    }

    // MARK: Commands

    /// Give the bar the commands there are, and newer ones once they're in.
    /// - Parameter isCurrent: whether the bar still wants this profile's.
    func offer(_ id: String, _ profile: Profile, to bar: BarController, while isCurrent: @escaping @MainActor @Sendable () -> Bool) {
        bar.setCommands(commands(id, profile))
        guard profile.protocol == .acp, asking[id] == nil, memory.needsCommands(of: id, profile),
              askedInVain[id].map({ Date.now.timeIntervalSince($0) > 60 }) ?? true else { return }
        let session = ACPSession(profile, prompt: nil, clientVersion: Self.version) { [weak self] note in
            Task { @MainActor in
                guard let self else { return }
                self.memory.add(note, about: id, profile)
                if isCurrent() { bar.setCommands(self.commands(id, profile)) }
            }
        }
        asking[id] = session
        askedInVain[id] = .now
        Task {
            // Not every agent has commands, or says so.
            let limit = Task { try await Task.sleep(for: .seconds(20)); await session.cancel() }
            for await _ in session.events {}
            limit.cancel()
            asking[id] = nil
        }
    }

    private func commands(_ id: String, _ profile: Profile) -> [Command] {
        guard profile.protocol == .acp else { return [] }
        let theirs = memory.commands(of: id, profile) ?? []
        guard Self.keepsSessions(profile) else { return theirs }
        let ours = Self.startOver + [resume(id, profile)]
        return ours + theirs.filter { c in !ours.contains { $0.name == c.name } }
    }

    /// Hark is quitting.
    func abandon() { asking.values.forEach { $0.abandon() } }
}
