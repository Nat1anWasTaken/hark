import Foundation

/// Requests to speech services.
public enum HTTP {
    /// No cookies and no cache: replies are never worth keeping.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": "Hark"]
        return URLSession(configuration: c)
    }()

    public static func request(_ url: String, method: String = "GET", bearer: String? = nil, headers: [String: String] = [:]) throws -> URLRequest {
        guard let u = URL(string: url), u.host() != nil else { throw STTError("網址不正確：\(url)") }
        var r = URLRequest(url: u)
        r.httpMethod = method
        if let bearer { r.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    public static func post(_ url: String, json: JSON, bearer: String? = nil, headers: [String: String] = [:]) throws -> URLRequest {
        var r = try request(url, method: "POST", bearer: bearer, headers: headers)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = json.data
        return r
    }

    /// Send, and fail on any status but 2xx with the server's own message.
    @discardableResult public static func send(_ r: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw StatusError(status, String(decoding: data, as: UTF8.self)) }
        return data
    }

    public static func json(_ r: URLRequest) async throws -> JSON {
        let data = try await send(r)
        do { return try JSON(parsing: data) } catch { throw STTError("伺服器的回應看不懂。") }
    }

    /// A query string added to a URL. Values are escaped for a query, `+` and
    /// all.
    public static func url(_ base: String, _ query: [(String, String)]) -> String {
        guard !query.isEmpty else { return base }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        return base + (base.contains("?") ? "&" : "?") + query.map { "\(esc($0))=\(esc($1))" }.joined(separator: "&")
    }
}

/// A reply with a failing status.
public struct StatusError: LocalizedError, Equatable {
    public var status: Int
    public var message: String

    public init(_ status: Int, _ body: String) {
        self.status = status
        message = Self.message(in: body)
    }

    public var errorDescription: String? {
        let hint = switch status {
        case 401, 403: "，請檢查 API key"
        case 402: "，額度可能用完了"
        case 429: "，請求太頻繁"
        default: ""
        }
        return "HTTP \(status)\(hint)" + (message.isEmpty ? "" : "（\(message)）")
    }

    /// Services put the message in different places.
    static func message(in body: String) -> String {
        if let v = try? JSON(parsing: body) {
            let places = [v["error"]["message"], v["err_msg"], v["error"], v["message"], v["detail"], v["detail"]["message"], v["reason"], v["title"]]
            if let m = places.lazy.compactMap(\.string).first { return m.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        // An error page has nothing to say that the status doesn't.
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("<") ? "" : String(text.prefix(200))
    }
}

/// A form upload.
public struct Multipart: Sendable {
    private let boundary = "hark-\(UUID().uuidString)"
    private var body = Data()
    /// The text parts so far, for tests.
    public private(set) var texts: [String: [String]] = [:]

    public init() {}

    public mutating func add(_ name: String, _ value: String) {
        texts[name, default: []].append(value)
        part("name=\"\(name)\"", nil, Data(value.utf8))
    }

    public mutating func add(_ name: String, file: String, type: String, _ data: Data) {
        part("name=\"\(name)\"; filename=\"\(file)\"", type, data)
    }

    private mutating func part(_ disposition: String, _ type: String?, _ data: Data) {
        var head = "--\(boundary)\r\nContent-Disposition: form-data; \(disposition)\r\n"
        if let type { head += "Content-Type: \(type)\r\n" }
        body.append(Data((head + "\r\n").utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    public func apply(to r: inout URLRequest) {
        r.httpMethod = "POST"
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body + Data("--\(boundary)--\r\n".utf8)
    }
}
