import Foundation

/// One choice in a list: what's stored, and what's shown.
public struct Choice: Sendable, Equatable, Hashable, Identifiable {
    public var value: String
    public var label: String
    public var id: String { value }

    public init(_ value: String, _ label: String? = nil) {
        self.value = value
        self.label = label ?? value
    }
}

/// A setting of a provider. Providers only describe their settings; the
/// settings screen draws all of them the same way.
public struct Field: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// The API key. It lives in the Keychain, never in the settings file.
        case secret
        case text(default: String, placeholder: String)
        case toggle(default: Bool)
        case int(default: Int, range: ClosedRange<Int>, step: Int)
        case double(default: Double, range: ClosedRange<Double>, step: Double)
        /// - Parameters:
        ///   - custom: allows a value that isn't in the list.
        ///   - source: the list can be refreshed with `fetchOptions(source)`.
        case select(default: String, options: [Choice], custom: Bool, source: String?)
        /// A list of words, edited as comma-separated text.
        case tags(placeholder: String)
    }

    public var key: String
    public var label: String
    public var help: String
    public var kind: Kind
    public var id: String { key }

    public init(_ key: String, _ label: String, _ help: String, _ kind: Kind) {
        self.key = key
        self.label = label
        self.help = help
        self.kind = kind
    }

    public static let apiKey = "api_key"

    public static func secret(help: String = "") -> Field { Field(apiKey, "API key", help, .secret) }

    public static func text(_ key: String, _ label: String, _ help: String, default d: String = "", placeholder: String = "") -> Field {
        Field(key, label, help, .text(default: d, placeholder: placeholder))
    }

    public static func toggle(_ key: String, _ label: String, _ help: String, default d: Bool) -> Field {
        Field(key, label, help, .toggle(default: d))
    }

    public static func int(_ key: String, _ label: String, _ help: String, default d: Int, _ range: ClosedRange<Int>, step: Int) -> Field {
        Field(key, label, help, .int(default: d, range: range, step: step))
    }

    public static func double(_ key: String, _ label: String, _ help: String, default d: Double, _ range: ClosedRange<Double>, step: Double) -> Field {
        Field(key, label, help, .double(default: d, range: range, step: step))
    }

    public static func select(
        _ key: String, _ label: String, _ help: String, default d: String, _ options: [Choice], custom: Bool = false, source: String? = nil
    ) -> Field {
        Field(key, label, help, .select(default: d, options: options, custom: custom, source: source))
    }

    public static func tags(_ key: String, _ label: String, _ help: String, placeholder: String = "") -> Field {
        Field(key, label, help, .tags(placeholder: placeholder))
    }

    var defaultValue: JSON {
        switch kind {
        case .secret: ""
        case .text(let d, _): .string(d)
        case .toggle(let d): .bool(d)
        case .int(let d, _, _): .int(d)
        case .double(let d, _, _): .double(d)
        case .select(let d, _, _, _): .string(d)
        case .tags: []
        }
    }

    func accepts(_ v: JSON) -> Bool {
        switch (kind, v) {
        case (.secret, .string), (.text, .string), (.select, .string), (.toggle, .bool), (.int, .int), (.tags, .array): true
        case (.double, .double), (.double, .int): true
        default: false
        }
    }
}

/// A provider's settings by field key.
public struct Settings: Sendable, Equatable, Codable {
    public var values: [String: JSON]

    public init(_ values: [String: JSON] = [:]) { self.values = values }
    public init(from decoder: any Decoder) throws { values = try decoder.singleValueContainer().decode([String: JSON].self) }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(values)
    }

    public subscript(key: String) -> JSON {
        get { values[key] ?? .null }
        set { values[key] = newValue }
    }

    public func string(_ key: String) -> String { self[key].string ?? "" }
    /// Without surrounding blanks, or nil if there is nothing else.
    public func text(_ key: String) -> String? {
        let s = string(key).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
    public func bool(_ key: String) -> Bool { self[key].bool ?? false }
    public func int(_ key: String) -> Int { self[key].int ?? 0 }
    public func double(_ key: String) -> Double { self[key].double ?? 0 }
    public func list(_ key: String) -> [String] {
        (self[key].array ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public static func parseTags(_ text: String) -> JSON {
        JSON(text.split(whereSeparator: { ",，、\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Add what's missing and replace values of the wrong type.
    mutating func fill(_ fields: [Field]) {
        for f in fields where !f.accepts(self[f.key]) { self[f.key] = f.defaultValue }
    }
}
