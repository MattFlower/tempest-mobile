import Foundation

/// A worktree as the phone refers to it: what to ask for, and what to call
/// it while the list is away.
public struct WorktreeChoice: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Its title, or its name.
    public var name: String
    public var repoId: String
    public var repoName: String

    public init(_ worktree: Worktree) {
        id = worktree.id
        name = worktree.displayName
        repoId = worktree.repoId
        repoName = worktree.repoName
    }
}

/// What the user has filled in for a start and not sent yet. Kept on the
/// phone, so that half a prompt is there again after the app was closed.
public struct StartDraft: Codable, Sendable, Equatable {
    public enum Place: String, Codable, Sendable, CaseIterable {
        /// In a worktree Tempest has.
        case worktree
        case newWorktree
    }

    public enum BranchKind: String, Codable, Sendable, CaseIterable {
        /// A new one: `branchName`, or the worktree's name when that is
        /// empty. In a Jujutsu repository, none.
        case new
        /// One the repository has, called `branchName`.
        case existing
    }

    public var place: Place = .worktree
    public var worktree: WorktreeChoice?
    public var repoId: String?
    /// The new worktree's name; empty for the one the app suggests.
    public var name = ""
    public var title = ""
    public var branch: BranchKind = .new
    public var branchName = ""
    /// Whether the new worktree gets an agent.
    public var startsAgent = true
    public var kind: AgentKind?
    /// Empty for the agent's default.
    public var model = ""
    /// Nil for the agent's default.
    public var effort: String?
    public var plans = false
    public var prompt = ""

    public init() {}

    /// Whether the user wrote anything here that would be a loss.
    public var hasText: Bool {
        [prompt, name, title, branchName].contains { !$0.allSatisfy(\.isWhitespace) }
    }

    /// The same choices with nothing written: what is left once it is sent.
    public var withoutText: StartDraft {
        var draft = self
        draft.prompt = ""
        draft.name = ""
        draft.title = ""
        draft.branch = .new
        draft.branchName = ""
        // For one piece of work, not a habit.
        draft.plans = false
        draft.startsAgent = true
        return draft
    }
}

/// What was chosen the last times, to begin with. Never anything written.
public struct StartChoices: Codable, Sendable, Equatable {
    public struct AgentChoice: Codable, Sendable, Equatable {
        public var model = ""
        public var effort: String?
    }

    public var place: StartDraft.Place = .worktree
    public var kind: AgentKind?
    /// The model and effort used last with each agent, by its kind.
    public var agents: [String: AgentChoice] = [:]
    /// The worktrees and repositories used last, the latest first.
    public var worktrees: [String] = []
    public var repositories: [String] = []

    public init() {}

    mutating func remember(_ draft: StartDraft, worktree: String?, repository: String?) {
        func first(_ id: String?, in list: [String]) -> [String] {
            guard let id else { return list }
            return Array(([id] + list.filter { $0 != id }).prefix(5))
        }
        place = draft.place
        worktrees = first(worktree, in: worktrees)
        repositories = first(repository, in: repositories)
        if let kind = draft.kind, draft.place == .worktree || draft.startsAgent {
            self.kind = kind
            agents[kind.rawValue] = AgentChoice(model: draft.model, effort: draft.effort)
        }
    }
}

extension AgentKind {
    /// What it is called.
    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .pi: "Pi"
        case .antigravity: "Antigravity"
        case .vibe: "Vibe"
        case .unknown(let raw): raw.isEmpty ? "Agent" : raw.capitalized
        }
    }
}
