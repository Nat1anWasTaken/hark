import Audio
import BarUI
import Foundation
import HarkConfig
import Launch
import Polish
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
    /// Tidies up what the session hears, if that's wanted.
    private var live: LivePolish?

    init(_ bar: BarController, settings: @escaping () -> AppSettings) {
        self.bar = bar
        self.settings = settings
    }

    func set(_ on: Bool) { on ? start() : stop() }

    private func start() {
        // One still waiting for its last words has been given up on.
        session?.cancel()
        live?.cancel()
        live = nil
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
            var interim = ""
            var warning: String?
            let live = polisher { [weak self] live in self?.show(live.text, interim, speech) }
            self.live = live
            defer { live?.cancel() }
            for await event in events {
                if Task.isCancelled { return }
                switch event {
                case .connected:
                    bar.setConnecting(false)
                    bar.showStatus(nil)
                case .disconnected: bar.setConnecting(true)
                case .interim(let t):
                    interim = t
                    show(live?.text ?? text.text, t, speech)
                case .final(let t):
                    interim = ""
                    text.add(t)
                    live?.add(t)
                    show(live?.text ?? text.text, "", speech)
                case .info(let m): bar.showStatus(m)
                case .warning(let m):
                    warning = m
                    bar.showError(m)
                case .ended(let error):
                    bar.showStatus(nil)
                    if bar.isListening { bar.setListening(false) }
                    if let live, error == nil {
                        await live.finish()
                        // Another one may have begun meanwhile.
                        if Task.isCancelled { return }
                        // What was heard is still there, so it's no reason not
                        // to send it.
                        if let p = live.problem { bar.showError("這段話沒有完整潤飾：\(p)") }
                    }
                    // A piece that failed leaves a hole. Ending with it keeps
                    // the prompt from being sent before anyone has looked.
                    bar.dictationEnded(error ?? warning, heard: live.map { written($0.heard, speech) })
                }
            }
        } onCancel: {
            work.cancel()
        }
    }

    private func polisher(_ changed: @escaping (LivePolish) -> Void) -> LivePolish? {
        let p = settings().polish
        guard p.isOn else { return nil }
        guard let service = PolishService.find(p.service) else {
            bar.showError("找不到潤飾服務「\(p.service)」。請在設定裡選一個。")
            return nil
        }
        let s = service.filled(p.services[service.id] ?? Settings())
        let style = PolishStyle(words: p.words, extra: p.instructions)
        weak var made: LivePolish?
        let live = LivePolish { heard in
            var s = s
            s[Field.apiKey] = .string(await Self.key(for: service))
            return try await service.polish(heard, s, style)
        } onChange: {
            if let made { changed(made) }
        }
        made = live
        return live
    }

    private func written(_ text: String, _ speech: AppSettings.Speech) -> String {
        speech.traditional ? text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text : text
    }

    private func show(_ settled: String, _ interim: String, _ speech: AppSettings.Speech) {
        let whole = Joiner.join(settled, interim)
        bar.setDictation(finalized: written(settled, speech), volatile: written(String(whole.dropFirst(settled.count)), speech))
    }

    static func key(for provider: any Configurable) async -> String {
        guard let name = provider.environmentKey else { return "" }
        if let k = Keychain.key(for: provider.id) { return k }
        return await LoginEnvironment.shared.values()[name] ?? ""
    }
}
