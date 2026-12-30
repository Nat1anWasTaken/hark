import Foundation

/// How to work on a prompt: a piece of shell, and where to run it.
public struct Profile: Codable, Sendable, Equatable {
    public enum Transport: String, Codable, Sendable { case acp }

    public var name: String
    public var cwd: String
    /// Shell source. The prompt is in `$PROMPT`.
    public var run: String
    /// Shell source that opens `$COMMAND`, an executable file. Without it the
    /// output of `run` is shown in the bar.
    public var openWith: String?
    public var shell: String?
    public var `protocol`: Transport?
    /// Minutes since the last message for which a new one goes on with the
    /// same session. Without it, or at 0, every prompt starts a new one. ACP only.
    public var sessionTimeout: Int?
    /// Shell source that prints what an empty prompt says, run whenever the
    /// bar opens. It's told about the profile and its last conversation in
    /// `$HARK_…`. Without it, or if it prints nothing, Hark says the usual.
    public var placeholder: String?
    /// What a new ACP profile starts with.
    public static let defaultSessionTimeout = 60

    public init(name: String, cwd: String = "~", run: String, openWith: String? = nil, shell: String? = nil, protocol: Transport? = nil, sessionTimeout: Int? = nil, placeholder: String? = nil) {
        self.name = name
        self.cwd = cwd
        self.run = run
        self.openWith = openWith
        self.shell = shell
        self.protocol = `protocol`
        self.sessionTimeout = sessionTimeout
        self.placeholder = placeholder
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? "~"
        run = try c.decode(String.self, forKey: .run)
        openWith = try c.decodeIfPresent(String.self, forKey: .openWith)
        shell = try c.decodeIfPresent(String.self, forKey: .shell)
        `protocol` = try c.decodeIfPresent(Transport.self, forKey: .protocol)
        sessionTimeout = try c.decodeIfPresent(Int.self, forKey: .sessionTimeout)
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder)
    }

    public static func parse(_ json5: Data) throws -> Profile {
        let d = JSONDecoder()
        d.allowsJSON5 = true
        let p = try d.decode(Profile.self, from: json5)
        try p.validate()
        return p
    }

    var shellPath: String { shell?.trimmingCharacters(in: .whitespaces).nonEmpty ?? "/bin/bash" }
    var opener: String? { openWith?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    var placeholderSource: String? { placeholder?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    public var hasPlaceholder: Bool { placeholderSource != nil }
    public var opensElsewhere: Bool { opener != nil }

    /// Whether the settings make sense, without looking at the disk.
    public func validate() throws(LaunchError) {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { throw .init("Profile 需要名稱。") }
        if run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw .init("「\(name)」還沒有要執行的指令。") }
        if `protocol` == .acp, opensElsewhere { throw .init("「\(name)」使用 ACP 時會直接在 Hark 裡顯示，不能同時設定開啟方式。") }
        if let sessionTimeout {
            if `protocol` != .acp { throw .init("「\(name)」要使用 ACP 才能沿用對話，請移除 sessionTimeout。") }
            if sessionTimeout < 0 { throw .init("「\(name)」的 sessionTimeout 不能是負數。") }
        }
        // The script is written in sh syntax, quoting included.
        guard ["sh", "bash", "zsh", "dash", "ksh"].contains((shellPath as NSString).lastPathComponent), shellPath.hasPrefix("/") else {
            throw .init("Shell 只支援 bash、zsh 這類與 sh 相容的程式，而且要寫完整路徑。fish 腳本可以在指令裡呼叫。")
        }
    }
}

public struct LaunchError: LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
