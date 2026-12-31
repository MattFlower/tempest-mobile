import Foundation

// The companion API's types, from the vendored `Contract/v1.json`.
//
// Every type is tolerant (CLAUDE.md, rule 2): unknown fields are ignored
// (Codable's default), every enum has an `unknown` case, and an event of a
// type this build does not know decodes as `Event.unknown` so that the
// stream can skip it. Times are milliseconds since 1970, as they travel.

/// `GET /v1/hello`: the daemon and what it can do.
public struct Hello: Codable, Sendable, Equatable {
    public var name: String
    /// For display only; empty when asked without a session from another
    /// machine. Never compared to decide anything.
    public var version: String
    public var apiVersions: [String]
    public var features: [String]
    /// Whether the Mac's user has turned on "Allow typing into shells".
    /// Given only to a caller with a session; nil means off, as it does
    /// from a daemon that has no such switch.
    public var shellInput: Bool?

    public init(
        name: String, version: String, apiVersions: [String], features: [String],
        shellInput: Bool? = nil
    ) {
        self.name = name
        self.version = version
        self.apiVersions = apiVersions
        self.features = features
        self.shellInput = shellInput
    }

    /// Whether the daemon lists `feature`. The app shows or hides what it
    /// can do from this, never from `version`.
    public func supports(_ feature: Feature) -> Bool {
        features.contains(feature.rawValue)
    }

    /// Whether the daemon serves the API version this build speaks.
    public var servesThisAPI: Bool {
        apiVersions.contains(CompanionAPI.version)
    }
}

/// The features a daemon can list in `hello`. A name this build does not
/// know is simply not asked about.
public struct Feature: RawRepresentable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let worktrees = Feature(rawValue: "worktrees")
    public static let agents = Feature(rawValue: "agents")
    public static let events = Feature(rawValue: "events")
    public static let pairing = Feature(rawValue: "pairing")
    /// `GET /v1/terminals`, and terminals in the events (Tempest 0.37).
    public static let terminals = Feature(rawValue: "terminals")
    /// An agent's `screen` and `history` (Tempest 0.45).
    public static let read = Feature(rawValue: "read")
    /// An agent's `send`, `keys` and `interrupt` (Tempest 0.45).
    public static let input = Feature(rawValue: "input")
    /// Marking an agent's finished turn as looked at (Tempest 0.45).
    public static let seen = Feature(rawValue: "seen")
    /// `GET /v1/terminals/{id}/stream`: a live terminal.
    public static let terminalStream = Feature(rawValue: "terminal-stream")
    /// Typing on that stream.
    public static let terminalInput = Feature(rawValue: "terminal-input")
    /// Starting an agent in a worktree (Tempest 0.62).
    public static let launch = Feature(rawValue: "launch")
    /// Making a worktree (Tempest 0.62).
    public static let createWorktree = Feature(rawValue: "create-worktree")
}

/// Which coding agent it is. An unknown kind is drawn as a generic agent.
public enum AgentKind: Sendable, Hashable {
    case claude
    case codex
    case pi
    case antigravity
    case vibe
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "claude": self = .claude
        case "codex": self = .codex
        case "pi": self = .pi
        case "antigravity": self = .antigravity
        case "vibe": self = .vibe
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .pi: "pi"
        case .antigravity: "antigravity"
        case .vibe: "vibe"
        case .unknown(let raw): raw
        }
    }
}

extension AgentKind: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One coding agent in a Tempest terminal.
public struct Agent: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: AgentKind
    public var label: String
    public var status: AgentStatus
    /// For `needsInput`: `permission`, `question`, `auth`, or other words.
    public var needs: String?
    public var statusSince: UInt64?
    public var worktreePath: String
    public var worktreeId: String?
    public var worktreeName: String?
    public var host: String?
    public var parentId: String?
    public var createdAt: UInt64?
    /// Whether a tab in Tempest shows it. Nil when the daemon could not
    /// read the saved tabs, and from daemons before Tempest 0.37.
    public var placement: Placement?
    /// How its program ended, once `exited`, if known.
    public var exitCode: Int32?
    /// Whether it has reported a status since it started. The sidebar
    /// draws no dot for one that has not. Nil from daemons before 0.37.
    public var reportsStatus: Bool?
    /// How many turns it has finished. Nil from daemons before 0.45.
    public var turn: UInt64?
    /// The `requestId` that started it, when a phone did. Nil otherwise,
    /// and from daemons before 0.62.
    public var requestId: String?

    public init(
        id: String, kind: AgentKind, label: String, status: AgentStatus, needs: String? = nil,
        statusSince: UInt64? = nil, worktreePath: String, worktreeId: String? = nil,
        worktreeName: String? = nil, host: String? = nil, parentId: String? = nil,
        createdAt: UInt64? = nil, placement: Placement? = nil, exitCode: Int32? = nil,
        reportsStatus: Bool? = nil, turn: UInt64? = nil, requestId: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.status = status
        self.needs = needs
        self.statusSince = statusSince
        self.worktreePath = worktreePath
        self.worktreeId = worktreeId
        self.worktreeName = worktreeName
        self.host = host
        self.parentId = parentId
        self.createdAt = createdAt
        self.placement = placement
        self.exitCode = exitCode
        self.reportsStatus = reportsStatus
        self.turn = turn
        self.requestId = requestId
    }
}

/// Whether Tempest's window has a tab for an agent or terminal, as its
/// Session Manager says. An unknown value is treated as `noTab`.
public enum Placement: Sendable, Hashable {
    /// A tab shows it.
    case inTab
    /// Running in the background: no tab shows it, and Tempest gives it
    /// one when its worktree is next opened.
    case noTab
    /// Nothing in Tempest can show it.
    case orphaned
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "inTab": self = .inTab
        case "noTab": self = .noTab
        case "orphaned": self = .orphaned
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .inTab: "inTab"
        case .noTab: "noTab"
        case .orphaned: "orphaned"
        case .unknown(let raw): raw
        }
    }

    /// What to act on: an unknown value is handled as `noTab`.
    public var handledAs: Placement {
        if case .unknown = self { return .noTab }
        return self
    }
}

extension Placement: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A terminal of Tempest's that runs no coding agent: a shell, or a kind
/// this daemon does not know as an agent (Tempest 0.37, feature
/// `terminals`). Its id never names an agent.
public struct Terminal: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// `shell`, or another word to show as a terminal.
    public var kind: String
    public var label: String
    public var status: AgentStatus
    /// Whether what runs in it has reported a status. The sidebar draws a
    /// dot only for a terminal that has.
    public var reportsStatus: Bool
    public var statusSince: UInt64?
    public var exitCode: Int32?
    public var worktreePath: String
    public var worktreeId: String?
    public var worktreeName: String?
    public var host: String?
    public var createdAt: UInt64?
    public var placement: Placement?

    public init(
        id: String, kind: String = "shell", label: String, status: AgentStatus,
        reportsStatus: Bool = false, statusSince: UInt64? = nil, exitCode: Int32? = nil,
        worktreePath: String, worktreeId: String? = nil, worktreeName: String? = nil,
        host: String? = nil, createdAt: UInt64? = nil, placement: Placement? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.status = status
        self.reportsStatus = reportsStatus
        self.statusSince = statusSince
        self.exitCode = exitCode
        self.worktreePath = worktreePath
        self.worktreeId = worktreeId
        self.worktreeName = worktreeName
        self.host = host
        self.createdAt = createdAt
        self.placement = placement
    }

    public var isShell: Bool { kind == "shell" }
}

/// A worktree of one of Tempest's repositories, or a folder on an SSH host.
public struct Worktree: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    /// Where the sidebar lists it. For a folder on a host: a repository of
    /// this Mac's, `ssh://host/repo-path`, or `ssh://host` for a plain folder.
    public var repoId: String
    public var repoName: String
    /// One status for all its agents, exited ones included; nil when it has
    /// none. Its meaning since Tempest 0.33; not quite the sidebar's dot.
    public var status: AgentStatus?
    /// The sidebar's dot: over its running agents and terminals that
    /// report, never `exited`; nil when none does. `idle` is drawn as nil.
    public var dot: AgentStatus?
    /// Whether the daemon sent `dot` at all. Daemons before Tempest 0.37
    /// do not, and then the phone draws the dot from `status`.
    public var hasDot: Bool
    /// The machine, for a folder on an SSH host; nil on this Mac.
    public var host: String?
    /// Whether the user hid it from the sidebar.
    public var hidden: Bool
    /// What the sidebar calls it in place of `name`, when the user or an
    /// agent gave it a title. Nil without one, and from daemons before 0.45.
    public var title: String?

    public init(
        id: String, name: String, path: String, repoId: String, repoName: String,
        status: AgentStatus? = nil, dot: AgentStatus? = nil, hasDot: Bool = true,
        host: String? = nil, hidden: Bool = false, title: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.repoId = repoId
        self.repoName = repoName
        self.status = status
        self.dot = dot
        self.hasDot = hasDot
        self.host = host
        self.hidden = hidden
        self.title = title
    }

    /// What to call it: its title when it has one, as the sidebar does.
    public var displayName: String {
        if let title, !title.isEmpty { return title }
        return name
    }
}

extension Worktree: Codable {
    private enum Key: String, CodingKey {
        case id, name, path, repoId, repoName, status, dot, host, hidden, title
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        repoId = try c.decode(String.self, forKey: .repoId)
        repoName = try c.decode(String.self, forKey: .repoName)
        status = try c.decodeIfPresent(AgentStatus.self, forKey: .status)
        hasDot = c.contains(.dot)
        dot = try c.decodeIfPresent(AgentStatus.self, forKey: .dot)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(path, forKey: .path)
        try c.encode(repoId, forKey: .repoId)
        try c.encode(repoName, forKey: .repoName)
        try c.encode(status, forKey: .status)
        if hasDot { try c.encode(dot, forKey: .dot) }
        try c.encode(host, forKey: .host)
        try c.encode(hidden, forKey: .hidden)
        try c.encodeIfPresent(title, forKey: .title)
    }
}

/// `GET /v1/agents`.
public struct AgentList: Codable, Sendable, Equatable {
    public var agents: [Agent]
}

/// `GET /v1/terminals`.
public struct TerminalList: Codable, Sendable, Equatable {
    public var terminals: [Terminal]
}

/// `GET /v1/worktrees`.
public struct WorktreeList: Codable, Sendable, Equatable {
    public var worktrees: [Worktree]
}

/// One message on `GET /v1/events`.
public enum Event: Sendable, Equatable {
    /// Everything as it is now; replaces all the client knew. `terminals`
    /// is empty from daemons that do not offer them.
    case snapshot(
        seq: UInt64, epoch: String, worktrees: [Worktree], agents: [Agent],
        terminals: [Terminal] = [])
    /// An agent appeared or changed.
    case agent(seq: UInt64, agent: Agent)
    /// An agent's terminal was removed.
    case agentRemoved(seq: UInt64, id: String)
    /// The worktree list, or a worktree's summary, changed.
    case worktrees(seq: UInt64, worktrees: [Worktree])
    /// A terminal appeared or changed (Tempest 0.37).
    case terminal(seq: UInt64, terminal: Terminal)
    /// A terminal was removed (Tempest 0.37).
    case terminalRemoved(seq: UInt64, id: String)
    /// Sent every 15 seconds with the last `seq`.
    case heartbeat(seq: UInt64)
    /// A `type` this build does not know, and its `seq` if it has one. Not
    /// applied; the stream counts it as a change when its `seq` is the
    /// next one, so that it leaves no gap.
    case unknown(type: String, seq: UInt64? = nil)

    /// The sequence number, if it has one.
    public var seq: UInt64? {
        switch self {
        case .snapshot(let seq, _, _, _, _), .agent(let seq, _), .agentRemoved(let seq, _),
            .worktrees(let seq, _), .terminal(let seq, _), .terminalRemoved(let seq, _),
            .heartbeat(let seq):
            seq
        case .unknown(_, let seq): seq
        }
    }

    /// Whether it is a change this build applies, which takes a new `seq`.
    public var isChange: Bool {
        switch self {
        case .agent, .agentRemoved, .worktrees, .terminal, .terminalRemoved: true
        case .snapshot, .heartbeat, .unknown: false
        }
    }
}

extension Event: Codable {
    private enum Key: String, CodingKey {
        case type, seq, epoch, worktrees, agents, terminals, agent, terminal, id
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "snapshot":
            self = .snapshot(
                seq: try c.decode(UInt64.self, forKey: .seq),
                epoch: try c.decode(String.self, forKey: .epoch),
                worktrees: try c.decode([Worktree].self, forKey: .worktrees),
                agents: try c.decode([Agent].self, forKey: .agents),
                terminals: try c.decodeIfPresent([Terminal].self, forKey: .terminals) ?? [])
        case "agent":
            self = .agent(
                seq: try c.decode(UInt64.self, forKey: .seq),
                agent: try c.decode(Agent.self, forKey: .agent))
        case "agentRemoved":
            self = .agentRemoved(
                seq: try c.decode(UInt64.self, forKey: .seq),
                id: try c.decode(String.self, forKey: .id))
        case "worktrees":
            self = .worktrees(
                seq: try c.decode(UInt64.self, forKey: .seq),
                worktrees: try c.decode([Worktree].self, forKey: .worktrees))
        case "terminal":
            self = .terminal(
                seq: try c.decode(UInt64.self, forKey: .seq),
                terminal: try c.decode(Terminal.self, forKey: .terminal))
        case "terminalRemoved":
            self = .terminalRemoved(
                seq: try c.decode(UInt64.self, forKey: .seq),
                id: try c.decode(String.self, forKey: .id))
        case "heartbeat":
            self = .heartbeat(seq: try c.decode(UInt64.self, forKey: .seq))
        default:
            self = .unknown(type: type, seq: try? c.decodeIfPresent(UInt64.self, forKey: .seq))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .snapshot(let seq, let epoch, let worktrees, let agents, let terminals):
            try c.encode("snapshot", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(epoch, forKey: .epoch)
            try c.encode(worktrees, forKey: .worktrees)
            try c.encode(agents, forKey: .agents)
            try c.encode(terminals, forKey: .terminals)
        case .agent(let seq, let agent):
            try c.encode("agent", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(agent, forKey: .agent)
        case .agentRemoved(let seq, let id):
            try c.encode("agentRemoved", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(id, forKey: .id)
        case .worktrees(let seq, let worktrees):
            try c.encode("worktrees", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(worktrees, forKey: .worktrees)
        case .terminal(let seq, let terminal):
            try c.encode("terminal", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(terminal, forKey: .terminal)
        case .terminalRemoved(let seq, let id):
            try c.encode("terminalRemoved", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(id, forKey: .id)
        case .heartbeat(let seq):
            try c.encode("heartbeat", forKey: .type)
            try c.encode(seq, forKey: .seq)
        case .unknown(let type, let seq):
            try c.encode(type, forKey: .type)
            try c.encodeIfPresent(seq, forKey: .seq)
        }
    }
}

/// The error kinds of the API's error table. Clients act on the kind;
/// an unknown one is treated as `internal`.
public enum ErrorKind: Sendable, Hashable {
    case unauthorized
    case notPaired
    case pairingClosed
    case approvalDenied
    case approvalTimeout
    case tooBusy
    case notFound
    case badRequest
    case herdrCoreUnavailable
    case `internal`
    case shellInputOff
    case agentNotFound
    case notAnAgent
    case agentNotRunning
    case agentChanged
    case agentNeedsInput
    case screenChanged
    case epochChanged
    case requestIdReused
    case deliveryUnknown
    case multilineUnsafe
    case hostUnreachable
    case repositoryNotFound
    case worktreeNotFound
    case branchNotFound
    case worktreeExists
    case createFailed
    case agentNotAvailable
    case bypassRefused
    case launchFailed
    case hostNotSupported
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "unauthorized": self = .unauthorized
        case "not_paired": self = .notPaired
        case "pairing_closed": self = .pairingClosed
        case "approval_denied": self = .approvalDenied
        case "approval_timeout": self = .approvalTimeout
        case "too_busy": self = .tooBusy
        case "not_found": self = .notFound
        case "bad_request": self = .badRequest
        case "herdr_core_unavailable": self = .herdrCoreUnavailable
        case "internal": self = .internal
        case "shell_input_off": self = .shellInputOff
        case "agent_not_found": self = .agentNotFound
        case "not_an_agent": self = .notAnAgent
        case "agent_not_running": self = .agentNotRunning
        case "agent_changed": self = .agentChanged
        case "agent_needs_input": self = .agentNeedsInput
        case "screen_changed": self = .screenChanged
        case "epoch_changed": self = .epochChanged
        case "request_id_reused": self = .requestIdReused
        case "delivery_unknown": self = .deliveryUnknown
        case "multiline_unsafe": self = .multilineUnsafe
        case "host_unreachable": self = .hostUnreachable
        case "repository_not_found": self = .repositoryNotFound
        case "worktree_not_found": self = .worktreeNotFound
        case "branch_not_found": self = .branchNotFound
        case "worktree_exists": self = .worktreeExists
        case "create_failed": self = .createFailed
        case "agent_not_available": self = .agentNotAvailable
        case "bypass_refused": self = .bypassRefused
        case "launch_failed": self = .launchFailed
        case "host_not_supported": self = .hostNotSupported
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .unauthorized: "unauthorized"
        case .notPaired: "not_paired"
        case .pairingClosed: "pairing_closed"
        case .approvalDenied: "approval_denied"
        case .approvalTimeout: "approval_timeout"
        case .tooBusy: "too_busy"
        case .notFound: "not_found"
        case .badRequest: "bad_request"
        case .herdrCoreUnavailable: "herdr_core_unavailable"
        case .internal: "internal"
        case .shellInputOff: "shell_input_off"
        case .agentNotFound: "agent_not_found"
        case .notAnAgent: "not_an_agent"
        case .agentNotRunning: "agent_not_running"
        case .agentChanged: "agent_changed"
        case .agentNeedsInput: "agent_needs_input"
        case .screenChanged: "screen_changed"
        case .epochChanged: "epoch_changed"
        case .requestIdReused: "request_id_reused"
        case .deliveryUnknown: "delivery_unknown"
        case .multilineUnsafe: "multiline_unsafe"
        case .hostUnreachable: "host_unreachable"
        case .repositoryNotFound: "repository_not_found"
        case .worktreeNotFound: "worktree_not_found"
        case .branchNotFound: "branch_not_found"
        case .worktreeExists: "worktree_exists"
        case .createFailed: "create_failed"
        case .agentNotAvailable: "agent_not_available"
        case .bypassRefused: "bypass_refused"
        case .launchFailed: "launch_failed"
        case .hostNotSupported: "host_not_supported"
        case .unknown(let raw): raw
        }
    }

    /// What to act on: an unknown kind is handled as `internal`.
    public var handledAs: ErrorKind {
        if case .unknown = self { return .internal }
        return self
    }
}

extension ErrorKind: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What went wrong. `message` is for people and may change.
public struct APIError: Codable, Sendable, Equatable {
    public var kind: ErrorKind
    public var message: String

    public init(kind: ErrorKind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// The body of every error reply.
public struct ErrorReply: Codable, Sendable, Equatable {
    public var error: APIError
}

/// What a pairing QR code holds.
public struct PairingCode: Codable, Sendable, Equatable {
    /// Always 1: the version of the QR code's format.
    public var tempest: UInt32
    public var name: String
    public var addresses: [String]
    public var port: UInt16
    public var fingerprint: String
    public var code: String

    public init(
        tempest: UInt32 = 1, name: String, addresses: [String], port: UInt16,
        fingerprint: String, code: String
    ) {
        self.tempest = tempest
        self.name = name
        self.addresses = addresses
        self.port = port
        self.fingerprint = fingerprint
        self.code = code
    }

    /// A scanned QR code's text, if it is a Tempest pairing code and
    /// nothing else: JSON that decodes as `PairingCode`, with
    /// `tempest == 1`, a 64-hex fingerprint and a 32-hex code.
    public init?(scanned text: String) {
        guard let decoded = try? JSONDecoder().decode(PairingCode.self, from: Data(text.utf8)),
            decoded.tempest == 1,
            Hex.isLowercase(decoded.fingerprint, length: 64),
            Hex.isLowercase(decoded.code, length: 32),
            decoded.port != 0
        else { return nil }
        self = decoded
    }
}

/// The body of `POST /v1/pair`.
public struct PairRequest: Codable, Sendable, Equatable {
    public var code: String
    public var publicKey: String
    public var name: String
    public var signature: String
}

/// The reply to `POST /v1/pair`, once the Mac's user allowed it.
public struct PairReply: Codable, Sendable, Equatable {
    public var phoneId: String
    public var pairedAt: UInt64
}

/// The reply to `POST /v1/auth/challenge`.
public struct ChallengeReply: Codable, Sendable, Equatable {
    public var challenge: String
    public var expiresIn: UInt64
}

/// The body of `POST /v1/auth/session`.
public struct SessionRequest: Codable, Sendable, Equatable {
    public var phoneId: String
    public var challenge: String
    public var signature: String
}

/// The reply to `POST /v1/auth/session`.
public struct SessionReply: Codable, Sendable, Equatable {
    public var token: String
    public var expiresIn: UInt64
}

enum Hex {
    static func isLowercase(_ text: String, length: Int) -> Bool {
        text.utf8.count == length
            && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func string(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
