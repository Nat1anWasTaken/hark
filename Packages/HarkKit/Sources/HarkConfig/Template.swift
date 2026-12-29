import AppKit
import Launch

/// Ready-made profiles, and ways to open a terminal.
public struct Template: Sendable, Identifiable {
    public var id: String
    public var json5: String

    public static let defaultProfile = "claude-code"

    public static var all: [Template] {
        [
            Template(id: defaultProfile, json5: """
            {
              name: "Claude Code",
              cwd: "~",
              run: 'claude -- "$PROMPT"',
              // 在終端機開啟。拿掉這行，輸出就會改在 Hark 裡顯示。
              openWith: '\(Opener.preferred.command.replacing("'", with: "\\'"))',
            }

            """),
            Template(id: "claude-reply", json5: #"""
            {
              name: "Claude Code（直接回覆）",
              cwd: "~",
              // 文字逐字顯示，每用一個工具就多一行。
              run: 'set -o pipefail; \
            claude -p --output-format stream-json --verbose --include-partial-messages -- "$PROMPT" | \
            jq -rj --unbuffered \'.event? // empty | \
              if .delta.type? == "text_delta" then .delta.text \
              elif .content_block.type? == "tool_use" then "\\n\\n→ \\(.content_block.name)\\n\\n" \
              else empty end\'',
            }

            """#),
            Template(id: "pi", json5: """
            {
              name: "Pi",
              cwd: "~",
              run: 'pi -p -- "$PROMPT"',
            }

            """),
            Template(id: "opencode", json5: """
            {
              name: "OpenCode",
              cwd: "~",
              run: 'exec opencode acp',
              // 需要允許的操作會在 Hark 裡問你。
              protocol: "acp",
              // 幾分鐘內的新訊息會沿用同一個對話。設成 0，每次都是新對話。
              sessionTimeout: \(Profile.defaultSessionTimeout),
            }

            """),
        ]
    }
}

/// A way to open `$COMMAND` in some terminal.
public struct Opener: Sendable, Identifiable, Hashable {
    public var name: String
    public var command: String
    /// The app this needs, if it's an app.
    var bundle: String?
    public var id: String { command }

    public static let all = [
        // Ghostty asks for confirmation each time a file is opened with it,
        // but not when it's told what to run.
        Opener(name: "Ghostty", command: #"""
        osascript -e 'on run a' -e 'tell application "Ghostty"' -e 'new window with configuration {command:quoted form of item 1 of a}' -e 'activate' -e 'end tell' -e 'end run' "$COMMAND"
        """#, bundle: "com.mitchellh.ghostty"),
        Opener(name: "iTerm", command: #"open -a iTerm "$COMMAND""#, bundle: "com.googlecode.iterm2"),
        Opener(name: "WezTerm", command: #"wezterm start -- "$COMMAND""#, bundle: "com.github.wez.wezterm"),
        Opener(name: "kitty", command: #"kitty "$COMMAND""#, bundle: "net.kovidgoyal.kitty"),
        Opener(name: "終端機", command: #"open -a Terminal "$COMMAND""#, bundle: "com.apple.Terminal"),
        Opener(name: "tmux", command: #"tmux new-window "$COMMAND""#, bundle: nil),
    ]

    /// Those that can work on this Mac.
    public static var available: [Opener] {
        all.filter { $0.bundle.map { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } ?? true }
    }

    /// The first real terminal installed; Apple's is always there.
    public static var preferred: Opener { available.first { $0.bundle != nil } ?? all[4] }
}
