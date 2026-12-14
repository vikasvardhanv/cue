//
//  CueClient.swift
//  Cue
//
//  One thin HTTP layer, used by all three targets.
//
//  Design notes that matter:
//
//  * A request that fails never throws into the keyboard's insertion path. The
//    client returns errors and the caller decides; the keyboard keeps working
//    with whatever text it already has.
//  * `X-Cue-Key` is attached only when the user typed one in settings. The
//    server treats an empty key as "open deployment".
//  * Timeouts are short. A keyboard that waits eight seconds behind a space bar
//    feels broken; two seconds and a visible retry is better.
//

import Foundation

enum CueError: LocalizedError {
    case notConfigured
    case badStatus(Int, String)
    case transport(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Cadence is not set up on this phone. Open the Cadence app."
        case .badStatus(let code, let body):
            if code == 401 { return "Cadence could not sign in to its service. Update the app." }
            if code == 429 { return "You reached this month's limit. It resets next month." }
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "The Cadence service returned \(code)." : "The Cadence service returned \(code): \(trimmed.prefix(160))"
        case .transport(let message):
            return message
        case .decoding(let message):
            return "Unexpected reply from the Cadence service: \(message)"
        }
    }
}

final class CueClient {

    static let shared = CueClient()

    private let session: URLSession
    private let agentSession: URLSession
    private let store: CueStore

    init(store: CueStore = .shared) {
        self.store = store
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        // A keyboard should never be the reason a cookie jar grows.
        config.httpCookieStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config)

        // The agent may call tools and a local model before it answers, so it
        // gets a longer leash than a draft.
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 45
        agentSession = URLSession(configuration: config)
    }

    // MARK: - Endpoints

    func capabilities() async throws -> Capabilities {
        try await get("capabilities")
    }

    func health() async throws -> HealthResponse {
        try await get("health")
    }

    func draft(_ request: DraftRequest) async throws -> DraftResponse {
        try await post("draft", body: request)
    }

    func agent(_ request: AgentRequest) async throws -> AgentResponse {
        try await send("agent", method: "POST", query: [], body: request, session: agentSession)
    }

    func vision(_ request: VisionRequest) async throws -> VisionResponse {
        try await post("vision", body: request)
    }

    func voice(_ request: VoiceRequest) async throws -> VoiceResponse {
        try await post("voice", body: request)
    }

    func proactive(_ request: ProactiveRequest) async throws -> ProactiveResponse {
        try await post("proactive", body: request)
    }

    func execute(_ request: ToolExecuteRequest) async throws -> ToolExecuteResponse {
        try await post("tools/execute", body: request)
    }

    func memory(userID: String, limit: Int = 50) async throws -> MemoryResponse {
        try await get("memory", query: [
            URLQueryItem(name: "user_id", value: userID),
            URLQueryItem(name: "limit", value: String(limit)),
        ])
    }

    func addMemory(_ request: MemoryAddRequest) async throws -> MemoryResponse {
        try await post("memory", body: request)
    }

    /// Deletes one saved fact, matched by its exact text.
    func forgetMemory(_ request: MemoryAddRequest) async throws -> MemoryResponse {
        try await post("memory/forget", body: request)
    }

    struct ConnectResponse: Decodable, Sendable {
        let url: String?
        let error: String
    }

    /// A sign-in link for one app. The user grants access in the browser.
    func connect(userID: String, toolkit: String) async throws -> ConnectResponse {
        try await post("connect", body: ["user_id": userID, "toolkit": toolkit])
    }

    struct ConnectionsResponse: Decodable, Sendable {
        let connected: [String]
        let error: String
    }

    /// Apps this user has finished signing in to.
    func connections(userID: String) async throws -> ConnectionsResponse {
        try await get("connections", query: [URLQueryItem(name: "user_id", value: userID)])
    }

    /// Removes the sign-in for one app. Returns what is still connected.
    func disconnect(userID: String, toolkit: String) async throws -> ConnectionsResponse {
        try await post("disconnect", body: ["user_id": userID, "toolkit": toolkit])
    }

    // MARK: - Plumbing

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await send(path, method: "GET", query: query, body: Optional<EmptyBody>.none)
    }

    private func post<Body: Encodable, T: Decodable>(_ path: String, body: Body) async throws -> T {
        try await send(path, method: "POST", query: [], body: body)
    }

    private struct EmptyBody: Encodable {}

    private func send<Body: Encodable, T: Decodable>(
        _ path: String,
        method: String,
        query: [URLQueryItem],
        body: Body?,
        session: URLSession? = nil
    ) async throws -> T {
        let session = session ?? self.session
        guard var components = store.baseURL.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else {
            throw CueError.notConfigured
        }
        // Preserve any path the user already put on the base URL (for example a
        // reverse proxy at /cue) and append the endpoint.
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/" + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw CueError.notConfigured }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try CueStore.encoder.encode(body)
            } catch {
                throw CueError.decoding("could not encode request: \(error.localizedDescription)")
            }
        }
        let key = store.apiKey
        if !key.isEmpty {
            request.setValue(key, forHTTPHeaderField: "X-Cadence-Key")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CueError.transport(Self.readable(error))
        }

        guard let http = response as? HTTPURLResponse else {
            throw CueError.transport("No HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw CueError.badStatus(http.statusCode, text)
        }

        do {
            return try CueStore.decoder.decode(T.self, from: data)
        } catch {
            throw CueError.decoding(error.localizedDescription)
        }
    }

    private static func readable(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch ns.code {
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost:
            return "Cadence cannot reach its service right now."
        case NSURLErrorTimedOut:
            return "Cadence took too long to answer."
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            return "No network connection."
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return "Cadence needs a secure connection."
        default:
            return error.localizedDescription
        }
    }
}
