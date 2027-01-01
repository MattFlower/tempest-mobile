import Foundation

@testable import TempestKit

/// The fake daemon's `launch` and `create-worktree`, with the rules of the
/// real one: one id, one outcome, until it restarts.
struct FakeStarts {
    static let statuses: [String: Int] = [
        "repository_not_found": 404, "worktree_not_found": 404, "branch_not_found": 404,
        "worktree_exists": 409, "create_failed": 409, "agent_not_available": 409,
        "bypass_refused": 409, "launch_failed": 409, "host_not_supported": 409,
    ]

    var options = LaunchOptions(repositories: [], agents: [])
    /// Drop the next requests before they are taken, as a network would.
    var dropBefore = 0
    /// Carry out the next requests, and drop the connection unanswered.
    var dropAfter = 0
    /// Answer this many requests `working` before it is done.
    var working = 0
    /// Refuse the next new requests with these kinds.
    var refusals: [String] = []
    /// Make the worktree, and fail its agent with this kind.
    var agentError: String?
    /// Make the worktree and then get no further, as a daemon that is
    /// killed would.
    var stopsBeforeAgent = false
    var notes: [String] = []
    /// As before the daemon has heard from herdr-core: no lists.
    var hasNoLists = false
    /// Every request that was taken or not, by id.
    var arrived: [String] = []
    /// What was carried out, once each: "launch wt-1 claude: hello".
    var done: [String] = []
    var bodies: [Data] = []
    var outcomes: [String: (asked: Data, status: Int, reply: Data)] = [:]
}

extension FakeCompanion {
    /// A new run of the daemon: it knows no session and no request.
    func restart(epoch: String) {
        state.withLock {
            $0.epoch = epoch
            $0.tokens.removeAll()
            $0.starts.outcomes.removeAll()
        }
    }

    func startingWork(_ request: Request, features: [String]) -> (Int, Any)? {
        switch (request.method, request.path) {
        case ("GET", "/v1/launch-options") where features.contains("launch"):
            return Self.json(state.withLock { $0.starts.options })
        case ("GET", "/v1/agents"), ("GET", "/v1/worktrees"):
            return state.withLock { $0.starts.hasNoLists }
                ? Self.refusal("herdr_core_unavailable") : nil
        case ("POST", "/v1/agents") where features.contains("launch"):
            guard let body = try? JSONDecoder().decode(LaunchRequest.self, from: request.body)
            else { return Self.error(400, "bad_request") }
            return once(body.requestId, body.epoch, request.body) { state in
                guard let worktree = state.worktrees.first(where: { $0.id == body.worktreeId })
                else { return Self.refusal("worktree_not_found") }
                return Self.launched(body.agent, in: worktree, id: body.requestId, &state)
            }
        case ("POST", "/v1/worktrees") where features.contains("create-worktree"):
            guard
                let body = try? JSONDecoder().decode(
                    CreateWorktreeRequest.self, from: request.body)
            else { return Self.error(400, "bad_request") }
            return once(body.requestId, body.epoch, request.body) { state in
                guard
                    !state.worktrees.contains(where: {
                        $0.repoId == body.repoId && $0.name.lowercased() == body.name.lowercased()
                    })
                else { return Self.refusal("worktree_exists") }
                let worktree = Worktree(
                    id: "wt-\(body.name)", name: body.name, path: "/demo/\(body.name)",
                    repoId: body.repoId, repoName: "app", title: body.title)
                state.worktrees.append(worktree)
                state.starts.done.append("create \(body.name)")
                guard let agent = body.agent, !state.starts.stopsBeforeAgent else {
                    return Self.reply(body.requestId, worktree: worktree, state)
                }
                if let kind = state.starts.agentError {
                    return Self.reply(body.requestId, worktree: worktree, agentError: kind, state)
                }
                return Self.launched(agent, in: worktree, id: body.requestId, &state)
            }
        default:
            return nil
        }
    }

    private func once(
        _ id: String, _ epoch: String, _ body: Data, _ work: (inout State) -> (Int, Any)
    ) -> (Int, Any) {
        state.withLock { state in
            state.starts.arrived.append(id)
            state.starts.bodies.append(body)
            if state.starts.dropBefore > 0 {
                state.starts.dropBefore -= 1
                return (0, [:])
            }
            guard epoch == state.epoch else { return Self.refusal("epoch_changed") }
            // The fields, in whatever order they came.
            let fields = (try? JSONSerialization.jsonObject(with: body)) ?? [:]
            let asked =
                (try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)) ?? body
            var answer: (status: Int, reply: Any)
            if let before = state.starts.outcomes[id] {
                guard before.asked == asked else { return Self.refusal("request_id_reused") }
                var reply =
                    (try? JSONSerialization.jsonObject(with: before.reply)) as? [String: Any] ?? [:]
                if before.status == 200 { reply["repeated"] = true }
                answer = (before.status, reply)
            } else {
                answer =
                    state.starts.refusals.isEmpty
                    ? work(&state) : Self.refusal(state.starts.refusals.removeFirst())
                state.starts.outcomes[id] = (
                    asked, answer.status,
                    (try? JSONSerialization.data(withJSONObject: answer.reply)) ?? Data()
                )
            }
            if state.starts.dropAfter > 0 {
                state.starts.dropAfter -= 1
                return (0, [:])
            }
            if answer.status == 200, state.starts.working > 0 {
                state.starts.working -= 1
                return (202, Self.json(StartReply.working(id)).1)
            }
            return answer
        }
    }

    private static func launched(
        _ start: AgentStart, in worktree: Worktree, id: String, _ state: inout State
    ) -> (Int, Any) {
        let count = state.starts.done.count
        let agent = Agent(
            id: "agent-\(count)", kind: start.kind, label: start.kind.displayName, status: .idle,
            worktreePath: worktree.path, worktreeId: worktree.id, worktreeName: worktree.name,
            createdAt: UInt64(count), requestId: id)
        state.agents.append(agent)
        state.starts.done.append(
            "launch \(worktree.id) \(start.kind.rawValue): \(start.prompt ?? "-")")
        return reply(id, worktree: worktree, agent: agent, state)
    }

    private static func reply(
        _ id: String, worktree: Worktree, agent: Agent? = nil, agentError: String? = nil,
        _ state: State
    ) -> (Int, Any) {
        json(
            StartReply(
                requestId: id, repeated: false, state: .done, worktree: worktree,
                agentId: agent?.id, agent: agent,
                agentError: agentError.map {
                    APIError(kind: ErrorKind(rawValue: $0), message: "fake: \($0)")
                }, notes: state.starts.notes))
    }
}

extension StartReply {
    static func working(_ id: String) -> StartReply {
        StartReply(
            requestId: id, repeated: false, state: .working, worktree: nil, agentId: nil,
            agent: nil, agentError: nil, notes: [])
    }
}
