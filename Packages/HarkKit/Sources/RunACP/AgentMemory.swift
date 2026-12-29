import Foundation
import Launch
import RunCore

/// What's known about each profile's agent from the times it ran: its
/// commands, and the session a new prompt may go on with.
public struct AgentMemory: Sendable {
    /// How long a list of commands is used without asking again.
    static let freshness: TimeInterval = 24 * 60 * 60

    private struct Entry: Codable {
        struct Commands: Codable { var list: [Command]; var date: Date }
        struct Session: Codable { var id: String; var date: Date }

        // A profile that runs something else, or elsewhere, has another agent.
        var run: String
        var cwd: String
        var shell: String?
        var commands: Commands?
        var session: Session?

        init(_ profile: Profile) { (run, cwd, shell) = (profile.run, profile.cwd, profile.shell) }
        func isAbout(_ p: Profile) -> Bool { run == p.run && cwd == p.cwd && shell == p.shell }
    }

    private var entries: [String: Entry]
    private let url: URL

    public static var url: URL { .applicationSupportDirectory.appending(path: "Hark/agents.json") }

    public init(url: URL = url) {
        self.url = url
        entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: url))) ?? [:]
    }

    private func entry(_ id: String, _ profile: Profile) -> Entry? { entries[id].flatMap { $0.isAbout(profile) ? $0 : nil } }

    // MARK: Commands

    /// Nil if they were never listed.
    public func commands(of id: String, _ profile: Profile) -> [Command]? { entry(id, profile)?.commands?.list }

    public func needsCommands(of id: String, _ profile: Profile, now: Date = .now) -> Bool {
        guard let date = entry(id, profile)?.commands?.date else { return true }
        return abs(now.timeIntervalSince(date)) > Self.freshness
    }

    // MARK: Sessions

    /// The session to go on with, if the last message isn't too long ago.
    public func session(of id: String, _ profile: Profile, now: Date = .now) -> String? {
        guard let timeout = profile.sessionTimeout, timeout > 0, let last = entry(id, profile)?.session else { return nil }
        // A date in the future means the clock was changed.
        let age = now.timeIntervalSince(last.date)
        return age >= -60 && age < TimeInterval(timeout) * 60 ? last.id : nil
    }

    public mutating func forgetSession(of id: String) {
        guard entries[id]?.session != nil else { return }
        entries[id]?.session = nil
        save()
    }

    // MARK: Taking note

    public mutating func add(_ note: AgentNote, about id: String, _ profile: Profile, now: Date = .now) {
        var entry = entry(id, profile) ?? Entry(profile)
        switch note {
        case .commands(let list): entry.commands = .init(list: list, date: now)
        case .session(let session):
            guard profile.sessionTimeout ?? 0 > 0 else { return }
            entry.session = .init(id: session, date: now)
        }
        entries[id] = entry
        save()
    }

    /// If it can't be saved, it still lasts until Hark quits.
    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}
