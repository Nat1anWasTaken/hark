import Foundation
import RunCore

/// Something worth remembering about an agent beyond the run.
public enum AgentNote: Sendable, Equatable {
    /// The prompt goes to this session, or its turn there is over.
    case session(String)
    /// All that was said in answer to the prompt.
    case reply(String, in: String)
    /// The session that was asked for couldn't be opened.
    case lost(String)
    case commands([Command])
}

/// One prompt over ACP, without any I/O: it takes what the agent sends and
/// what the user does, and says what should happen. Without a prompt it only
/// finds out which commands there are.
struct Conversation {
    enum Effect {
        case send(Data)
        case emit(RunEvent)
        case note(AgentNote)
        /// The last event. Nothing comes after it.
        case end(RunEvent)
    }

    static let limit = 1 << 20
    /// Steps shown. More than anyone reads, few enough to stay quick.
    static let maxSteps = 500

    private enum Call { case initialize, newSession, reopen, prompt, delete }
    private struct Question { var id: PermissionRequest.ID; var rpc: RPCID; var options: [PermissionOption] }

    private let directory: String
    private let prompt: String?
    /// An earlier session to go on with, if the agent still has it.
    private let earlier: String?
    /// Whether to fail without the earlier session instead of starting over.
    private let insists: Bool
    private let clientVersion: String

    private var peer = RPCPeer<Call>()
    private var session: String?
    private var canDelete = false
    private var listed = false
    private var cancelled = false
    private(set) var ended = false

    private var tools: [String: Activity] = [:]
    /// What each tool call said it would do, for when it asks permission.
    private var consequences: [String: Consequences] = [:]
    private var questions: [Question] = []
    private var asked = 0
    private var lastMessage: String?
    private var shown = 0
    private var reply = ""

    init(directory: String, prompt: String?, resuming earlier: String? = nil, insisting: Bool = false, clientVersion: String) {
        self.directory = directory
        self.prompt = prompt
        self.earlier = earlier
        insists = insisting
        self.clientVersion = clientVersion
    }

    // MARK: What happens

    mutating func start() -> [Effect] {
        guard !ended else { return [] }
        return [.send(peer.request(.initialize, "initialize", Initialize(clientInfo: .init(version: clientVersion))))]
    }

    mutating func receive(_ data: Data) -> [Effect] {
        var effects: [Effect] = []
        let messages = peer.receive(data)
        if peer.isFlooded, !ended { return end(.failed(Failure.flooded)) }
        for message in messages where !ended {
            switch message {
            case .answer(let call, let result): effects += answered(call, result)
            case .request(let id, let method, let body): effects += requested(id, method, body)
            case .notification(let method, let body): effects += notified(method, body)
            }
        }
        return effects
    }

    mutating func respond(to request: PermissionRequest.ID, with option: PermissionOption.ID) -> [Effect] {
        guard !ended, let i = questions.firstIndex(where: { $0.id == request }),
              questions[i].options.contains(where: { $0.id == option }) else { return [] }
        return [.send(peer.answer(questions.remove(at: i).rpc, AskPermission.Answer.selected(option)))]
    }

    mutating func cancel() -> [Effect] {
        guard !ended, !cancelled else { return [] }
        cancelled = true
        // Nothing was asked of the agent yet, so there's nothing to wait for.
        guard let session else { return end(.finished) }
        defer { questions = [] }
        return [.send(peer.notification("session/cancel", Cancel(sessionId: session)))] + questions.flatMap(withdraw)
    }

    /// The agent had its time to react to `cancel`.
    mutating func giveUp() -> [Effect] { ended ? [] : end(.finished) }

    /// The process is gone.
    mutating func closed(_ status: Int32, _ errors: String) -> [Effect] {
        // The last line may lack its line break.
        let rest = receive(Data("\n".utf8))
        return ended ? rest : rest + end(.failed(Failure.death(status, errors)))
    }

    mutating func fail(_ message: String) -> [Effect] { ended ? [] : end(.failed(message)) }

    /// Whatever goes wrong after stopping isn't worth telling.
    private mutating func end(_ event: RunEvent) -> [Effect] {
        ended = true
        return [.end(cancelled ? .finished : event)]
    }

    // MARK: Answers

    private mutating func answered(_ call: Call, _ result: Result<RPCBody, RPCError>) -> [Effect] {
        do {
            // Sessions get deleted, and then there's only starting over.
            if call == .reopen, case .failure(let error) = result {
                return insists ? lost(Failure.reopening(error)) : newSession()
            }
            let body = try result.get()
            switch call {
            case .initialize:
                let agent = try body.decode(Initialize.Result.self)
                guard agent.protocolVersion == Initialize.version else { return end(.failed(Failure.version(agent.protocolVersion))) }
                canDelete = agent.canDelete
                guard let earlier else { return newSession() }
                guard let method = agent.reopen else { return insists ? lost(Failure.cannotReopen) : newSession() }
                return [.send(peer.request(.reopen, method, ReopenSession(sessionId: earlier, cwd: directory)))]
            case .newSession:
                return opened(try body.decode(NewSession.Result.self).sessionId)
            case .reopen:
                return earlier.map { opened($0) } ?? newSession()
            case .prompt:
                let reason = try body.decode(Prompt.Result.self).stopReason
                return (session.map { [.note(.session($0)), .note(.reply(reply, in: $0))] } ?? []) + end(Failure.stop(reason).map { .failed($0) } ?? .finished)
            case .delete:
                return end(.finished)
            }
        } catch let error as RPCError {
            return end(.failed(Failure.error(error)))
        } catch {
            return end(.failed(Failure.unreadable))
        }
    }

    /// Whoever picked a conversation shouldn't end up in another one unawares.
    private mutating func lost(_ message: String) -> [Effect] {
        (earlier.map { [.note(.lost($0))] } ?? []) + end(.failed(message))
    }

    private mutating func newSession() -> [Effect] {
        [.send(peer.request(.newSession, "session/new", NewSession(cwd: directory)))]
    }

    /// Until now `session` was nil, so whatever a reopened session repeated
    /// of its past wasn't shown.
    private mutating func opened(_ id: String) -> [Effect] {
        session = id
        guard let prompt else { return listed ? leave(id) : [] }
        return [.note(.session(id)), .send(peer.request(.prompt, "session/prompt", Prompt(sessionId: id, prompt: [.init(text: prompt)])))]
    }

    /// The commands are known. The session made to ask for them shouldn't
    /// turn up among the real ones.
    private mutating func leave(_ id: String) -> [Effect] {
        guard canDelete else { return end(.finished) }
        canDelete = false
        return [.send(peer.request(.delete, "session/delete", DeleteSession(sessionId: id)))]
    }

    // MARK: Requests

    private mutating func requested(_ id: RPCID, _ method: String, _ body: RPCBody) -> [Effect] {
        guard method == "session/request_permission" else { return [.send(peer.answer(id, RPCError.methodNotFound))] }
        // With no way to answer, the agent would wait forever.
        guard let ask = try? body.decode(AskPermission.self), !ask.options.isEmpty else {
            return [.send(peer.answer(id, RPCError.invalidParams))]
        }
        if cancelled { return [.send(peer.answer(id, AskPermission.Answer.cancelled))] }

        asked += 1
        // A kind this doesn't know could mean anything, so it isn't offered.
        let options = ask.options.compactMap { o in Self.kind(o.kind).map { PermissionOption(id: o.optionId, label: o.name, kind: $0) } }
        guard !options.isEmpty else { return [.send(peer.answer(id, AskPermission.Answer.cancelled))] }
        consequences[ask.toolCall.toolCallId, default: .init()].note(ask.toolCall)
        let title = title(of: ask.toolCall)
        // Not the id from the wire: 1 and "1" are different requests.
        let question = Question(id: "permission-\(asked)", rpc: id, options: options)
        questions.append(question)
        return [.emit(.permission(PermissionRequest(
            id: question.id, title: Consequences.fits(title) ? title : "要允許這個操作嗎？",
            detail: consequences[ask.toolCall.toolCallId]?.detail(title: title, directory: directory), options: options
        )))]
    }

    private static func kind(_ name: String) -> PermissionOption.Kind? {
        switch name {
        case "allow_once": .allowOnce
        case "allow_always": .allowAlways
        case "reject_once": .rejectOnce
        case "reject_always": .rejectAlways
        default: nil
        }
    }

    private func withdraw(_ question: Question) -> [Effect] {
        [.send(peer.answer(question.rpc, AskPermission.Answer.cancelled)), .emit(.permissionWithdrawn(question.id))]
    }

    // MARK: Notifications

    private mutating func notified(_ method: String, _ body: RPCBody) -> [Effect] {
        switch method {
        case "session/update":
            // Other sessions would be subagents; their text isn't the reply.
            guard let update = try? body.decode(SessionUpdate.self) else { return [] }
            // Some agents say this before they've answered with the session.
            if case .commands(let commands) = update.update, session == nil || session == update.sessionId {
                defer { listed = true }
                let isAll = prompt == nil && !listed
                return [.note(.commands(commands))] + (isAll ? session.map { leave($0) } ?? [] : [])
            }
            guard update.sessionId == session else { return [] }
            switch update.update {
            case .text(let text, let message): return add(text, message)
            case .tool(let call): return add(call)
            case .commands, .other: return []
            }
        case "$/cancel_request":
            guard let id = try? body.decode(CancelRequest.self).requestId,
                  let i = questions.firstIndex(where: { $0.rpc == id }) else { return [] }
            return withdraw(questions.remove(at: i))
        default:
            return []
        }
    }

    private mutating func add(_ text: String, _ message: String?) -> [Effect] {
        guard !text.isEmpty, shown <= Self.limit else { return [] }
        var text = text
        if let message {
            if shown > 0, let lastMessage, lastMessage != message { text = "\n\n" + text }
            lastMessage = message
        }
        shown += text.utf8.count
        if shown > Self.limit {
            text = Self.cut(text, to: text.utf8.count - (shown - Self.limit)) + "\n\n（輸出太長，後面的內容沒有顯示。）"
        }
        reply += text
        return [.emit(.text(text))]
    }

    /// At most that many bytes, without breaking a character in half.
    private static func cut(_ s: String, to bytes: Int) -> String {
        String(decoding: s.utf8.prefix(bytes), as: UTF8.self).trimmingCharacters(in: ["\u{FFFD}"])
    }

    private mutating func add(_ call: ToolCall) -> [Effect] {
        consequences[call.toolCallId, default: .init()].note(call)
        let old = tools[call.toolCallId]
        let state: Activity.State = switch call.status {
        case "pending", "in_progress": .running
        case "completed": .done
        case "failed": .failed
        default: old?.state ?? .running
        }
        let new = Activity(id: call.toolCallId, title: String(title(of: call).unicodeScalars.prefix(300)), state: state)
        // Most updates only carry output, which isn't shown.
        guard new != old, old != nil || tools.count < Self.maxSteps else { return [] }
        tools[new.id] = new
        return [.emit(.activity(new))]
    }

    private func title(of call: ToolCall) -> String {
        [call.title, tools[call.toolCallId]?.title, call.name].compactMap { $0 }.first { !$0.isEmpty } ?? "使用工具"
    }
}
