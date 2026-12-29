import Foundation

/// The session loop for services without streaming: speech is cut at pauses
/// here and each piece is sent on its own. Several can be under way at once,
/// but results come out in the order they were said.
public enum Chunked {
    public static let rate = 16_000

    /// The settings every such provider has.
    public static let fields: [Field] = [
        .int("threshold_db", "語音音量門檻（dB）", "比這個大聲才算說話。環境吵雜時可以調高。", default: -45, -70 ... -10, step: 5),
        .int("silence_ms", "停頓多久算一段（ms）", "停頓這麼久，就把前面說的送去辨識。", default: 700, 200...3000, step: 100),
        .double("max_secs", "每段最長（秒）", "一直沒有停頓時，最長多久就先送出一段。", default: 15, 3...60, step: 1),
    ]

    public static func chunker(_ s: Settings, rate: Int = rate) -> Chunker {
        Chunker(rate: rate, threshold: Double(s.int("threshold_db")), silenceMs: max(s.int("silence_ms"), 200), maxSeconds: s.double("max_secs"))
    }

    /// Whether every later clip would fail the same way (a bad key, an
    /// unknown model), rather than just this one.
    static func isFatal(_ error: any Error) -> Bool {
        // 408 and 429 are about timing, not about the request.
        if let e = error as? StatusError { return (400...404).contains(e.status) || e.status == 422 }
        return false
    }

    /// - Parameter transcribe: turns one clip, a WAV file, into text.
    public static func run(_ s: Settings, _ audio: AudioFeed, _ sink: EventSink, transcribe: @escaping @Sendable (Data) async throws -> String) async throws {
        sink.connected()
        let (clips, queue) = AsyncStream<Task<String, any Error>>.makeStream()
        let uploads = Locked<[Task<String, any Error>]>([])
        defer { uploads.with { $0 }.forEach { $0.cancel() } }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var chunker = chunker(s)
                func send(_ samples: [Int16]) {
                    let file = wav(samples, rate: rate)
                    let upload = Task { try await transcribe(file) }
                    uploads.with { $0.append(upload) }
                    queue.yield(upload)
                }
                while let chunk = await audio.next() {
                    if let clip = chunker.push(chunk) { send(clip) }
                }
                if !Task.isCancelled, let clip = chunker.flush() { send(clip) }
                queue.finish()
            }
            group.addTask {
                // In order, however long each one takes.
                for await clip in clips {
                    do {
                        sink.final(try await withTaskCancellationHandler { try await clip.value } onCancel: { clip.cancel() })
                    } catch {
                        if isFatal(error) { throw error }
                        try Task.checkCancellation()
                        sink.warning(describe(error))
                    }
                }
            }
            do {
                // Not `waitForAll`, which would go on recording and uploading
                // until the end after one of them failed.
                while try await group.next() != nil {}
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }
}
