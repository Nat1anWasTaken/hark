import AppKit
import RunCore

/// Completes commands in the prompt: decides when the menu is there, what's
/// in it, and what the keys do meanwhile. Anything else is completed from what
/// was sent before, without a menu.
final class CommandCompletion {
    /// A command is being typed, so `commands` had better be up to date.
    var onWant: () -> Void = {}
    var onSubmit: () -> Void = {}
    /// One of a command's choices was picked: the command's name, and its id.
    var onChoose: (String, String) -> Void = { _, _ in }
    /// The menu needs another height.
    var onChange: () -> Void = {}
    /// Whether the prompt is being written at all right now.
    var isAllowed: () -> Bool = { true }
    /// Prompts sent before, oldest first.
    var history: () -> [String] = { [] }

    var commands: [Command] = [] {
        didSet {
            guard commands != oldValue else { return }
            menu.fitNames(of: commands)
            seen = nil
            update()
        }
    }

    private struct Seen: Equatable { var text: String; var selection: NSRange; var isAllowed, isTyped, isComposing: Bool }

    private let prompt: PromptView
    private let menu: CommandMenu
    private var seen: Seen?
    private var token: CommandToken?
    private var argument: CommandArgument?
    /// Closed with Esc. Typing on leaves it closed; deleting brings it back.
    private var isDismissed = false

    init(_ prompt: PromptView, _ menu: CommandMenu) {
        self.prompt = prompt
        self.menu = menu
        menu.onHover = { [weak self] in self?.menu.highlight($0); self?.selectionChanged() }
        menu.onPick = { [weak self] in
            guard let self else { return }
            self.menu.highlight($0)
            self.run()
        }
    }

    /// Other commands may apply from here on.
    func ask() {
        token = nil
        argument = nil
        seen = nil
        update()
    }

    /// Something about the prompt may have changed.
    func update() {
        let now = Seen(text: prompt.string, selection: prompt.selection, isAllowed: isAllowed(), isTyped: prompt.isTyped, isComposing: prompt.isComposing)
        guard now != seen else { return }
        if let seen, now.text.utf16.count < seen.text.utf16.count { isDismissed = false }
        seen = now
        let old = token, oldArgument = argument
        token = now.isAllowed && now.isTyped ? CommandToken(in: now.text, caret: now.selection) : nil
        argument = now.isAllowed && now.isTyped && token == nil ? CommandArgument(in: now.text, caret: now.selection) : nil
        // Closing the commands says nothing about what one of them offers.
        if argument != nil, oldArgument == nil { isDismissed = false }
        if !now.text.contains("/") { isDismissed = false }
        if token != nil || argument != nil, old == nil, oldArgument == nil {
            onWant()
            // It had newer ones, and has been here again because of them.
            if seen != now { return }
        }
        guard !isDismissed else { return close() }
        let matches = matches
        guard !matches.isEmpty else { return close() }
        if !menu.isOpen || matches != menu.matches {
            // The best match is wanted for something else typed, but a list
            // that merely got newer shouldn't move the choice.
            let chosen = menu.isOpen && old?.query == token?.query && oldArgument == argument ? menu.matches[menu.selected].command.name : nil
            menu.show(matches, selecting: matches.firstIndex { $0.command.name == chosen } ?? 0)
            onChange()
            announce()
        }
        showGhost()
    }

    private var matches: [CommandMatch] {
        if let token { return CommandMatch.find(token.query, in: commands) }
        guard let argument, let choices = commands.first(where: { $0.name == argument.name })?.choices else { return [] }
        return CommandMatch.find(argument.query, in: choices)
    }

    private func close() {
        if menu.isOpen {
            menu.close()
            onChange()
        }
        showGhost()
    }

    // MARK: Keys

    /// Everything that takes the caret on towards the end.
    private static let forward: Set<Selector> = [
        #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveForward(_:)),
        #selector(NSResponder.moveWordRight(_:)), #selector(NSResponder.moveWordForward(_:)),
        #selector(NSResponder.moveToEndOfLine(_:)), #selector(NSResponder.moveToRightEndOfLine(_:)),
        #selector(NSResponder.moveToEndOfParagraph(_:)), #selector(NSResponder.scrollToEndOfDocument(_:)),
    ]

    /// Whether the key was for the menu, or took what's shown after the text.
    func handle(_ key: Selector) -> Bool {
        let isRepeat = NSApplication.shared.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
        guard menu.isOpen else {
            if Self.forward.contains(key), !isRepeat, let rest = remembered {
                prompt.replace(prompt.selection, with: rest)
                return true
            }
            guard key == #selector(NSResponder.insertTab(_:)) || key == #selector(NSResponder.complete(_:)), !matches.isEmpty else { return false }
            isDismissed = false
            seen = nil
            update()
            return true
        }
        switch key {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            move(by: -1, wrapping: !isRepeat)
        case #selector(NSResponder.moveDown(_:)):
            move(by: 1, wrapping: !isRepeat)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            move(by: -5, wrapping: false)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            move(by: 5, wrapping: false)
        case #selector(NSResponder.insertTab(_:)):
            if !isRepeat { argument == nil ? complete() : run() }
        case #selector(NSResponder.insertNewline(_:)):
            if NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true { return false }
            if !isRepeat { run() }
        case _ where Self.forward.contains(key):
            // Only where the caret can't go any further. Held down, it would
            // get there and take whatever happens to be selected.
            guard token != nil, prompt.isAtEnd, !isRepeat else { return false }
            complete()
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.complete(_:)):
            isDismissed = true
            close()
        default:
            return false
        }
        return true
    }

    private func move(by n: Int, wrapping: Bool) {
        let count = menu.matches.count
        let to = menu.selected + n
        menu.select(wrapping ? (to + count) % count : min(max(to, 0), count - 1))
        selectionChanged()
    }

    private func selectionChanged() {
        showGhost()
        announce()
    }

    // MARK: Choosing

    /// Put the selected command in place of what's typed of it.
    private func complete() {
        guard let token, menu.isOpen else { return }
        let name = menu.matches[menu.selected].command.name
        let end = NSMaxRange(token.range)
        let isLast = end == prompt.string.utf16.count
        prompt.replace(token.range, with: "/" + name + (isLast ? " " : ""))
        // Past the space, ready for what comes next.
        if !isLast { prompt.selection = NSRange(location: token.range.location + name.utf16.count + 2, length: 0) }
    }

    /// Send it, unless there's more to say first.
    private func run() {
        guard menu.isOpen else { return }
        let command = menu.matches[menu.selected].command
        if let argument { return onChoose(argument.name, command.name) }
        guard let token else { return }
        // What to pick from comes up once it's completed.
        if command.choices?.isEmpty == false { return complete() }
        if token.name != command.name {
            complete()
            guard command.hint == nil else { return }
        }
        onSubmit()
    }

    // MARK: Hints

    /// The rest of the selected command, or what may follow it, after the
    /// caret.
    private func showGhost() {
        prompt.ghost = ghost
    }

    private var ghost: String {
        guard isAllowed(), prompt.isTyped, !prompt.isComposing, prompt.isAtEnd else { return "" }
        if menu.isOpen, let token {
            let name = menu.matches[menu.selected].command.name
            guard name.lowercased().hasPrefix(token.query.lowercased()) else { return "" }
            return String(name.dropFirst(token.query.count))
        }
        return hint ?? remembered ?? ""
    }

    /// What the command that was just typed is waiting for.
    private var hint: String? {
        guard let name = CommandToken.awaitingInput(in: prompt.string),
              let hint = commands.first(where: { $0.name == name })?.hint, !hint.isEmpty else { return nil }
        return hint
    }

    /// The rest of the last prompt that began like this one. A single letter
    /// begins too many of them to be worth a guess.
    private var remembered: String? {
        guard isAllowed(), prompt.isTyped, !prompt.isComposing, prompt.isAtEnd, token == nil, !menu.isOpen, hint == nil else { return nil }
        let typed = prompt.string
        guard typed.count > 1, typed.last?.isNewline == false else { return nil }
        // Asked after every key, so nothing here may count characters.
        return history().last { $0.hasPrefix(typed) && $0 != typed }.map { String($0.dropFirst(typed.count)) }
    }

    /// The keyboard stays in the prompt, so VoiceOver has to be told.
    private func announce() {
        guard menu.isOpen, NSWorkspace.shared.isVoiceOverEnabled, let window = prompt.window else { return }
        let match = menu.matches[menu.selected], command = match.command
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: match.isChoice ? "\(command.description)，\(command.origin ?? "")" : "\(command.name)，\(command.description)", .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
}
