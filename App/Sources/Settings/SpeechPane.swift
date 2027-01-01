import HarkConfig
import STTCore
import STTProviders
import SwiftUI

/// SwiftUI has a `Settings` too.
typealias Settings = STTCore.Settings

struct SpeechPane: View {
    @Bindable var model: SettingsModel

    private var provider: (any STTProvider)? { Providers.find(model.settings.speech.provider) }

    var body: some View {
        Form {
            Section {
                Picker("服務", selection: $model.settings.speech.provider) {
                    ForEach(Providers.all, id: \.id) { p in
                        Text(p.name).tag(p.id)
                        if p.mode == .local { Divider() }
                    }
                }
                Toggle("把簡體字轉成繁體", isOn: $model.settings.speech.traditional)
            } footer: {
                switch provider?.mode {
                case .local: Text(model.settings.polish.isOn ? "聲音不會離開這台 Mac，但辨識出的文字會送到「潤飾」選的服務。" : "聲音不會離開這台 Mac。")
                case .chunked: Text("說到停頓時才會送出辨識，文字會比較慢出現。")
                default: EmptyView()
                }
            }
            if let provider {
                ProviderFields(provider: provider, settings: Binding {
                    provider.filled(model.settings.speech.providers[provider.id] ?? Settings())
                } set: {
                    model.settings.speech.providers[provider.id] = provider.filled($0)
                })
                .id(provider.id)
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsWindow.paneWidth, height: 560)
    }
}

/// The settings a service describes, whatever they are.
struct ProviderFields: View {
    private enum Check: Equatable { case idle, checking, works, failed(String) }

    let provider: any Configurable
    @Binding var settings: Settings
    @State private var key = ""
    /// The key as last read or stored. It may be shown in two places, and one
    /// that wasn't touched must not put the old key back.
    @State private var stored = ""
    @State private var check = Check.idle
    @State private var fetched: [String: [Choice]] = [:]
    @State private var problem: String?

    var body: some View {
        Section {
            ForEach(provider.fields(settings)) { field in
                VStack(alignment: .leading, spacing: 4) {
                    control(field)
                    if !field.help.isEmpty { Text(field.help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .onAppear { stored = Keychain.key(for: provider.id) ?? ""; key = stored }
        .onDisappear { storeKey() }
    }

    @ViewBuilder private func control(_ f: Field) -> some View {
        switch f.kind {
        case .secret:
            LabeledContent(f.label) {
                HStack {
                    SecureField("", text: $key, prompt: Text(provider.environmentKey.map { "未填時使用 \($0)" } ?? "")).labelsHidden().onSubmit { storeKey() }
                    Button("測試") { Task { await test() } }.disabled(check == .checking)
                    switch check {
                    case .idle: EmptyView()
                    case .checking: ProgressView().controlSize(.small)
                    case .works: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("可以使用")
                    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("無法使用")
                    }
                }
            }
            if case .failed(let m) = check { Text(m).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        case .text(_, let placeholder):
            TextField(f.label, text: string(f.key), prompt: Text(placeholder))
        case .toggle:
            Toggle(f.label, isOn: Binding { settings.bool(f.key) } set: { settings[f.key] = .bool($0) })
        case .int(_, let range, let step):
            Stepper(value: Binding { settings.int(f.key) } set: { settings[f.key] = .int($0) }, in: range, step: step) {
                LabeledContent(f.label) { Text(settings.int(f.key), format: .number.grouping(.never)).monospacedDigit() }
            }
        case .double(_, let range, let step):
            Stepper(value: Binding { settings.double(f.key) } set: { settings[f.key] = .double($0) }, in: range, step: step) {
                LabeledContent(f.label) { Text(settings.double(f.key), format: .number.precision(.fractionLength(0...2))).monospacedDigit() }
            }
        case .tags(let placeholder):
            TagsField(label: f.label, placeholder: placeholder, tags: Binding { settings.list(f.key) } set: { settings[f.key] = JSON($0) })
        case .select(_, let options, let custom, let source):
            SelectField(label: f.label, options: fetched[f.key] ?? options, custom: custom, value: string(f.key), refresh: source.map { source in
                { await fetch(f.key, source) }
            })
        }
    }

    private func string(_ key: String) -> Binding<String> {
        Binding { settings.string(key) } set: { settings[key] = .string($0) }
    }

    private func storeKey() {
        guard provider.environmentKey != nil, key != stored else { return }
        do { try Keychain.set(key, for: provider.id); stored = key } catch { problem = error.localizedDescription }
    }

    private func ready() async -> Settings {
        storeKey()
        var s = settings
        s[Field.apiKey] = .string(await Dictation.key(for: provider))
        return s
    }

    private func test() async {
        check = .checking
        do {
            try await provider.testKey(await ready())
            check = .works
        } catch {
            check = .failed(describe(error))
        }
    }

    private func fetch(_ key: String, _ source: String) async {
        do {
            fetched[key] = try await provider.fetchOptions(source, await ready())
            problem = nil
        } catch {
            problem = describe(error)
        }
    }
}

/// A list of words typed with commas. Only taken apart when done, so a comma
/// being typed isn't swallowed.
struct TagsField: View {
    let label: String
    let placeholder: String
    @Binding var tags: [String]
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $text, prompt: Text(placeholder))
            .focused($focused)
            .onAppear { text = tags.joined(separator: ", ") }
            .onSubmit(store)
            .onChange(of: focused) { _, now in if !now { store() } }
            .onDisappear(perform: store)
    }

    private func store() {
        let new = (Settings.parseTags(text).array ?? []).compactMap(\.string)
        if new != tags { tags = new }
    }
}

/// A list to pick from, which may take other values and may be refreshed.
private struct SelectField: View {
    private static let other = "\u{0}other"

    let label: String
    let options: [Choice]
    let custom: Bool
    @Binding var value: String
    let refresh: (() async -> Void)?
    @State private var typing = false
    @State private var refreshing = false

    private var known: Bool { options.contains { $0.value == value } }

    var body: some View {
        LabeledContent(label) {
            HStack {
                if typing {
                    TextField("", text: $value, prompt: Text("輸入其他值")).labelsHidden()
                    Button("從清單選") { typing = false }
                } else {
                    Picker("", selection: Binding { value } set: { $0 == Self.other ? typing = true : (value = $0) }) {
                        if !known { Text(value.isEmpty ? "預設" : value).tag(value) }
                        ForEach(options) { Text($0.label).tag($0.value) }
                        if custom {
                            Divider()
                            Text("其他…").tag(Self.other)
                        }
                    }
                    .labelsHidden()
                }
                if let refresh {
                    Button {
                        refreshing = true
                        Task { await refresh(); refreshing = false }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .disabled(refreshing)
                        .help("更新清單")
                }
            }
        }
    }
}
