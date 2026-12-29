import Foundation
import STTCore

/// Alibaba Cloud Model Studio (DashScope), on the task protocol shared by
/// Qwen-Audio streaming, Fun-ASR and Paraformer: `run-task`, audio, results
/// sentence by sentence, `finish-task`.
struct Alibaba: STTProvider {
    let id = "alibaba"
    let name = "Alibaba Cloud"
    let environmentKey: String? = "DASHSCOPE_API_KEY"

    private static let singapore = "dashscope-intl.aliyuncs.com"

    static func host(_ s: Settings) -> String {
        var h = s.string("host").trimmingCharacters(in: .whitespacesAndNewlines)[...]
        for scheme in ["https://", "wss://"] where h.hasPrefix(scheme) { h = h.dropFirst(scheme.count) }
        return h.split(separator: "/").first.map(String.init) ?? singapore
    }

    private static func takesTerms(_ s: Settings) -> Bool { s.string("model").hasPrefix("qwen-audio-3.1") }
    private static func takesContext(_ s: Settings) -> Bool { ["fun-asr", "qwen-audio"].contains(where: s.string("model").hasPrefix) }

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = [
            .secret(),
            .select("host", "地區", "API key 只能在自己的地區使用。也可以填工作區的主機，例如 <id>.ap-southeast-1.maas.aliyuncs.com。", default: Self.singapore, [
                Choice(Self.singapore, "新加坡（國際）"), Choice("dashscope.aliyuncs.com", "中國（北京）"),
                Choice("cn-hongkong.dashscope.aliyuncs.com", "中國（香港）"),
            ], custom: true),
            .select("model", "模型", "建議用 Qwen-Audio 3.1。Paraformer 只有北京有。", default: "qwen-audio-3.1-asr-flash-streaming", [
                Choice("qwen-audio-3.1-asr-flash-streaming", "Qwen-Audio 3.1 ASR Flash"),
                Choice("qwen-audio-3.0-asr-flash-streaming", "Qwen-Audio 3.0 ASR Flash"),
                Choice("fun-asr-realtime", "Fun-ASR Realtime"),
                Choice("paraformer-realtime-v2", "Paraformer Realtime v2（北京）"),
            ], custom: true),
            .tags("language_hints", "語言提示", "你會說的語言，例如 zh, en。留空就自動偵測。Fun-ASR 只看第一個。", placeholder: "自動（例如 zh, en）"),
            .int("max_sentence_silence", "停頓多久算一句（ms）", "停頓這麼久，前面那句就定稿。", default: 800, 200...6000, step: 100),
        ]
        if Self.takesTerms(s) {
            f.append(.tags("vocabulary", "專有名詞", "希望辨識得更準的詞和名字，用逗號分開。", placeholder: "例如 Kubernetes, 陳小明"))
        }
        if Self.takesContext(s) {
            f.append(.text("context", "情境說明", "選填。說話內容的主題，或一串用詞，最多 400 字。", placeholder: "例如 每週工程例會"))
        }
        return f
    }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://\(Self.host(s))/api/v1/models?page_size=1", bearer: apiKey(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let socket = try await WebSocket.connect("wss://\(Self.host(s))/api-ws/v1/inference", headers: ["Authorization": "Bearer \(apiKey(s))"])
        try await Self.session(socket, s, audio, sink)
    }

    /// Everything after connecting.
    static func session(_ socket: WebSocket, _ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        let task = UUID().uuidString.lowercased().replacing("-", with: "")
        try await socket.send(.json(start(s, task: task)))
        try await socket.wait { v in
            if v["header"]["event"] == "task-failed" { throw failure(v) }
            return v["header"]["event"] == "task-started"
        }
        sink.connected()
        try await socket.stream(audio, Handler(task: task), sink)
    }

    private static func failure(_ v: JSON) -> STTError {
        STTError("\(v["header"]["error_message"].string ?? "辨識失敗")（\(v["header"]["error_code"].string ?? "")）")
    }

    static func start(_ s: Settings, task: String) -> JSON {
        var p: JSON = [
            "format": "pcm",
            "sample_rate": 16000,
            "max_sentence_silence": .int(min(max(s.int("max_sentence_silence"), 200), 6000)),
        ]
        let hints = s.list("language_hints"), terms = s.list("vocabulary")
        if !hints.isEmpty { p["language_hints"] = JSON(hints) }
        if takesTerms(s), !terms.isEmpty {
            // Each word with its weight.
            p["vocabulary"] = .object(Dictionary(terms.map { ($0, 4) }) { $1 })
        }
        var input: JSON = [:]
        if takesContext(s), let context = s.text("context") {
            input["context"] = [["role": "user", "content": [["type": "input_text", "text": .string(String(context.unicodeScalars.prefix(400)))]]]]
        }
        return [
            "header": ["action": "run-task", "task_id": .string(task), "streaming": "duplex"],
            "payload": [
                "task_group": "audio", "task": "asr", "function": "recognition",
                "model": .string(s.string("model")), "parameters": p, "input": input,
            ],
        ]
    }

    struct Handler: StreamHandler {
        let task: String

        mutating func end() -> [Frame] {
            [.json(["header": ["action": "finish-task", "task_id": .string(task), "streaming": "duplex"], "payload": ["input": [:]]])]
        }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["header"]["event"].string {
            case "result-generated":
                let out = v["payload"]["output"], sentence = out["sentence"]
                if sentence.isNull || sentence["heartbeat"].bool == true { break }
                let said = (sentence["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // Qwen-Audio also sends the start of the next sentence.
                let next = (out["stash"]["text"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if sentence["sentence_end"].bool == true {
                    sink.final(said)
                    sink.interim(next)
                } else {
                    sink.interim(Joiner.join(said, next))
                }
            case "task-finished":
                sink.interim("")
                return .done
            case "task-failed": throw failure(v)
            default: break
            }
            return .more
        }
    }
}
