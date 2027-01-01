import Foundation

/// Starting work on a Mac: what the "new agent" and "new worktree" screens
/// need of it. `CompanionClient` is the real one; tests script another.
public protocol StartAPI: Sendable {
    /// `GET /v1/launch-options`: the repositories and agents there are.
    func launchOptions() async throws -> LaunchOptions
    /// `POST /v1/agents`: starts an agent in a worktree.
    func launch(_ request: LaunchRequest) async throws -> StartReply
    /// `POST /v1/worktrees`: makes a worktree, with an agent if asked.
    func create(_ request: CreateWorktreeRequest) async throws -> StartReply
    func agents() async throws -> [Agent]
    func worktrees() async throws -> [Worktree]
}

extension CompanionClient: StartAPI {
    /// The daemon answers a start within about 20 s, done or not, and may
    /// take three more to hear of the agent.
    private static let startTimeout: TimeInterval = 40

    public func launchOptions() async throws -> LaunchOptions {
        // The first time in an hour it asks the agents for their models.
        try await authorized(LaunchOptions.self, "GET", "/v1/launch-options", timeout: 30)
    }

    // As for input: one that gets no answer may be sent again below this,
    // the same body with the same `requestId`, so it is carried out once.

    public func launch(_ request: LaunchRequest) async throws -> StartReply {
        try await authorized(
            StartReply.self, "POST", "/v1/agents", body: try JSONEncoder().encode(request),
            timeout: Self.startTimeout)
    }

    public func create(_ request: CreateWorktreeRequest) async throws -> StartReply {
        try await authorized(
            StartReply.self, "POST", "/v1/worktrees", body: try JSONEncoder().encode(request),
            timeout: Self.startTimeout)
    }
}
