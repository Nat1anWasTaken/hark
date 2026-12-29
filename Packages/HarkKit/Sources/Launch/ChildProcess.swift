import Foundation
import Synchronization

/// A child in a process group of its own, so stopping it also stops
/// whatever it started. Foundation's Process can't do that.
public final class ChildProcess: Sendable {
    /// Standard output. Ends when the child is done.
    public let output: AsyncStream<Data>
    public let pid: pid_t

    private struct State {
        var status: Int32?
        var waiting: [CheckedContinuation<Int32, Never>] = []
        var errors = Data()
        var openPipes = 2
        var input: FileHandle?
        var strays: [Family] = []
        var isStopping = false
    }

    private let state: Mutex<State>
    private let outputContinuation: AsyncStream<Data>.Continuation
    private let queue = DispatchQueue(label: "tw.nath.hark.child")
    private let writing = DispatchQueue(label: "tw.nath.hark.child.input")
    /// Only touched on `queue`.
    private nonisolated(unsafe) var sources: [any DispatchSourceProtocol] = []

    private static let keptErrors = 16 * 1024

    /// - Parameter input: keep standard input open for `write`. Otherwise it
    ///   is empty, so programs that ask questions fail instead of hanging.
    public init(_ executable: String, _ arguments: [String] = [], environment: [String: String], input: Bool = false) throws {
        var out: [Int32] = [0, 0], err: [Int32] = [0, 0], inp: [Int32] = [-1, -1]
        guard pipe(&out) == 0 else { throw Self.error("pipe", errno) }
        guard pipe(&err) == 0 else { close(out[0]); close(out[1]); throw Self.error("pipe", errno) }
        if input, pipe(&inp) != 0 { (out + err).forEach { close($0) }; throw Self.error("pipe", errno) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if input {
            posix_spawn_file_actions_adddup2(&actions, inp[0], 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t(), none = sigset_t()
        sigfillset(&defaults)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        ))

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, executable, &actions, &attributes, &argv, &envp)
        close(out[1])
        close(err[1])
        if input { close(inp[0]) }
        guard result == 0 else {
            close(out[0])
            close(err[0])
            if input { close(inp[1]) }
            throw Self.error(executable, result)
        }

        pid = child
        (output, outputContinuation) = AsyncStream.makeStream()
        var initial = State()
        if input {
            _ = fcntl(inp[1], F_SETNOSIGPIPE, 1)
            initial.input = FileHandle(fileDescriptor: inp[1], closeOnDealloc: true)
        }
        state = Mutex(initial)

        let stdout = outputContinuation
        let readers = [
            reader(out[0]) { stdout.yield($0) },
            reader(err[0]) { [weak self] data in
                self?.state.withLock {
                    $0.errors.append(data)
                    // Twice the limit before trimming, to not copy each time.
                    if $0.errors.count > 2 * Self.keptErrors { $0.errors = Data($0.errors.suffix(Self.keptErrors)) }
                }
            },
        ]
        let exit = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
        exit.setEventHandler { [self] in
            var raw: Int32 = 0
            while waitpid(pid, &raw, 0) < 0, errno == EINTR {}
            exit.cancel()
            exited(raw & 0x7F == 0 ? (raw >> 8) & 0xFF : 128 + (raw & 0x7F))
        }
        queue.sync { sources = readers + [exit] }
        exit.resume()
    }

    private static func error(_ what: String, _ code: Int32) -> LaunchError {
        LaunchError("無法執行「\(what)」：\(String(cString: strerror(code)))")
    }

    private func reader(_ fd: Int32, _ use: @escaping @Sendable (Data) -> Void) -> any DispatchSourceProtocol {
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 { use(Data(buffer[..<n])); continue }
                if n < 0, errno == EAGAIN || errno == EINTR { return }
                source.cancel()
                self?.pipeClosed()
                return
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func pipeClosed() {
        state.withLock { $0.openPipes -= 1 }
        finishIfDone()
    }

    private func exited(_ status: Int32) {
        state.withLock { $0.status = status }
        finishIfDone()
        // Something left running in the background may still hold the pipes.
        // Take what's already there, then stop waiting.
        queue.asyncAfter(deadline: .now() + 0.3) { [self] in
            state.withLock { $0.openPipes = 0 }
            finishIfDone()
        }
    }

    private func finishIfDone() {
        let (status, waiting): (Int32?, [CheckedContinuation<Int32, Never>]) = state.withLock {
            guard let s = $0.status, $0.openPipes <= 0 else { return (nil, []) }
            defer { $0.waiting = [] }
            return (s, $0.waiting)
        }
        guard let status else { return }
        outputContinuation.finish()
        sources.forEach { $0.cancel() }
        sources = []
        state.withLock { $0.input = nil }
        waiting.forEach { $0.resume(returning: status) }
    }

    /// The exit code, or 128 plus the signal, once all output is in.
    public var status: Int32 {
        get async {
            await withCheckedContinuation { c in
                let done: Int32? = state.withLock {
                    if let s = $0.status, $0.openPipes <= 0 { return s }
                    $0.waiting.append(c)
                    return nil
                }
                if let done { c.resume(returning: done) }
            }
        }
    }

    public var hasExited: Bool { state.withLock { $0.status != nil } }

    /// The end of what was written to standard error.
    public var errorOutput: String {
        String(decoding: state.withLock { $0.errors.suffix(Self.keptErrors) }, as: UTF8.self)
    }

    /// Queue bytes for standard input, in order.
    public func write(_ data: Data) {
        writing.async { [self] in
            guard let input = state.withLock({ $0.input }) else { return }
            try? input.write(contentsOf: data)
        }
    }

    public func closeInput() {
        writing.async { [self] in state.withLock { $0.input = nil } }
    }

    /// Ask everything it started to stop, and make it two seconds later.
    public func terminate() {
        // Found first: once their parent is gone they can't be told apart.
        let strays = Family.strays(of: pid)
        state.withLock { $0.strays = strays; $0.isStopping = true }
        _ = kill(-pid, SIGTERM)
        strays.forEach { $0.signal(SIGTERM) }
        queue.asyncAfter(deadline: .now() + 2) { [self] in forceStop() }
    }

    /// For when Hark itself is quitting and can't wait. What a command left
    /// running in the background on purpose, when it ended by itself, stays.
    public func killNow() {
        let isOver = state.withLock { $0.status != nil && !$0.isStopping }
        guard !isOver else { return }
        if !state.withLock({ $0.isStopping }) { state.withLock { $0.strays = Family.strays(of: pid) } }
        forceStop()
    }

    private func forceStop() {
        _ = kill(-pid, SIGKILL)
        let strays = state.withLock { s in
            defer { s.strays = []; s.isStopping = false }
            return s.strays
        }
        strays.forEach { $0.signal(SIGKILL) }
    }
}

/// Descendants that left their parent's process group, as the jobs of an
/// interactive shell do.
private struct Family {
    let pid: pid_t
    private let started: timeval

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var i = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, size) == size ? i : nil
    }

    static func strays(of root: pid_t) -> [Family] {
        var found: [Family] = [], queue = [root], seen: Set<pid_t> = [root]
        while let parent = queue.popLast(), seen.count < 2000 {
            var children = [pid_t](repeating: 0, count: 512)
            let n = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.size))
            for child in children.prefix(Int(max(0, n))) where child > 1 && seen.insert(child).inserted {
                queue.append(child)
                guard let i = info(child), i.pbi_pgid != UInt32(root) else { continue }
                found.append(Family(pid: child, started: timeval(tv_sec: Int(i.pbi_start_tvsec), tv_usec: Int32(i.pbi_start_tvusec))))
            }
        }
        return found
    }

    /// Only if it's still the same process: ids are used again.
    func signal(_ number: Int32) {
        guard let i = Self.info(pid), Int(i.pbi_start_tvsec) == started.tv_sec, Int32(i.pbi_start_tvusec) == started.tv_usec else { return }
        _ = kill(pid, number)
    }
}
