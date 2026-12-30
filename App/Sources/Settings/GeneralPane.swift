import BarUI
import HarkConfig
import ServiceManagement
import SwiftUI

struct GeneralPane: View {
    @Bindable var model: SettingsModel
    @State private var profiles: [ProfileStore.Entry] = []
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginProblem: String?
    @State private var clearingHistory = false
    @State private var historyProblem: String?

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
                Picker("Hark 出現的位置", selection: position) {
                    Text("中間偏上").tag(BarPosition.center)
                    Divider()
                    Text("上方").tag(BarPosition.top)
                    Text("左上角").tag(BarPosition.topLeft)
                    Text("右上角").tag(BarPosition.topRight)
                    Divider()
                    Text("下方").tag(BarPosition.bottom)
                    Text("左下角").tag(BarPosition.bottomLeft)
                    Text("右下角").tag(BarPosition.bottomRight)
                }
                LabeledContent("最大高度") {
                    HStack {
                        Slider(value: maxHeight, in: BarPosition.maxHeights) { Text("最大高度") }
                            .labelsHidden()
                            .frame(width: 220)
                        Text("\(Int(maxHeight.wrappedValue)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
            } footer: {
                Text("在螢幕下方時，回覆會往上展開。超過最大高度的回覆可以捲動；螢幕較小時，高度會自動縮減。")
            }
            Section {
                Toggle("登入時啟動", isOn: $opensAtLogin)
                if let loginProblem { Text(loginProblem).foregroundStyle(.red) }
            }
            Section {
                LabeledContent("歷史紀錄") {
                    Button("清除…") { clearingHistory = true }
                        .disabled(model.history.prompts.isEmpty)
                        .confirmationDialog("要清除所有歷史紀錄嗎？", isPresented: $clearingHistory) {
                            Button("清除", role: .destructive) { clearHistory() }
                        } message: {
                            Text("清除後無法復原。")
                        }
                }
                if let historyProblem { Text(historyProblem).foregroundStyle(.red) }
            } footer: {
                Text("在輸入框按 ↑ 和 ↓ 可以找回送出過的內容。清除歷史紀錄也會清空 /resume 的對話清單。")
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

    private func clearHistory() {
        do {
            try model.history.clear()
            model.onHistoryCleared()
            historyProblem = nil
        } catch {
            historyProblem = "無法清除歷史紀錄：\(error.localizedDescription)"
        }
    }

    /// In steps of 20. Not the slider's own steps: those come with tick marks.
    private var maxHeight: Binding<CGFloat> {
        Binding {
            min(max(model.settings.barMaxHeight, BarPosition.maxHeights.lowerBound), BarPosition.maxHeights.upperBound)
        } set: {
            let height = ($0 / 20).rounded() * 20
            if height != model.settings.barMaxHeight { model.settings.barMaxHeight = height }
        }
    }

    private var position: Binding<BarPosition> {
        Binding { BarPosition(rawValue: model.settings.barPosition) ?? .center } set: { model.settings.barPosition = $0.rawValue }
    }
}
