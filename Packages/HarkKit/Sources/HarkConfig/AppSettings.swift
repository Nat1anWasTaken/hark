import Foundation
import Hotkeys
import STTCore

/// What the settings screen changes, in `settings.json`. API keys are not in
/// here; they're in the Keychain.
public struct AppSettings: Codable, Sendable, Equatable {
    public struct Speech: Codable, Sendable, Equatable {
        public var provider = "apple"
        /// Settings of each provider, by its id.
        public var providers: [String: Settings] = [:]
        /// Turn simplified characters into traditional ones.
        public var traditional = false

        public init() {}
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? provider
            providers = try c.decodeIfPresent([String: Settings].self, forKey: .providers) ?? providers
            traditional = try c.decodeIfPresent(Bool.self, forKey: .traditional) ?? traditional
        }
    }

    /// Tidying up what was said with a language model.
    public struct Polish: Codable, Sendable, Equatable {
        public var isOn = false
        public var service = "groq"
        /// Settings of each service, by its id.
        public var services: [String: Settings] = [:]
        /// Names and terms to spell right.
        public var words: [String] = []
        public var instructions = ""

        public init() {}
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isOn = try c.decodeIfPresent(Bool.self, forKey: .isOn) ?? isOn
            service = try c.decodeIfPresent(String.self, forKey: .service) ?? service
            services = try c.decodeIfPresent([String: Settings].self, forKey: .services) ?? services
            words = try c.decodeIfPresent([String].self, forKey: .words) ?? words
            instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? instructions
        }
    }

    public var defaultProfile = Template.defaultProfile
    /// A `BarPosition` by name. Text, so that a name this version doesn't
    /// know can't make the whole file unreadable.
    public var barPosition = "center"
    /// How tall the bar may get, in points.
    public var barMaxHeight = 560.0
    public var speech = Speech()
    public var polish = Polish()
    /// Press ⌥Space to open the bar; keep it down to talk.
    public var shortcuts = [
        Shortcut(keys: "option+space", action: .open),
        Shortcut(keys: "option+space", hold: true, action: .talk),
    ]

    public init() {}
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultProfile = try c.decodeIfPresent(String.self, forKey: .defaultProfile) ?? defaultProfile
        barPosition = try c.decodeIfPresent(String.self, forKey: .barPosition) ?? barPosition
        barMaxHeight = try c.decodeIfPresent(Double.self, forKey: .barMaxHeight) ?? barMaxHeight
        speech = try c.decodeIfPresent(Speech.self, forKey: .speech) ?? speech
        polish = try c.decodeIfPresent(Polish.self, forKey: .polish) ?? polish
        shortcuts = try c.decodeIfPresent([Shortcut].self, forKey: .shortcuts) ?? shortcuts
    }

    public static var url: URL { ProfileStore.home.appending(path: "settings.json") }

    /// Missing settings are the defaults. Broken ones are too, but only once
    /// the file has been copied aside, so that saving can't lose it.
    /// - Returns: also why nothing may be saved over what's there, if so.
    public static func load(from url: URL = url) -> (settings: AppSettings, blocked: String?) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return (AppSettings(), nil)
        } catch {
            return (AppSettings(), "無法讀取 settings.json，所以變更不會儲存：\(error.localizedDescription)")
        }
        let d = JSONDecoder()
        d.allowsJSON5 = true
        if let s = try? d.decode(AppSettings.self, from: data) { return (s, nil) }
        for n in 1...99 {
            let copy = url.appendingPathExtension(n == 1 ? "bak" : "bak\(n)")
            if (try? Data(contentsOf: copy)) == data { return (AppSettings(), nil) }
            guard !FileManager.default.fileExists(atPath: copy.path) else { continue }
            if (try? data.write(to: copy, options: .withoutOverwriting)) != nil { return (AppSettings(), nil) }
            break
        }
        return (AppSettings(), "settings.json 的內容有誤，而且無法備份，所以變更不會儲存。")
    }

    public func save(to url: URL = url) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var clean = self
        for id in clean.speech.providers.keys { clean.speech.providers[id]?.values[Field.apiKey] = nil }
        for id in clean.polish.services.keys { clean.polish.services[id]?.values[Field.apiKey] = nil }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(clean).write(to: url.resolvingSymlinksInPath(), options: .atomic)
    }
}
