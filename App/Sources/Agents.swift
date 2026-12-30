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
        let choices = memory.past(of: id, profile).map {
            Command.Choice(id: $0.id, title: $0.title, detail: time.localizedString(for: min($0.date, .now), relativeTo: .now))
        }
        return Command(name: "resume", description: "回到之前的對話", hint: choices.isEmpty ? nil : "搜尋對話", origin: "Hark", choices: choices)
    }

    /// Go on with an earlier conversation.
    /// - Returns: what to show of it.
    func goBack(to session: String, _ id: String, _ profile: Profile) -> [RunEvent] {
        guard let (past, reply) = memory.goBack(to: session, of: id, profile) else { return [.text("找不到這個對話。")] }
        return [.text(reply ?? "已回到「\(past.title)」。")]
    }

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
    func goesOn(_ id: String, _ profile: Profile) -> Bool { memory.session(of: id, profile) != nil }

    /// What a profile's placeholder script is told. Everything is always there,
    /// empty if there's nothing to say, so scripts may use `set -u`.
    func variables(_ id: String, _ profile: Profile) -> [String: String] {
        let last = memory.last(of: id, profile)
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
    func run(_ profile: Profile, _ id: String?, _ prompt: String) -> (session: any RunSession, abandon: () -> Void) {
        guard let id else {
            let session = ACPSession(profile, prompt: prompt, clientVersion: Self.version)
            return (session, session.abandon)
        }
        var prompt = prompt
        if Self.keepsSessions(profile) {
            if let rest = Self.startOver.lazy.compactMap({ Self.rest(of: prompt, after: $0.name) }).first {
                memory.forgetSession(of: id)
                if rest.isEmpty { return Self.say("已開始新對話。") }
                prompt = rest
            } else if Self.rest(of: prompt, after: "resume") != nil {
                // Picking one doesn't get here, only sending it as it is.
                return Self.say(memory.past(of: id, profile).isEmpty ? "沒有其他對話可以回去。" : "請輸入 /resume 和空格，再從清單中選擇對話。")
            }
        }
        let session = ACPSession(
            profile, prompt: prompt, resuming: memory.session(of: id, profile), insisting: memory.isPicked(id, profile), clientVersion: Self.version
        ) { [weak self, prompt] note in
            Task { @MainActor in self?.memory.add(note, about: id, profile, prompt: prompt) }
        }
        return (session, session.abandon)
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
