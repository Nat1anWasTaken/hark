import HarkConfig
import Launch
import SwiftUI

struct ProfilesPane: View {
    let model: SettingsModel
    @State private var entries: [ProfileStore.Entry] = []
    @State private var selection: String?
    @State private var deleting = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(entries, selection: $selection) { e in
                    HStack {
                        Text(e.name)
                        if case .failure = e.result {
                            Spacer()
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).help("無法讀取")
                        }
                    }
                }
                .listStyle(.inset)
                Divider()
                HStack(spacing: 0) {
                    Button { add() } label: { Image(systemName: "plus").frame(width: 24, height: 20) }.help("新增 profile")
                    Button { deleting = true } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                        .disabled(selection == nil || entries.count < 2).help("刪除 profile")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(4)
            }
            .frame(width: 190)
            Divider()
            if let e = entries.first(where: { $0.id == selection }) {
                switch e.result {
                case .success(let p): ProfileEditor(model: model, id: e.id, saved: p) { reload() }.id(e.id)
                case .failure(let error): broken(e.id, error)
                }
            } else {
                Text("選一個 profile").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: SettingsWindow.paneWidth, height: 520)
        .onAppear {
            reload()
            selection = entries.contains { $0.id == model.settings.defaultProfile } ? model.settings.defaultProfile : entries.first?.id
        }
        // Back from the editor, perhaps with changes.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
        .confirmationDialog("要刪除「\(entries.first { $0.id == selection }?.name ?? "")」嗎？", isPresented: $deleting) {
            Button("移到垃圾桶", role: .destructive) { delete() }
        }
    }

    private func reload() { entries = model.profiles.list() }

    private func add() {
        let id = model.profiles.newID(for: "new")
        try? model.profiles.save(Profile(name: "新的 profile", run: "claude -- \"$PROMPT\"", openWith: Opener.preferred.command), as: id)
        reload()
        selection = id
    }

    private func delete() {
        guard let id = selection else { return }
        try? model.profiles.delete(id)
        reload()
        selection = entries.first?.id
        if model.settings.defaultProfile == id, let next = selection { model.settings.defaultProfile = next }
    }

    private func broken(_ id: String, _ error: LaunchError) -> some View {
        VStack(spacing: 12) {
            Text(error.message).multilineTextAlignment(.center).textSelection(.enabled)
            Button("在編輯器中開啟") { NSWorkspace.shared.open(model.profiles.url(id)) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ProfileEditor: View {
    /// Where the output goes.
    private enum Place: Hashable { case bar, acp, opener(String), custom }

    let model: SettingsModel
    let id: String
    let saved: Profile
    let onSave: () -> Void
    @State private var draft: Profile
    @State private var place: Place
    @State private var problem: String?
    @State private var losingComments = false

    init(model: SettingsModel, id: String, saved: Profile, onSave: @escaping () -> Void) {
        self.model = model
        self.id = id
        self.saved = saved
        self.onSave = onSave
        _draft = State(initialValue: saved)
        _place = State(initialValue: Self.place(of: saved))
    }

    private static func place(of p: Profile) -> Place {
        if p.protocol == .acp { return .acp }
        guard p.opensElsewhere, let o = p.openWith else { return .bar }
        return Opener.available.contains { $0.command == o } ? .opener(o) : .custom
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名稱", text: $draft.name)
                LabeledContent("工作目錄") {
                    HStack {
                        TextField("", text: $draft.cwd).labelsHidden()
                        Button("選擇…") { chooseFolder() }
                    }
                }
                Picker("顯示在", selection: $place) {
                    Text("Hark").tag(Place.bar)
                    Text("Hark（ACP）").tag(Place.acp)
                    Divider()
                    ForEach(Opener.available) { Text($0.name).tag(Place.opener($0.command)) }
                    Divider()
                    Text("自訂…").tag(Place.custom)
                }
                if place == .acp {
                    Picker(selection: Binding { draft.sessionTimeout ?? 0 } set: { draft.sessionTimeout = $0 == 0 ? nil : $0 }) {
                        Text("每次都是新對話").tag(0)
                        Divider()
                        ForEach(timeouts, id: \.self) { Text(Self.duration($0)).tag($0) }
                    } label: {
                        Text("沿用對話")
                        Text("從最後一則訊息算起，超過時間就開新對話。")
                    }
                }
                if place == .custom {
                    TextField("開啟指令", text: Binding { draft.openWith ?? "" } set: { draft.openWith = $0 })
                        .font(.body.monospaced())
                }
                Section {
                    TextEditor(text: $draft.run)
                        .font(.body.monospaced())
                        .frame(minHeight: 120)
                        .autocorrectionDisabled()
                } header: {
                    Text("指令")
                } footer: {
                    Text(place == .acp ? "啟動 ACP agent 的指令，prompt 會另外傳送。其他訊息請輸出到 stderr。"
                        : place == .custom ? "用 bash 執行。prompt 在 \"$PROMPT\"，要開啟的檔案在 \"$COMMAND\"，兩個都要保留雙引號。"
                        : "用 bash 執行。prompt 在 \"$PROMPT\"，記得保留雙引號。")
                }
                Section {
                    TextEditor(text: Binding { draft.placeholder ?? "" } set: { draft.placeholder = $0.isEmpty ? nil : $0 })
                        .font(.body.monospaced())
                        .frame(minHeight: 60)
                        .autocorrectionDisabled()
                } header: {
                    Text("輸入框提示")
                } footer: {
                    Text("每次打開 Hark 都會執行，輸出的第一行會顯示在空白的輸入框裡。沒有輸出就顯示預設文字。可以使用 $HARK_PROFILE、$HARK_PROFILE_NAME"
                        + (place == .acp && draft.sessionTimeout ?? 0 > 0
                            ? "、$HARK_RESUMING（會沿用對話時是 1，否則是空的），以及上一個對話的 $HARK_CONVERSATION_ID、$HARK_CONVERSATION_TITLE、$HARK_CONVERSATION_DATE（Unix 時間）。"
                            : "。"))
                }
                Section {
                    TextField("Shell", text: Binding { draft.shell ?? "" } set: { draft.shell = $0.isEmpty ? nil : $0 }, prompt: Text("/bin/bash"))
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button("在編輯器中開啟") { NSWorkspace.shared.open(model.profiles.url(id)) }
                if let problem { Text(problem).foregroundStyle(.red).lineLimit(2).help(problem) }
                Spacer()
                Button("試試看") { check { model.tryOut($0) } }
                Button("儲存") { check { _ in model.profiles.hasComments(id) ? losingComments = true : save() } }
                    .keyboardShortcut("s")
                    .buttonStyle(.borderedProminent)
                    .disabled(draft == saved)
            }
            .padding(12)
        }
        .onChange(of: place) { _, new in
            draft.protocol = new == .acp ? .acp : nil
            // One that already uses ACP keeps what its file says, even if that's nothing.
            draft.sessionTimeout = new != .acp ? nil : saved.protocol == .acp ? saved.sessionTimeout : Profile.defaultSessionTimeout
            switch new {
            case .bar, .acp: draft.openWith = nil
            case .opener(let command): draft.openWith = command
            case .custom: draft.openWith = draft.openWith ?? Opener.preferred.command
            }
        }
        // Changed outside: show what's there now unless something is unsaved.
        .onChange(of: saved) { old, new in
            guard draft == old else { return }
            draft = new
            place = Self.place(of: new)
        }
        .confirmationDialog("儲存會移除檔案裡的註解。", isPresented: $losingComments) {
            Button("儲存") { save() }
            Button("改用編輯器") { NSWorkspace.shared.open(model.profiles.url(id)) }
        }
    }

    /// With whatever the file says, if that's something else.
    private var timeouts: [Int] {
        Set([5, 10, 30, 60, 180, 720, 1440] + [draft.sessionTimeout ?? 0]).filter { $0 > 0 }.sorted()
    }

    private static func duration(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60) 小時" : "\(minutes) 分鐘"
    }

    private func check(_ then: (Profile) -> Void) {
        do {
            try draft.validate()
            problem = nil
            then(draft)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func save() {
        do {
            try model.profiles.save(draft, as: id)
            onSave()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = URL(filePath: (draft.cwd as NSString).expandingTildeInPath)
        if p.runModal() == .OK, let url = p.url { draft.cwd = (url.path as NSString).abbreviatingWithTildeInPath }
    }
}
