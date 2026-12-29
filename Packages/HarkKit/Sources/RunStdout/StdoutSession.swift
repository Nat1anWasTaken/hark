import Foundation
import Launch
import RunCore
import Synchronization

/// Runs a profile's command and shows what it prints.
public final class StdoutSession: RunSession {
    public let events: AsyncStream<RunEvent>
    private let child = Mutex<(process: ChildProcess?, stopped: Bool)>((nil, false))

    public init(_ profile: Profile, prompt: String, environment: LoginEnvironment = .shared) {
        let (stream, out) = AsyncStream<RunEvent>.makeStream()
        events = stream
        Task {
            out.yield(await run(profile, prompt, environment, out))
            out.finish()
        }
    }

    private func run(_ profile: Profile, _ prompt: String, _ environment: LoginEnvironment, _ out: AsyncStream<RunEvent>.Continuation) async -> RunEvent {
        do {
            let env = await environment.values()
            let script = try LaunchScript(profile, prompt: prompt, path: env["PATH"] ?? LoginEnvironment.fallbackPath)
            // Normally the script deletes itself; this is for when it never ran.
            defer { script.delete() }
            if child.withLock({ $0.stopped }) { return .finished }
            let process = try ChildProcess(script.url.path, environment: env)
            if child.withLock({ $0.process = process; return $0.stopped }) { process.terminate() }

            var terminal = TerminalOutput()
            for await data in process.output { terminal.add(data).forEach { out.yield($0) } }
            terminal.finish().forEach { out.yield($0) }
            let status = await process.status
            if status == 0 || child.withLock({ $0.stopped }) { return .finished }
            return .failed(Self.explain(status, process.errorOutput))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func explain(_ status: Int32, _ errors: String) -> String {
        var terminal = TerminalOutput()
        var text = ""
        for event in terminal.add(errors.utf8) + terminal.finish() {
            switch event {
            case .text(let t): text += t
            case .rewriteLine(let l): text = text.lastIndex(of: "\n").map { String(text[...$0]) + l } ?? l
            default: break
            }
        }
        // The last lines usually say what went wrong.
        let lines = text.split(whereSeparator: \.isNewline).suffix(8).map { line in
            line.replacing(#/^\S*/hark/[0-9A-F-]{36}\.command: /#, with: "")
        }
        return lines.isEmpty ? "指令失敗，結束代碼 \(status)。" : lines.joined(separator: "\n")
    }

    public func respond(to request: PermissionRequest.ID, with option: PermissionOption.ID) async {}

    public func cancel() async {
        let process = child.withLock { $0.stopped = true; return $0.process }
        process?.terminate()
    }

    /// Hark is quitting: don't leave the command running unseen.
    public func abandon() { child.withLock { $0.process }?.killNow() }
}

/// Hands a profile's command to a terminal, and is done once it's open.
public final class OpenSession: RunSession {
    /// Terminals that stay in the foreground until their window closes are
    /// taken to have worked if they're still going after this.
    private static let patience = Duration.milliseconds(800)

    public let events: AsyncStream<RunEvent>
    private let out: AsyncStream<RunEvent>.Continuation
    private let state = Mutex<(opener: ChildProcess?, script: LaunchScript?, isOver: Bool)>((nil, nil, false))

    /// - Parameter failedLater: it went wrong after it had seemed to work,
    ///   for example because permission to control the terminal was refused.
    public init(_ profile: Profile, prompt: String, environment: LoginEnvironment = .shared, failedLater: @escaping @Sendable (String) -> Void = { _ in }) {
        (events, out) = AsyncStream<RunEvent>.makeStream()
        Task { [out] in
            let end: @Sendable (RunEvent) -> Bool = { [self] event in
                let first = state.withLock { s in
                    defer { s.isOver = true }
                    return !s.isOver
                }
                if first { out.yield(event); out.finish() }
                return first
            }
            do {
                var env = await environment.values()
                let script = try LaunchScript(profile, prompt: prompt, path: env["PATH"] ?? LoginEnvironment.fallbackPath)
                env["COMMAND"] = script.url.path
                if state.withLock({ $0.script = script; return $0.isOver }) { script.delete(); return }
                do {
                    let opener = try ChildProcess("/bin/bash", ["-c", profile.openWith ?? ""], environment: env)
                    state.withLock { $0.opener = opener }
                    Task {
                        try? await Task.sleep(for: Self.patience)
                        _ = end(.finished)
                    }
                    let status = await opener.status
                    if status == 0 { _ = end(.finished); return }
                    // A script that's gone was run, so the terminal did open
                    // and only ended badly.
                    let wasRun = !FileManager.default.fileExists(atPath: script.url.path)
                    script.delete()
                    let message = StdoutSession.explain(status, opener.errorOutput)
                    if !end(.failed(message)), !wasRun { failedLater(message) }
                } catch {
                    script.delete()
                    throw error
                }
            } catch {
                _ = end(.failed(error.localizedDescription))
            }
        }
    }

    public func respond(to request: PermissionRequest.ID, with option: PermissionOption.ID) async {}

    /// Before it's open, this calls it off. After that the command belongs to
    /// the terminal.
    public func cancel() async {
        let (opener, script, wasOver) = state.withLock { s in
            defer { s.isOver = true }
            return (s.opener, s.script, s.isOver)
        }
        guard !wasOver else { return }
        opener?.terminate()
        script?.delete()
        out.yield(.finished)
        out.finish()
    }
}
