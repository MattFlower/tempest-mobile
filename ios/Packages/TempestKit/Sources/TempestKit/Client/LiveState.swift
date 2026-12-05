/// What the event stream says the Mac has now: a snapshot, with the
/// changes since applied in order.
public struct LiveState: Sendable, Equatable {
    public var epoch: String?
    public var seq: UInt64?
    public var worktrees: [Worktree] = []
    public var agents: [Agent] = []

    public init() {}

    public mutating func apply(_ event: Event) {
        switch event {
        case .snapshot(let seq, let epoch, let worktrees, let agents):
            self.epoch = epoch
            self.seq = seq
            self.worktrees = worktrees
            self.agents = agents
        case .agent(let seq, let agent):
            self.seq = seq
            if let index = agents.firstIndex(where: { $0.id == agent.id }) {
                agents[index] = agent
            } else {
                agents.append(agent)
            }
        case .agentRemoved(let seq, let id):
            self.seq = seq
            agents.removeAll { $0.id == id }
        case .worktrees(let seq, let worktrees):
            self.seq = seq
            self.worktrees = worktrees
        case .heartbeat, .unknown:
            break
        }
    }
}
