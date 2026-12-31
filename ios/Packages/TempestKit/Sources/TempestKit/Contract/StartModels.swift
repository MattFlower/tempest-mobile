// Starting work from the phone (Tempest 0.62, features `launch` and
// `create-worktree`; docs/companion-api.md in tempest3, "Starting work").
// Session 9's screens are built on these; nothing uses them yet.

/// `GET /v1/launch-options`: what there is to start work with.
public struct LaunchOptions: Codable, Sendable, Equatable {
    /// Tempest's repositories, where worktrees can be made.
    public var repositories: [Repository]
    /// The agents installed on this Mac.
    public var agents: [AgentOption]
}

/// A repository Tempest has.
public struct Repository: Codable, Sendable, Equatable, Identifiable {
    /// The `repoId` of its worktrees.
    public var id: String
    public var name: String
    public var path: String
    /// `git`, `jj`, or another word.
    public var vcs: String
}

/// An agent installed on this Mac.
public struct AgentOption: Codable, Sendable, Equatable {
    public var kind: AgentKind
    public var name: String
    /// Why it cannot be started from a phone, as the error kind that would
    /// give; nil when it can. One this build does not know is `.unknown`,
    /// and still means it cannot.
    public var refused: ErrorKind?
    /// The same for people.
    public var message: String?
    /// Whether it takes the mode `plan`.
    public var planMode: Bool
    /// The efforts it takes; empty when it takes none.
    public var efforts: [String]
    /// Models to suggest. Another may be typed.
    public var models: [ModelOption]
}

/// A model to suggest.
public struct ModelOption: Codable, Sendable, Equatable, Identifiable {
    /// What `AgentStart.model` takes.
    public var id: String
    public var name: String
    /// The efforts this model takes; nil when they are the agent's.
    public var efforts: [String]?
}

/// How an agent started from a phone begins. The daemon refuses any other
/// word, so the app offers only these.
public struct StartMode: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// As the user's settings have it, but never without permission checks.
    public static let normal = StartMode(rawValue: "normal")
    /// Planning, for an agent with `planMode`.
    public static let plan = StartMode(rawValue: "plan")
}

/// An agent to start.
public struct AgentStart: Codable, Sendable, Equatable {
    public var kind: AgentKind
    public var mode: StartMode
    /// A `ModelOption`'s `id` or another name; nil for the agent's default.
    public var model: String?
    /// One of the efforts on offer; nil for the agent's default.
    public var effort: String?
    /// What to ask of it first.
    public var prompt: String?

    public init(
        kind: AgentKind, mode: StartMode = .normal, model: String? = nil, effort: String? = nil,
        prompt: String? = nil
    ) {
        self.kind = kind
        self.mode = mode
        self.model = model
        self.effort = effort
        self.prompt = prompt
    }
}

/// The body of `POST /v1/agents`: start an agent in a worktree.
public struct LaunchRequest: Codable, Sendable, Equatable {
    /// As in `SendRequest`.
    public var requestId: String
    /// The daemon's run, from a snapshot or an `AgentScreen`.
    public var epoch: String
    /// The `id` of a `Worktree` on this Mac.
    public var worktreeId: String
    public var agent: AgentStart

    public init(requestId: String, epoch: String, worktreeId: String, agent: AgentStart) {
        self.requestId = requestId
        self.epoch = epoch
        self.worktreeId = worktreeId
        self.agent = agent
    }
}

/// The branch of a new worktree.
public struct BranchChoice: Codable, Sendable, Equatable {
    public var name: String
    /// Whether the repository has it already. Otherwise it is made.
    public var existing: Bool

    public init(name: String, existing: Bool = false) {
        self.name = name
        self.existing = existing
    }
}

/// The body of `POST /v1/worktrees`: make a worktree, with an agent in it
/// if `agent` is there.
public struct CreateWorktreeRequest: Codable, Sendable, Equatable {
    public var requestId: String
    public var epoch: String
    /// The `id` of a `Repository`.
    public var repoId: String
    /// Its folder's name: letters, digits, `-` and `_`.
    public var name: String
    /// What the sidebar calls it, if not its name.
    public var title: String?
    /// Nil for a new branch called what it is.
    public var branch: BranchChoice?
    public var agent: AgentStart?

    public init(
        requestId: String, epoch: String, repoId: String, name: String, title: String? = nil,
        branch: BranchChoice? = nil, agent: AgentStart? = nil
    ) {
        self.requestId = requestId
        self.epoch = epoch
        self.repoId = repoId
        self.name = name
        self.title = title
        self.branch = branch
        self.agent = agent
    }
}

/// How far a start has come. An unknown value is handled as `working`.
public enum StartState: Codable, Sendable, Hashable {
    case done
    /// Still going on: the same request again waits for it.
    case working
    case unknown(String)

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self =
            switch raw {
            case "done": .done
            case "working": .working
            default: .unknown(raw)
            }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .done: try c.encode("done")
        case .working: try c.encode("working")
        case .unknown(let raw): try c.encode(raw)
        }
    }
}

/// The reply to `POST /v1/agents` and `POST /v1/worktrees`. What failed
/// altogether is an `ErrorReply` instead.
public struct StartReply: Codable, Sendable, Equatable {
    public var requestId: String
    /// Whether an earlier request with this id began it.
    public var repeated: Bool
    public var state: StartState
    /// Nil while `working`, or when it has gone since.
    public var worktree: Worktree?
    /// The agent's id, once it has been started.
    public var agentId: String?
    /// Nil if the list has yet to hear of it.
    public var agent: Agent?
    /// Why the agent did not start, though the worktree was made.
    public var agentError: APIError?
    /// For people: what did not go as it should.
    public var notes: [String]
}
