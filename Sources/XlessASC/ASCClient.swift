import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ASCErrorItem: Codable, Sendable {
    /// Where in the request the problem is: a JSON pointer into the body (`/data/attributes/name`) or a query parameter.
    public struct Source: Codable, Sendable, Equatable {
        public var pointer: String?
        public var parameter: String?
        public init(pointer: String? = nil, parameter: String? = nil) { self.pointer = pointer; self.parameter = parameter }
    }
    public var status: String?
    public var code: String?
    public var title: String?
    public var detail: String?
    public var source: Source? = nil
    public var meta: Meta? = nil

    /// Why, for an error that only says to look: the errors of the resources the refused one depends on, by path.
    /// A shape this does not know reads as none, so it never hides the error itself.
    public struct Meta: Codable, Sendable {
        public var associatedErrors: [String: [ASCErrorItem]]
        public init(associatedErrors: [String: [ASCErrorItem]] = [:]) { self.associatedErrors = associatedErrors }
        public init(from decoder: any Decoder) throws {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            associatedErrors = (try? values?.decode([String: [ASCErrorItem]].self, forKey: .associatedErrors)) ?? [:]
        }
    }

    var text: String {
        let text = [code, title, detail].compactMap { $0 }.joined(separator: ": ")
        guard let at = source?.pointer ?? source?.parameter else { return text }
        return text + " (\(at))"
    }

    /// The associated errors: `<path>: <error>` each.
    var reasons: [String] {
        (meta?.associatedErrors ?? [:]).sorted { $0.key < $1.key }.flatMap { path, errors in errors.map { "\(path): \($0.text)" } }
    }
}

public struct ASCError: Error, CustomStringConvertible, Sendable {
    public var status: Int
    public var items: [ASCErrorItem]
    /// The request that failed (method and path, never the query or a header).
    public var method: String? = nil
    public var path: String? = nil
    /// A 429's `Retry-After`, in seconds, when App Store Connect sent one.
    public var retryAfter: Int? = nil

    public init(status: Int, items: [ASCErrorItem], method: String? = nil, path: String? = nil, retryAfter: Int? = nil) {
        self.status = status; self.items = items; self.method = method; self.path = path; self.retryAfter = retryAfter
    }

    public var description: String {
        let msgs = items.map { item in
            item.reasons.isEmpty ? item.text : "\(item.text) [\(item.reasons.joined(separator: "; "))]"
        }
        return "App Store Connect HTTP \(status)" + (msgs.isEmpty ? "" : " — " + msgs.joined(separator: "; "))
    }
}

/// A response as received: what `xless api` prints.
public struct ASCResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var data: Data

    /// A header's value, by case-insensitive name.
    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public struct ASCClient: Sendable {
    let credentials: ASCCredentials
    let transport: HTTPTransport
    let baseURL: URL
    let sleep: @Sendable (Duration) async throws -> Void
    /// What the responses' `X-Rate-Limit` headers said; warns when the hourly budget is nearly spent.
    public let rateLimits: ASCRateLimitMonitor
    public static let maxAttempts = 5
    /// The issuer ID of the key in use: its App Store Connect team (provider), never secret.
    public var issuerID: String { credentials.issuerID }
    /// The longest `Retry-After` waited for. A longer one (the hourly budget is spent) fails at once, saying how long.
    static let maxRetryAfter = 60
    /// App Store Connect now and then refuses a valid key for a moment (401 NOT_AUTHORIZED a few minutes after the same
    /// key worked, with a correct clock). A signed request is tried this many more times, each with a new token, before
    /// its 401 stands: a key that is really wrong still fails within seconds.
    let unauthorizedRetries: Int
    static let unauthorizedWait = Duration.seconds(5)

    public init(credentials: ASCCredentials, transport: HTTPTransport = URLSessionTransport(),
                baseURL: URL = URL(string: "https://api.appstoreconnect.apple.com")!,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                rateLimits: ASCRateLimitMonitor = ASCRateLimitMonitor(), unauthorizedRetries: Int = 2) {
        self.credentials = credentials; self.transport = transport; self.baseURL = baseURL; self.sleep = sleep; self.rateLimits = rateLimits
        self.unauthorizedRetries = unauthorizedRetries
    }

    func get<T: Decodable>(_ path: String, query: [(String, String)] = []) async throws -> T {
        try decode(await send("GET", path, query: query, body: nil))
    }

    func post<B: Encodable, T: Decodable>(_ path: String, body: B) async throws -> T {
        try decode(await send("POST", path, query: [], body: JSONEncoder().encode(body)))
    }

    /// Single attempt, never retried: for non-idempotent creates where a retry could duplicate a scarce resource.
    func postOnce<B: Encodable, T: Decodable>(_ path: String, body: B) async throws -> T {
        try decode(await send("POST", path, query: [], body: JSONEncoder().encode(body), maxAttempts: 1))
    }

    func patch<B: Encodable, T: Decodable>(_ path: String, body: B) async throws -> T {
        try decode(await send("PATCH", path, query: [], body: JSONEncoder().encode(body)))
    }

    func delete(_ path: String) async throws {
        _ = try await send("DELETE", path, query: [], body: nil)
    }

    /// DELETE with a body: removing linkage from a to-many relationship.
    func delete<B: Encodable>(_ path: String, body: B) async throws {
        _ = try await send("DELETE", path, query: [], body: JSONEncoder().encode(body))
    }

    /// Any method on any documented path, the response as received. Non-2xx responses throw `ASCError`.
    /// `maxAttempts: 1` for a request that must not be repeated (a POST).
    func request(_ method: String, _ path: String, query: [(String, String)] = [], body: Data? = nil,
                        maxAttempts: Int = ASCClient.maxAttempts) async throws -> ASCResponse {
        let (data, response) = try await exchange(method, path, query: query, body: body, maxAttempts: maxAttempts)
        var headers: [String: String] = [:]
        for (k, v) in response.allHeaderFields { headers["\(k)"] = "\(v)" }
        return ASCResponse(status: response.statusCode, headers: headers, data: data)
    }

    /// Sends a pre-built request (e.g. upload PUTs to Apple's storage URLs) with the same retry policy and no auth header.
    func raw(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withRetry { try await transport.send(request) }
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        if T.self == ASCEmpty.self, data.isEmpty { return ASCEmpty() as! T }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func send(_ method: String, _ path: String, query: [(String, String)], body: Data?, maxAttempts: Int = ASCClient.maxAttempts) async throws -> Data {
        try await exchange(method, path, query: query, body: body, maxAttempts: maxAttempts).0
    }

    func exchange(_ method: String, _ path: String, query: [(String, String)], body: Data?, maxAttempts: Int) async throws -> (Data, HTTPURLResponse) {
        let url = url(path, query: query)
        return try await withRetry(maxAttempts: maxAttempts, method: method, path: path, signed: true) {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(try JWT.appStoreConnect(credentials))", forHTTPHeaderField: "Authorization")
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            return try await transport.send(req)
        }
    }

    /// GETs `path` and hands its body to a sink piece by piece as it arrives, never holding it whole (a report). Retried
    /// like any GET (429, 5xx, a dropped connection); each attempt writes into a fresh sink from `open`, so a retry never
    /// appends to what a failed attempt wrote. A non-2xx answer throws `ASCError`.
    func download(_ path: String, query: [(String, String)] = [], accept: String,
                         open: () throws -> @Sendable (Data) throws -> Void) async throws {
        let url = url(path, query: query)
        _ = try await withRetry(maxAttempts: Self.maxAttempts, method: "GET", path: path, signed: true) {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("Bearer \(try JWT.appStoreConnect(credentials))", forHTTPHeaderField: "Authorization")
            req.setValue(accept, forHTTPHeaderField: "Accept")
            let sink = try open()
            let (response, errorBody) = try await transport.stream(req, chunk: sink)
            return (errorBody, response)
        }
    }

    /// Sends `request` as it is (no credentials: a file on Apple's delivery network) and hands its body to a sink
    /// piece by piece, retried like `raw`; each attempt writes into a fresh sink from `open`. A non-2xx answer throws
    /// `ASCError`.
    func download(_ request: URLRequest, open: () throws -> @Sendable (Data) throws -> Void) async throws {
        _ = try await withRetry {
            let sink = try open()
            let (response, errorBody) = try await transport.stream(request, chunk: sink)
            return (errorBody, response)
        }
    }

    func url(_ path: String, query: [(String, String)]) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
            // URLComponents leaves a literal "+" alone, which servers read as a space; paging cursors can contain one.
            comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return comps.url!
    }

    /// `signed`: `op` signs each attempt with a new token, so a 401 is worth `unauthorizedRetries` more tries.
    func withRetry(maxAttempts: Int = ASCClient.maxAttempts, method: String? = nil, path: String? = nil, signed: Bool = false,
                   _ op: () async throws -> (Data, HTTPURLResponse)) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        var unauthorizedLeft = signed ? unauthorizedRetries : 0
        while true {
            attempt += 1
            let result: (Data, HTTPURLResponse)
            do { result = try await op() } catch let e as URLError {
                if attempt >= maxAttempts { throw e }
                try await sleep(.seconds(1 << (attempt - 1)))
                continue
            }
            let (data, response) = result
            if let header = response.value(forHTTPHeaderField: "X-Rate-Limit"), let limit = ASCRateLimit.parse(header) {
                rateLimits.record(limit)
            }
            if (200..<300).contains(response.statusCode) { return result }
            if response.statusCode == 401, unauthorizedLeft > 0, attempt < maxAttempts {
                unauthorizedLeft -= 1
                try await sleep(Self.unauthorizedWait)
                continue
            }
            let retryAfter = response.statusCode == 429 ? response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } : nil
            let retryable = response.statusCode == 429 || response.statusCode >= 500
            if !retryable || attempt >= maxAttempts || (retryAfter ?? 0) > Self.maxRetryAfter {
                struct Envelope: Decodable { var errors: [ASCErrorItem]? }
                let items = (try? JSONDecoder().decode(Envelope.self, from: data))?.errors ?? []
                throw ASCError(status: response.statusCode, items: items, method: method, path: path, retryAfter: retryAfter)
            }
            try await sleep(.seconds(retryAfter ?? (1 << (attempt - 1))))
        }
    }
}
