import HarkConfig
import ServiceManagement
import SwiftUI

struct GeneralPane: View {
    @Bindable var model: SettingsModel
    @State private var profiles: [ProfileStore.Entry] = []
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?

    var body: some View {
        Form {
            Section {
                Picker("預設 profile", selection: $model.settings.defaultProfile) {
                    ForEach(profiles) { Text($0.name).tag($0.id) }
                    if !profiles.contains(where: { $0.id == model.settings.defaultProfile }) {
                        Text("\(model.settings.defaultProfile)（找不到）").tag(model.settings.defaultProfile)
                    }
                }
            } footer: {
                Text("送出後由這個 profile 執行。")
            }
            Section {
                Toggle("登入時啟動", isOn: $opensAtLogin)
                if let loginProblem { Text(loginProblem).foregroundStyle(.red) }
            }
            Section {
                LabeledContent("設定檔") {
                    Button("在 Finder 中顯示") { NSWorkspace.shared.open(ProfileStore.home) }
                }
                if let problem = model.problem { Text(problem).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsWindow.paneWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { profiles = model.profiles.list() }
        .onChange(of: opensAtLogin) { _, on in
            do {
                try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                loginProblem = nil
            } catch {
                loginProblem = error.localizedDescription
                opensAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }
}
