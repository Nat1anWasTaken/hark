import Audio
import BarUI
import Foundation
import HarkConfig
import Launch
import STTCore
import STTProviders

/// Connects the microphone, a speech provider and the bar.
final class Dictation {
    private let bar: BarController
    private let settings: () -> AppSettings
    private var recording: Recording?
    /// The one the bar is showing. Earlier ones may still be winding down.
    private var session: Task<Void, Never>?
    private var isWanted = false

    init(_ bar: BarController, settings: @escaping () -> AppSettings) {
        self.bar = bar
        self.settings = settings
    }

    func set(_ on: Bool) { on ? start() : stop() }

    private func start() {
        // One still waiting for its last words has been given up on.
        session?.cancel()
        recording?.finish()
        recording = nil
        isWanted = true
        let speech = settings().speech
        guard let provider = Providers.find(speech.provider) else {
            bar.dictationEnded("找不到語音服務「\(speech.provider)」。請在設定裡選一個。")
            return
        }
        // Already allowed: record first and connect meanwhile, so the first
        // words aren't lost.
        if Microphone.isKnownAllowed { return record(provider, speech) }
        session = Task {
            let allowed = await Microphone.isAllowed()
            if Task.isCancelled { return }
            guard allowed else {
                bar.dictationEnded("Hark 沒有使用麥克風的權限。請到「系統設定 → 隱私權與安全性 → 麥克風」開啟。")
                return
            }
            // Let go while the system was asking.
            guard isWanted else { bar.dictationEnded(); return }
            record(provider, speech)
        }
    }

    private func record(_ provider: any STTProvider, _ speech: AppSettings.Speech) {
        let feed = AudioFeed()
        do {
            recording = try Recording(rate: provider.sampleRate, into: feed) { [bar] in bar.setLevel($0) } interrupted: { [bar] in
                bar.setListening(false)
            }
        } catch {
            bar.dictationEnded(error.localizedDescription)
            return
        }
        bar.setConnecting(true)
        session = Task { await run(provider, speech, feed) }
    }

    /// Stop recording; the session goes on until the last words are in.
    private func stop() {
        isWanted = false
        recording?.finish()
        recording = nil
    }

    private func run(_ provider: any STTProvider, _ speech: AppSettings.Speech, _ feed: AudioFeed) async {
        var s = provider.filled(speech.providers[provider.id] ?? Settings())
        s[Field.apiKey] = .string(await Self.key(for: provider))
        let (events, queue) = AsyncStream<STTEvent>.makeStream()
        let sink = EventSink { queue.yield($0) }
        let work = Task { [s] in
            await transcribe(provider, s, feed, sink)
            queue.finish()
        }
        await withTaskCancellationHandler {
            var text = Joiner()
            var warning: String?
            for await event in events {
                if Task.isCancelled { return }
                switch event {
                case .connected:
                    bar.setConnecting(false)
                    bar.showStatus(nil)
                case .disconnected: bar.setConnecting(true)
                case .interim(let t): show(text.text, t, speech)
                case .final(let t):
                    text.add(t)
                    show(text.text, "", speech)
                case .info(let m): bar.showStatus(m)
                case .warning(let m):
                    warning = m
                    bar.showError(m)
                case .ended(let error):
                    bar.showStatus(nil)
                    if bar.isListening { stop() }
                    // A piece that failed leaves a hole. Ending with it keeps
                    // the prompt from being sent before anyone has looked.
                    bar.dictationEnded(error ?? warning)
                }
            }
        } onCancel: {
            work.cancel()
        }
    }

    private func show(_ settled: String, _ interim: String, _ speech: AppSettings.Speech) {
        let whole = Joiner.join(settled, interim)
        var (a, b) = (settled, String(whole.dropFirst(settled.count)))
        if speech.traditional {
            let t = StringTransform("Hans-Hant")
            (a, b) = (a.applyingTransform(t, reverse: false) ?? a, b.applyingTransform(t, reverse: false) ?? b)
        }
        bar.setDictation(finalized: a, volatile: b)
    }

    static func key(for provider: any STTProvider) async -> String {
        guard let name = provider.environmentKey else { return "" }
        if let k = Keychain.key(for: provider.id) { return k }
        return await LoginEnvironment.shared.values()[name] ?? ""
    }
}
