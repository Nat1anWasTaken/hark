import Foundation

/// The environment your shell sets up. Apps opened from the Dock don't get
/// it, so `claude` and the like would not be found.
public actor LoginEnvironment {
    public static let shared = LoginEnvironment()
    private var loading: Task<[String: String], Never>?

    public func values() async -> [String: String] {
        if let loading { return await loading.value }
        let t = Task { await Self.load(shell: Self.userShell) }
        loading = t
        return await t.value
    }

    public func path() async -> String { await values()["PATH"] ?? Self.fallbackPath }

    public static let fallbackPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    private static let mark = "\u{1}hark\u{1}"

    static var userShell: String {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return "/bin/zsh" }
        return String(cString: shell)
    }

    static func load(shell: String) async -> [String: String] {
        var base = ProcessInfo.processInfo.environment
        base["TERM"] = "dumb"
        // Many people set PATH in files read only by interactive shells.
        // `env -0` keeps this independent of the shell's own syntax.
        let command = "printf '\\001hark\\001'; /usr/bin/env -0"
        guard let child = try? ChildProcess("/bin/sh", ["-c", "exec \"$0\" -l -i -c \"$1\"", shell, command], environment: base) else {
            return fallback(base)
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(5))
            child.terminate()
        }
        var out = Data()
        for await d in child.output { out.append(d) }
        limit.cancel()
        return parse(out).map { base.merging($0) { $1 } } ?? fallback(base)
    }

    static func parse(_ data: Data) -> [String: String]? {
        guard let start = data.range(of: Data(mark.utf8), options: .backwards) else { return nil }
        var env: [String: String] = [:]
        for entry in data[start.upperBound...].split(separator: 0) {
            let s = String(decoding: entry, as: UTF8.self)
            guard let eq = s.firstIndex(of: "=") else { continue }
            env[String(s[..<eq])] = String(s[s.index(after: eq)...])
        }
        // These describe that one shell, not the user's setup.
        for k in ["PWD", "OLDPWD", "SHLVL", "_", "TERM"] { env[k] = nil }
        return env["PATH"] == nil ? nil : env
    }

    private static func fallback(_ base: [String: String]) -> [String: String] {
        base.merging(["PATH": fallbackPath]) { $1 }
    }
}
