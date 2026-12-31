import Foundation
import Launch
import RunCore
import Synchronization

/// Runs a profile's command as an ACP agent and gives it the prompt.
/// Without one, it asks which commands the agent has and leaves again. With
/// only an earlier session, what was said there is what happens.
public final class ACPSession: RunSession {
    public let events: AsyncStream<RunEvent>
    private let out: AsyncStream<RunEvent>.Continuation
    private let onNote: @Sendable (AgentNote) -> Void

    private struct State {
        var conversation: Conversation
        var process: ChildProcess?
    }

    private let state: Mutex<State>

    /// How long the agent may take to stop by itself.
    private static let patience = Duration.seconds(3)

    /// Set in the agent's environment when there's no prompt coming, so a
    /// wrapper script can skip what it would only do for one.
    public static let listing = "HARK_LIST_COMMANDS"

    /// - Parameter earlier: a session to go on with. A new one takes its
    ///   place if the agent no longer has it.
    /// - Parameter insisting: fail instead if the agent no longer has it.
    /// - Parameter onNote: called in order, on any thread.
    public init(
        _ profile: Profile, prompt: String?, resuming earlier: String? = nil, insisting: Bool = false, environment: LoginEnvironment = .shared,
        clientVersion: String = "0.1.0", onNote: @escaping @Sendable (AgentNote) -> Void = { _ in }
    ) {
        self.onNote = onNote
        (events, out) = AsyncStream.makeStream()
        let directory = URL(filePath: (profile.cwd as NSString).expandingTildeInPath).absoluteURL.path
        state = Mutex(State(conversation: Conversation(directory: directory, prompt: prompt, resuming: earlier, insisting: insisting, clientVersion: clientVersion)))
        Task { await run(profile, prompt, environment) }
    }

    private func run(_ profile: Profile, _ prompt: String?, _ environment: LoginEnvironment) async {
        do {
            var env = await environment.values()
            if prompt == nil { env[Self.listing] = "1" }
            if state.withLock({ $0.conversation.ended }) { return }
            let script = try LaunchScript(profile, prompt: prompt ?? "", path: env["PATH"] ?? LoginEnvironment.fallbackPath)
            // Normally the script deletes itself; this is for when it never ran.
            defer { script.delete() }
            let process = try ChildProcess(script.url.path, environment: env, input: true)
            let stopped = state.withLock { $0.process = process; return $0.conversation.ended }
            if stopped { process.terminate() }

            step { $0.start() }
            for await data in process.output { step { $0.receive(data) } }
            let status = await process.status
            step { $0.closed(status, process.errorOutput) }
        } catch {
            step { $0.fail(error.localizedDescription) }
        }
    }

    /// Under the lock from start to end, so what is sent and shown keeps the
    /// order in which it was decided. None of the effects wait for anything.
    private func step(_ change: (inout Conversation) -> [Conversation.Effect]) {
        state.withLock { state in
            for effect in change(&state.conversation) {
                switch effect {
                case .send(let data):
                    state.process?.write(data)
                case .emit(let event):
                    out.yield(event)
                case .note(let note):
                    onNote(note)
                case .end(let event):
                    out.yield(event)
                    out.finish()
                    state.process?.closeInput()
                    state.process?.terminate()
                }
            }
        }
    }

    public func respond(to request: PermissionRequest.ID, with option: PermissionOption.ID) async {
        step { $0.respond(to: request, with: option) }
    }

    public func steer(_ text: String) async { step { $0.steer(text) } }

    public func cancel() async {
        step { $0.cancel() }
        Task {
            try? await Task.sleep(for: Self.patience)
            step { $0.giveUp() }
        }
    }

    /// Hark is quitting: don't leave the agent running unseen.
    public func abandon() { state.withLock { $0.process }?.killNow() }
}
