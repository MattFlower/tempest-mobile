import Foundation

/// Reading and answering one agent: what the agent screen needs of a Mac.
/// `CompanionClient` is the real one; tests script another.
public protocol AgentAPI: Sendable {
    /// `GET /v1/agents/{id}/screen`. With `since`, the `version` of the
    /// last answer, an unchanged screen comes back with no text.
    func screen(agent: String, since: String?) async throws -> AgentScreen
    /// `GET /v1/agents/{id}/history`: the screen and up to `lines` above it
    /// (300 when nil). Asked for, never polled.
    func history(agent: String, lines: Int?) async throws -> AgentHistory
    /// `POST /v1/agents/{id}/send`: types a message and presses Enter.
    func send(agent: String, _ request: SendRequest) async throws -> InputReply
    /// `POST /v1/agents/{id}/keys`: presses one named key.
    func press(agent: String, _ request: KeyRequest) async throws -> InputReply
    /// `POST /v1/agents/{id}/interrupt`: presses Esc until it stops working.
    func interrupt(agent: String, _ request: InterruptRequest) async throws -> InputReply
    /// `POST /v1/agents/{id}/seen`: that turn, and those before it, were
    /// looked at.
    func seen(agent: String, turn: UInt64) async throws -> SeenReply
}

extension CompanionClient: AgentAPI {
    private static func path(_ agent: String, _ what: String, query: [URLQueryItem] = []) -> String
    {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        let id = agent.addingPercentEncoding(withAllowedCharacters: allowed) ?? agent
        var path = "/v1/agents/\(id)/\(what)"
        if !query.isEmpty {
            var components = URLComponents()
            components.queryItems = query
            path += "?" + (components.percentEncodedQuery ?? "")
        }
        return path
    }

    public func screen(agent: String, since: String?) async throws -> AgentScreen {
        let query = since.map { [URLQueryItem(name: "since", value: $0)] } ?? []
        return try await authorized(
            AgentScreen.self, "GET", Self.path(agent, "screen", query: query))
    }

    public func history(agent: String, lines: Int?) async throws -> AgentHistory {
        let query = lines.map { [URLQueryItem(name: "lines", value: String($0))] } ?? []
        return try await authorized(
            AgentHistory.self, "GET", Self.path(agent, "history", query: query),
            timeout: configuration.historyTimeout)
    }

    // A request that gets no answer may be sent again by `send(…)` below
    // this, after looking for the Mac: it is the same body, with the same
    // `requestId`, so the daemon carries it out once.

    public func send(agent: String, _ request: SendRequest) async throws -> InputReply {
        try await authorized(
            InputReply.self, "POST", Self.path(agent, "send"),
            body: try JSONEncoder().encode(request), timeout: configuration.sendTimeout)
    }

    public func press(agent: String, _ request: KeyRequest) async throws -> InputReply {
        try await authorized(
            InputReply.self, "POST", Self.path(agent, "keys"),
            body: try JSONEncoder().encode(request), timeout: configuration.keyTimeout)
    }

    public func interrupt(agent: String, _ request: InterruptRequest) async throws -> InputReply {
        try await authorized(
            InputReply.self, "POST", Self.path(agent, "interrupt"),
            body: try JSONEncoder().encode(request), timeout: configuration.keyTimeout)
    }

    public func seen(agent: String, turn: UInt64) async throws -> SeenReply {
        try await authorized(
            SeenReply.self, "POST", Self.path(agent, "seen"),
            body: try JSONEncoder().encode(SeenRequest(turn: turn)))
    }
}
