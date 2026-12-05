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

    public init(name: String, version: String, apiVersions: [String], features: [String]) {
        self.name = name
        self.version = version
        self.apiVersions = apiVersions
        self.features = features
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
}

/// Which coding agent it is. An unknown kind is drawn as a generic agent.
public enum AgentKind: Sendable, Hashable {
    case claude
    case codex
    case pi
    case antigravity
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "claude": self = .claude
        case "codex": self = .codex
        case "pi": self = .pi
        case "antigravity": self = .antigravity
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .pi: "pi"
        case .antigravity: "antigravity"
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

    public init(
        id: String, kind: AgentKind, label: String, status: AgentStatus, needs: String? = nil,
        statusSince: UInt64? = nil, worktreePath: String, worktreeId: String? = nil,
        worktreeName: String? = nil, host: String? = nil, parentId: String? = nil,
        createdAt: UInt64? = nil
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
    }
}

/// A worktree of one of Tempest's repositories.
public struct Worktree: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    public var repoId: String
    public var repoName: String
    /// One status for all its agents; nil when it has none.
    public var status: AgentStatus?

    public init(
        id: String, name: String, path: String, repoId: String, repoName: String,
        status: AgentStatus? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.repoId = repoId
        self.repoName = repoName
        self.status = status
    }
}

/// `GET /v1/agents`.
public struct AgentList: Codable, Sendable, Equatable {
    public var agents: [Agent]
}

/// `GET /v1/worktrees`.
public struct WorktreeList: Codable, Sendable, Equatable {
    public var worktrees: [Worktree]
}

/// One message on `GET /v1/events`.
public enum Event: Sendable, Equatable {
    /// Everything as it is now; replaces all the client knew.
    case snapshot(seq: UInt64, epoch: String, worktrees: [Worktree], agents: [Agent])
    /// An agent appeared or changed.
    case agent(seq: UInt64, agent: Agent)
    /// An agent's terminal was removed.
    case agentRemoved(seq: UInt64, id: String)
    /// The worktree list, or a worktree's summary, changed.
    case worktrees(seq: UInt64, worktrees: [Worktree])
    /// Sent every 15 seconds with the last `seq`.
    case heartbeat(seq: UInt64)
    /// A `type` this build does not know. Skipped by the stream.
    case unknown(type: String)

    /// The sequence number, for every kind this build knows.
    public var seq: UInt64? {
        switch self {
        case .snapshot(let seq, _, _, _), .agent(let seq, _), .agentRemoved(let seq, _),
            .worktrees(let seq, _), .heartbeat(let seq):
            seq
        case .unknown: nil
        }
    }

    /// Whether it is a change, which takes a new `seq`.
    public var isChange: Bool {
        switch self {
        case .agent, .agentRemoved, .worktrees: true
        case .snapshot, .heartbeat, .unknown: false
        }
    }
}

extension Event: Codable {
    private enum Key: String, CodingKey {
        case type, seq, epoch, worktrees, agents, agent, id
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
                agents: try c.decode([Agent].self, forKey: .agents))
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
        case "heartbeat":
            self = .heartbeat(seq: try c.decode(UInt64.self, forKey: .seq))
        default:
            self = .unknown(type: type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .snapshot(let seq, let epoch, let worktrees, let agents):
            try c.encode("snapshot", forKey: .type)
            try c.encode(seq, forKey: .seq)
            try c.encode(epoch, forKey: .epoch)
            try c.encode(worktrees, forKey: .worktrees)
            try c.encode(agents, forKey: .agents)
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
        case .heartbeat(let seq):
            try c.encode("heartbeat", forKey: .type)
            try c.encode(seq, forKey: .seq)
        case .unknown(let type):
            try c.encode(type, forKey: .type)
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
