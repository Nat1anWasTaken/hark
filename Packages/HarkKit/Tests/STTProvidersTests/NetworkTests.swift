import Foundation
import STTCore
import Testing
@testable import STTProviders

/// Whether the addresses still exist, asked of the real services with a fake
/// key. Off unless wanted: `HARK_NETWORK_TESTS=1 swift test --filter NetworkTests`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HARK_NETWORK_TESTS"] != nil), .timeLimit(.minutes(2)))
struct NetworkTests {
    /// Whether this is the service turning down the key, and not something
    /// else going wrong on the way.
    static func turnsDownKey(_ error: any Error) -> Bool {
        switch error {
        // Google answers 400 and AssemblyAI 404, with the reason in words. Any
        // other 404 is an address that's gone.
        case let e as StatusError: [401, 403].contains(e.status) || [400, 404].contains(e.status) && e.message.localizedCaseInsensitiveContains("key")
        case is URLError: false
        // The words of services that check the key once connected.
        default: ["key", "auth"].contains { error.localizedDescription.localizedCaseInsensitiveContains($0) }
        }
    }

    @Test func keyChecksRejectFakeKeys() async {
        let answers = await inOrder(Providers.all.filter(\.needsKey)) { p in
            var s = p.filled(Settings())
            s["api_key"] = "invalid-key-for-testing"
            s["region"] = p.id == "azure" ? "eastus" : ""
            do {
                try await p.testKey(s)
                return (p.id, "accepted?!", false)
            } catch {
                return (p.id, describe(error), Self.turnsDownKey(error))
            }
        }
        for (id, answer, ok) in answers {
            print("\(ok ? "ok " : "BAD") \(id): \(answer)")
            #expect(ok, "\(id): \(answer)")
        }
    }

    /// A fake key must be turned down, or, where the key is only checked
    /// after connecting, get a connection. Never a 404.
    @Test func streamingEndpointsExist() async {
        let answers = await inOrder(Self.endpoints) { e in
            do {
                let socket = try await WebSocket.connect(e.url, headers: e.headers)
                return (e.url, "connected, then: \(await Self.reply(socket, to: e.hello))", true)
            } catch {
                let status = (error as? StatusError)?.status ?? 0
                return (e.url, describe(error), (400..<410).contains(status) && status != 404)
            }
        }
        for (url, answer, ok) in answers {
            print("\(ok ? "ok " : "BAD") \(url): \(answer)")
            #expect(ok, "\(url): \(answer)")
        }
    }

    /// What a service that checks the key later has to say. Only for reading.
    private static func reply(_ socket: WebSocket, to hello: JSON?) async -> String {
        let limit = Task {
            try await Task.sleep(for: .seconds(5))
            socket.close()
        }
        defer {
            limit.cancel()
            socket.close()
        }
        do {
            if let hello { try await socket.send(.json(hello)) }
            return String(try await socket.receive().prefix(200))
        } catch {
            return describe(error)
        }
    }

    private struct Endpoint {
        var url: String
        var headers: [String: String] = [:]
        /// Sent once connected, where the service waits for it.
        var hello: JSON?
    }

    private static let endpoints = [
        Endpoint(url: "wss://api.deepgram.com/v1/listen", headers: ["Authorization": "Token x"]),
        Endpoint(url: "wss://api.deepgram.com/v2/listen?model=flux-general-en&encoding=linear16&sample_rate=16000", headers: ["Authorization": "Token x"]),
        Endpoint(
            url: "wss://stt-rt.soniox.com/transcribe-websocket", headers: ["Authorization": "Bearer x"],
            hello: ["model": "stt-rt-v6", "audio_format": "pcm_s16le", "sample_rate": 16000, "num_channels": 1]
        ),
        Endpoint(url: "wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live&audio_format=pcm_16000", headers: ["xi-api-key": "x"]),
        Endpoint(url: "wss://api.rev.ai/speechtotext/v1/stream?access_token=x&content_type=audio/x-raw;layout=interleaved;rate=16000;format=S16LE;channels=1"),
        Endpoint(url: "wss://api.x.ai/v1/stt?model=grok-voice-transcribe-2.0", headers: ["Authorization": "Bearer x"]),
        Endpoint(url: "wss://api.mistral.ai/v1/audio/transcriptions/realtime?model=voxtral-mini-transcribe-realtime-3", headers: ["Authorization": "Bearer x"]),
        Endpoint(
            url: "wss://api.cartesia.ai/stt/turns/websocket?model=ink-2&encoding=pcm_s16le&sample_rate=16000&cartesia_version=2026-08-14",
            headers: ["X-API-Key": "x"]
        ),
        Endpoint(
            url: "wss://api.inworld.ai/stt/v1/transcribe:streamBidirectional", headers: ["Authorization": "Basic eDp4"],
            hello: ["transcribeConfig": ["modelId": "inworld/inworld-stt-1"]]
        ),
        Endpoint(url: "wss://api.meta.ai/v1/asr/realtime", hello: [
            "authorization": ["accessToken": "Bearer x"], "audioEncoding": "PCM_16KHZ", "model": "muse-voice-transcribe-1.0", "mode": "DIARIZATION",
        ]),
        Endpoint(url: "wss://dashscope-intl.aliyuncs.com/api-ws/v1/inference", headers: ["Authorization": "Bearer x"]),
        Endpoint(url: "wss://api.openai.com/v1/realtime?intent=transcription", headers: ["Authorization": "Bearer x"]),
    ]
}

/// All at the same time, with the results in the order of the items.
private func inOrder<T: Sendable, R: Sendable>(_ items: [T], _ work: @escaping @Sendable (T) async -> R) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        for (i, item) in items.enumerated() { group.addTask { (i, await work(item)) } }
        var results: [(Int, R)] = []
        for await r in group { results.append(r) }
        return results.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
