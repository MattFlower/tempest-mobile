/// What the event stream says the Mac has now: a snapshot, with the
/// changes since applied in order.
public struct LiveState: Sendable, Equatable {
    public var epoch: String?
    public var seq: UInt64?
    public var worktrees: [Worktree] = []
    public var agents: [Agent] = []
    /// Plain terminals, from a daemon that offers `terminals`.
    public var terminals: [Terminal] = []

    public init() {}

    public init(worktrees: [Worktree], agents: [Agent], terminals: [Terminal] = []) {
        self.worktrees = worktrees
        self.agents = agents
        self.terminals = terminals
    }

    public mutating func apply(_ event: Event) {
        switch event {
        case .snapshot(let seq, let epoch, let worktrees, let agents, let terminals):
            self.epoch = epoch
            self.seq = seq
            self.worktrees = worktrees
            self.agents = agents
            self.terminals = terminals
        case .agent(let seq, let agent):
            self.seq = seq
            Self.replace(agent, in: &agents)
        case .agentRemoved(let seq, let id):
            self.seq = seq
            agents.removeAll { $0.id == id }
        case .worktrees(let seq, let worktrees):
            self.seq = seq
            self.worktrees = worktrees
        case .terminal(let seq, let terminal):
            self.seq = seq
            Self.replace(terminal, in: &terminals)
        case .terminalRemoved(let seq, let id):
            self.seq = seq
            terminals.removeAll { $0.id == id }
        case .unknown(_, let seq?):
            // A change this build cannot apply still moves `seq` on.
            if let current = self.seq, seq == current + 1 { self.seq = seq }
        case .heartbeat, .unknown:
            break
        }
    }

    private static func replace<Item: Identifiable>(_ item: Item, in list: inout [Item]) {
        if let index = list.firstIndex(where: { $0.id == item.id }) {
            list[index] = item
        } else {
            list.append(item)
        }
    }
}
