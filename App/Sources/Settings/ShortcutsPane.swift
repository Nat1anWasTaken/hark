import HarkConfig
import Hotkeys
import SwiftUI

struct ShortcutsPane: View {
    @Bindable var model: SettingsModel
    @State private var profiles: [ProfileStore.Entry] = []
    @State private var recorder = Recorder()

    var body: some View {
        Form {
            Section {
                ForEach(Array(model.settings.shortcuts.enumerated()), id: \.offset) { i, shortcut in row(i, shortcut) }
                Button("新增快捷鍵") {
                    model.settings.shortcuts.append(Shortcut(keys: "", action: .open))
                    record(model.settings.shortcuts.count - 1)
                }
            } footer: {
                Text("可以是組合鍵、連按兩三下、按住，或依序按幾組鍵。只用 ⌘、⌥ 這類按鍵時，需要「輸入監控」權限。")
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsWindow.paneWidth, height: 420)
        .onAppear { profiles = model.profiles.list() }
        .onDisappear { stop() }
        // The permission may have been given meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if recorder.row == nil { model.applyShortcuts() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    @ViewBuilder private func row(_ i: Int, _ shortcut: Shortcut) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { recorder.row == i ? stop() : record(i) } label: {
                    Text(recorder.row == i ? recorder.heard ?? "請按快捷鍵…" : name(shortcut))
                        .foregroundStyle(recorder.row == i ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .frame(width: 150)
                }
                .help("按一下，再按你要的快捷鍵")
                Picker("動作", selection: binding(i, \.action, .open)) {
                    Text("打開").tag(Shortcut.Action.open)
                    Text("說話").tag(Shortcut.Action.talk)
                }
                .frame(width: 90)
                Picker("Profile", selection: binding(i, \.profile, nil)) {
                    Text("預設").tag(String?.none)
                    Divider()
                    ForEach(profiles) { Text($0.name).tag(String?.some($0.id)) }
                }
                Spacer()
                Button { remove(i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("刪除快捷鍵")
            }
            .labelsHidden()
            if recorder.row == i, let problem = recorder.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            ForEach(Array(model.shortcutProblems.filter { $0.indices.last == i && !shortcut.keys.isEmpty }.enumerated()), id: \.offset) { _, p in
                HStack {
                    Text(p.message).font(.callout).foregroundStyle(p.isAdvisory ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    if p.kind == .needsInputMonitoring {
                        Button("允許…") { if model.shortcutCenter.requestInputMonitoring() { model.applyShortcuts() } }
                    }
                }
            }
        }
    }

    private func name(_ s: Shortcut) -> String {
        guard let keys = try? KeySequence(parsing: s.keys) else { return s.keys.isEmpty ? "未設定" : s.keys }
        return s.hold == true ? "按住 \(keys.display)" : keys.display
    }

    private func binding<T>(_ i: Int, _ path: WritableKeyPath<Shortcut, T>, _ gone: T) -> Binding<T> {
        // A row can outlive its shortcut for a moment while it's removed.
        Binding { model.settings.shortcuts.indices.contains(i) ? model.settings.shortcuts[i][keyPath: path] : gone }
            set: { if model.settings.shortcuts.indices.contains(i) { model.settings.shortcuts[i][keyPath: path] = $0 } }
    }

    private func remove(_ i: Int) {
        stop()
        if model.settings.shortcuts.indices.contains(i) { model.settings.shortcuts.remove(at: i) }
    }

    private func record(_ i: Int) {
        stop()
        model.shortcutCenter.suspend()
        recorder.start(i) { new in
            stop()
            guard let new, model.settings.shortcuts.indices.contains(i) else { return }
            model.settings.shortcuts[i].keys = new.sequence.description
            model.settings.shortcuts[i].hold = new.hold ? true : nil
        }
    }

    private func stop() {
        guard recorder.row != nil else { return }
        recorder.stop()
        model.shortcutCenter.resume()
        model.applyShortcuts()
    }
}

/// Listens to the keys pressed in the settings window while recording.
@Observable
private final class Recorder {
    private(set) var row: Int?
    /// What was pressed so far.
    private(set) var heard: String?
    private(set) var problem: String?
    @ObservationIgnored private var recorder = ShortcutRecorder()
    @ObservationIgnored private var monitor: Any?

    func start(_ row: Int, done: @escaping (ShortcutRecorder.Recording?) -> Void) {
        self.row = row
        heard = nil
        problem = nil
        recorder = ShortcutRecorder()
        recorder.onChange = { [weak self] in self?.heard = $0.sequence.display }
        recorder.onFinish = { [weak self] in
            switch $0 {
            case .success(let r): done(r)
            case .failure(let e):
                self?.heard = nil
                self?.problem = e.localizedDescription
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            // Escape alone gives up.
            if event.type == .keyDown, event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) {
                done(nil)
            } else {
                self.recorder.handle(event)
            }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recorder.reset()
        row = nil
        heard = nil
        problem = nil
    }
}
