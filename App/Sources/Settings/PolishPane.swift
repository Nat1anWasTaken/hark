import HarkConfig
import Polish
import STTCore
import SwiftUI

struct PolishPane: View {
    @Bindable var model: SettingsModel

    private var service: PolishService? { PolishService.find(model.settings.polish.service) }

    var body: some View {
        Form {
            Section {
                Toggle("邊說邊潤飾", isOn: $model.settings.polish.isOn)
            } footer: {
                Text("去掉贅字、套用你說到一半的改口，並補上標點。聽寫結束後按 ⌘Z 可以換回原本說的話。辨識出的文字會送到下面的服務。")
            }
            if model.settings.polish.isOn {
                Section {
                    Picker("服務", selection: $model.settings.polish.service) {
                        ForEach(PolishService.all, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
                if let service {
                    ProviderFields(provider: service, settings: Binding {
                        service.filled(model.settings.polish.services[service.id] ?? Settings())
                    } set: {
                        model.settings.polish.services[service.id] = service.filled($0)
                    })
                    .id(service.id)
                }
                Section {
                    TagsField(label: "常用詞", placeholder: "例如 Nathan, Kubernetes", tags: $model.settings.polish.words)
                    TextField("其他要求", text: $model.settings.polish.instructions, prompt: Text("例如 中英文之間加空格"), axis: .vertical)
                        .lineLimit(2...5)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsWindow.paneWidth, height: 560)
    }
}
