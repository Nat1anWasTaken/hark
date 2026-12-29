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

    private static func keepsSessions(_ profile: Profile) -> Bool { profile.protocol == .acp && profile.sessionTimeout ?? 0 > 0 }

    /// Whether a prompt sent now goes on with an earlier conversation.
    func goesOn(_ id: String, _ profile: Profile) -> Bool { memory.session(of: id, profile) != nil }

    /// A session for the prompt, in the conversation it belongs to.
    /// - Parameter id: nil for a profile that's only being tried out.
    func run(_ profile: Profile, _ id: String?, _ prompt: String) -> (session: any RunSession, abandon: () -> Void) {
        guard let id else {
            let session = ACPSession(profile, prompt: prompt, clientVersion: Self.version)
            return (session, session.abandon)
        }
        var prompt = prompt
        if Self.keepsSessions(profile), let command = Self.startOver.first(where: { prompt == "/" + $0.name || prompt.hasPrefix("/" + $0.name + " ") || prompt.hasPrefix("/" + $0.name + "\n") }) {
            memory.forgetSession(of: id)
            prompt = prompt.dropFirst(command.name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
            if prompt.isEmpty { return (ScriptedSession([.emit(.text("已開始新對話。")), .emit(.finished)]), {}) }
        }
        let session = ACPSession(profile, prompt: prompt, resuming: memory.session(of: id, profile), clientVersion: Self.version) { [weak self] note in
            Task { @MainActor in self?.memory.add(note, about: id, profile) }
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
        let ours = Self.startOver
        return ours + theirs.filter { c in !ours.contains { $0.name == c.name } }
    }

    /// Hark is quitting.
    func abandon() { asking.values.forEach { $0.abandon() } }
}
