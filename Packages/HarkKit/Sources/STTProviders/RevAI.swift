import Foundation
import STTCore

/// Rev.ai streaming. Everything is set in the URL, the key too; results are
/// made of words and punctuation marks.
struct RevAI: STTProvider {
    let id = "revai"
    let name = "Rev.ai"
    let environmentKey: String? = "REVAI_ACCESS_TOKEN"

    private static func isEnglish(_ s: Settings) -> Bool { ["", "en"].contains(s.string("language")) }
    private static func host(_ s: Settings) -> String { s.string("region") == "eu" ? "ec1.api.rev.ai" : "api.rev.ai" }

    func fields(_ s: Settings) -> [Field] {
        var f: [Field] = [
            .secret(),
            .select("region", "地區", "歐盟要用另外申請的歐盟帳號。", default: "", [Choice("", "美國"), Choice("eu", "歐盟")]),
            .select("language", "語言", "一次辨識一種語言。英文的設定比較多。", default: "en", Languages.list("en es fr de it pt ja ko cmn")),
        ]
        if Self.isEnglish(s) {
            f += [
                .select("priority", "優先考量", "要更快還是更準。", default: "", [Choice("", "預設"), Choice("speed", "速度"), Choice("accuracy", "準確")]),
                .toggle("remove_disfluencies", "去掉語助詞", "去掉 uh 和 um。", default: false),
                .toggle("filter_profanity", "遮蔽髒話", "", default: false),
            ]
        }
        return f + [.int("max_segment_secs", "每段最長（秒）", "最長多久就先定稿一次。0 是用服務的預設。", default: 0, 0...30, step: 5)]
    }

    func testKey(_ s: Settings) async throws {
        try await HTTP.send(HTTP.request("https://\(Self.host(s))/speechtotext/v1/account", bearer: apiKey(s)))
    }

    func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink) async throws {
        try await run(at: Self.url(s, key: apiKey(s)), audio, sink)
    }

    func run(at url: String, _ audio: AudioFeed, _ sink: EventSink) async throws {
        do {
            let socket = try await WebSocket.connect(url)
            sink.connected()
            try await socket.stream(audio, Handler(), sink)
        } catch {
            throw Self.explain(error)
        }
    }

    /// Rev.ai says what went wrong only with a close code.
    static func explain(_ error: any Error) -> any Error {
        let reasons = [
            4001: "API key 不正確。", 4002: "請求的內容有誤。", 4003: "額度用完了。",
            4029: "同時進行的連線太多。", 4013: "服務目前沒有空位，請再試一次。",
        ]
        guard let e = error as? ClosedError, let reason = reasons[e.code] else { return error }
        return STTError(reason + e.localizedDescription)
    }

    static func url(_ s: Settings, key: String) -> String {
        var q = [("access_token", key), ("content_type", "audio/x-raw;layout=interleaved;rate=16000;format=S16LE;channels=1")]
        if isEnglish(s) {
            q.append(("transcriber", "machine_v2"))
            if let priority = s.text("priority") { q.append(("priority", priority)) }
            for k in ["remove_disfluencies", "filter_profanity"] where s.bool(k) { q.append((k, "true")) }
        } else {
            q.append(("language", s.string("language")))
        }
        let longest = s.int("max_segment_secs")
        if longest > 0 { q.append(("max_segment_duration_seconds", "\(min(max(longest, 5), 30))")) }
        return HTTP.url("wss://\(host(s))/speechtotext/v1/stream", q)
    }

    struct Handler: StreamHandler {
        // The server sends the last result, then closes.
        mutating func end() -> [Frame] { [.text("EOS")] }

        mutating func message(_ text: String, _ sink: EventSink) throws -> Flow {
            let v = try JSON(parsing: text)
            switch v["type"].string {
            case "partial": sink.interim(said(v))
            case "final":
                sink.final(said(v))
                sink.interim("")
            default: break
            }
            return .more
        }

        /// Settled results carry their spaces as punctuation; the others are
        /// words alone, with nothing between them.
        func said(_ v: JSON) -> String {
            let elements = v["elements"].array ?? []
            let pieces = elements.compactMap(\.["value"].string)
            guard elements.allSatisfy({ $0["type"] == "text" }) else { return pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
            var words = Joiner()
            pieces.forEach { words.add($0) }
            return words.text
        }
    }
}
