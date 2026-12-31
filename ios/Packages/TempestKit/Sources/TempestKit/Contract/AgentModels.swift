import Foundation

// Reading and answering an agent (Tempest 0.45; features `read`, `input`
// and `seen`). The rules are in tempest3's `docs/companion-api.md`,
// "Reading and answering an agent".

/// `GET /v1/agents/{id}/screen`: what is on an agent's screen now.
public struct AgentScreen: Codable, Sendable, Equatable {
    public var agentId: String
    /// This run of the daemon. Input carries it back.
    public var epoch: String
    /// Names what is on the screen, for `keys` to carry back. Opaque.
    public var screen: String
    /// Names this answer exactly, for the next `?since=`. Opaque.
    public var version: String
    /// Whether `since` was this `version`. Then there is no `text`.
    public var unchanged: Bool
    /// The screen as plain text. Nil when `unchanged`.
    public var text: String?
    /// How `text` is drawn. Nil when that is not known just now, when
    /// `unchanged`, and from daemons before 0.63.
    public var colors: TextColors?
    /// Whether the top of `text` was cut off for size.
    public var truncated: Bool
    /// The terminal's size in cells.
    public var columns: UInt16
    public var rows: UInt16
    public var status: AgentStatus
    public var needs: String?
    /// How many turns it had finished when this was read, for `seen`.
    public var turn: UInt64
    /// Why input would be refused now, as the error kind it would get;
    /// nil when it would be taken.
    public var inputRefused: String?

    public init(
        agentId: String, epoch: String, screen: String, version: String, unchanged: Bool = false,
        text: String? = nil, colors: TextColors? = nil, truncated: Bool = false,
        columns: UInt16 = 80, rows: UInt16 = 24,
        status: AgentStatus, needs: String? = nil, turn: UInt64 = 0, inputRefused: String? = nil
    ) {
        self.agentId = agentId
        self.epoch = epoch
        self.screen = screen
        self.version = version
        self.unchanged = unchanged
        self.text = text
        self.colors = colors
        self.truncated = truncated
        self.columns = columns
        self.rows = rows
        self.status = status
        self.needs = needs
        self.turn = turn
        self.inputRefused = inputRefused
    }

    /// `inputRefused` as an error kind. One this build does not know is
    /// `.unknown`, and still means refused.
    public var refusal: ErrorKind? {
        inputRefused.map(ErrorKind.init(rawValue:))
    }
}

/// `GET /v1/agents/{id}/history`: an agent's screen and what is above it.
public struct AgentHistory: Codable, Sendable, Equatable {
    public var agentId: String
    public var text: String
    /// How `text` is drawn. Nil when that is not known, and from daemons
    /// before 0.63.
    public var colors: TextColors?
    /// Whether the top of `text` was cut off for size.
    public var truncated: Bool
    /// False when there is more above that could not be read just now.
    public var complete: Bool

    public init(
        agentId: String, text: String, colors: TextColors? = nil, truncated: Bool = false,
        complete: Bool = true
    ) {
        self.agentId = agentId
        self.text = text
        self.colors = colors
        self.truncated = truncated
        self.complete = complete
    }
}

/// A key `POST /v1/agents/{id}/keys` can press. The daemon refuses any
/// other as `bad_request`, so the app offers only those in `all`.
public struct Key: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let enter = Key(rawValue: "enter")
    public static let esc = Key(rawValue: "esc")
    public static let tab = Key(rawValue: "tab")
    public static let shiftTab = Key(rawValue: "shiftTab")
    public static let up = Key(rawValue: "up")
    public static let down = Key(rawValue: "down")
    public static let left = Key(rawValue: "left")
    public static let right = Key(rawValue: "right")
    public static let space = Key(rawValue: "space")
    public static let backspace = Key(rawValue: "backspace")
    public static let pageUp = Key(rawValue: "pageUp")
    public static let pageDown = Key(rawValue: "pageDown")
    public static let ctrlC = Key(rawValue: "ctrlC")
    public static let yes = Key(rawValue: "y")
    public static let no = Key(rawValue: "n")

    /// `0` to `9`.
    public static func digit(_ digit: Int) -> Key {
        Key(rawValue: String(min(max(digit, 0), 9)))
    }

    /// Every key of the schema's `Key`.
    public static let all: [Key] =
        [
            .enter, .esc, .tab, .shiftTab, .up, .down, .left, .right, .space, .backspace,
            .pageUp, .pageDown, .ctrlC,
        ] + (0...9).map(Key.digit) + [.yes, .no]
}

/// The body of `POST /v1/agents/{id}/send`: a message from the user.
public struct SendRequest: Codable, Sendable, Equatable {
    /// Made by the phone, new for each thing its user does, and the same
    /// again only to retry one that got no answer.
    public var requestId: String
    /// The daemon's run, from an `AgentScreen` or a snapshot.
    public var epoch: String
    /// What to type. Enter is pressed after it.
    public var text: String

    public init(requestId: String, epoch: String, text: String) {
        self.requestId = requestId
        self.epoch = epoch
        self.text = text
    }
}

/// The body of `POST /v1/agents/{id}/keys`.
public struct KeyRequest: Codable, Sendable, Equatable {
    public var requestId: String
    public var epoch: String
    /// The `screen` of the `AgentScreen` the user was looking at.
    public var screen: String
    public var key: Key

    public init(requestId: String, epoch: String, screen: String, key: Key) {
        self.requestId = requestId
        self.epoch = epoch
        self.screen = screen
        self.key = key
    }
}

/// The body of `POST /v1/agents/{id}/interrupt`.
public struct InterruptRequest: Codable, Sendable, Equatable {
    public var requestId: String
    public var epoch: String

    public init(requestId: String, epoch: String) {
        self.requestId = requestId
        self.epoch = epoch
    }
}

/// The reply to `send`, `keys` and `interrupt`: it was done.
public struct InputReply: Codable, Sendable, Equatable {
    public var requestId: String
    /// Whether it had been done already, for an earlier request with this
    /// id. Nothing was typed this time.
    public var repeated: Bool
    /// For `interrupt`, whether the agent was seen to stop; nil when it
    /// does not report its status, and for the others.
    public var stopped: Bool?

    public init(requestId: String, repeated: Bool = false, stopped: Bool? = nil) {
        self.requestId = requestId
        self.repeated = repeated
        self.stopped = stopped
    }
}

/// The body of `POST /v1/agents/{id}/seen`.
public struct SeenRequest: Codable, Sendable, Equatable {
    /// The `turn` of the `AgentScreen` the user looked at.
    public var turn: UInt64

    public init(turn: UInt64) { self.turn = turn }
}

/// The reply to `POST /v1/agents/{id}/seen`.
public struct SeenReply: Codable, Sendable, Equatable {
    public var agentId: String
    /// The last turn marked as seen now.
    public var seenTurn: UInt64

    public init(agentId: String, seenTurn: UInt64) {
        self.agentId = agentId
        self.seenTurn = seenTurn
    }
}
