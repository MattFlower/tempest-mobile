import Foundation

// Live terminals (features `terminal-stream` and `terminal-input`). The
// rules are in tempest3's `docs/companion-api.md`, "Live terminals".
//
// `GET /v1/terminals/{id}/stream` is a WebSocket. Its binary messages are
// the terminal's output one way and the bytes to type the other; they have
// no type here. Its text messages, from the daemon, are these.

/// One text message on a terminal's stream.
public enum StreamMessage: Sendable, Equatable {
    /// The terminal is this size, and the output that follows begins with
    /// a whole repaint of it. Sent first, and before every later repaint.
    case screen(columns: UInt16, rows: UInt16, reason: ScreenReason)
    /// Whether typing would be refused now, as the error kind it would
    /// get; nil when it would be taken. A hint: each frame typed is judged
    /// when it arrives.
    case input(refused: ErrorKind?)
    /// Something the phone sent was not typed, or not all of it.
    case refused(kind: ErrorKind, message: String)
    /// The stream is over; the daemon closes it after this.
    case ended(reason: EndReason, exitCode: Int32?)
    /// Sent after 15 s with nothing else.
    case heartbeat
    /// A type this build does not know: ignored.
    case unknown(type: String)
}

extension StreamMessage: Codable {
    private enum Key: String, CodingKey {
        case type, columns, rows, reason, refused, kind, message, exitCode
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "screen":
            self = .screen(
                columns: try container.decode(UInt16.self, forKey: .columns),
                rows: try container.decode(UInt16.self, forKey: .rows),
                reason: try container.decode(ScreenReason.self, forKey: .reason))
        case "input":
            self = .input(refused: try container.decodeIfPresent(ErrorKind.self, forKey: .refused))
        case "refused":
            self = .refused(
                kind: try container.decode(ErrorKind.self, forKey: .kind),
                message: try container.decode(String.self, forKey: .message))
        case "ended":
            self = .ended(
                reason: try container.decode(EndReason.self, forKey: .reason),
                exitCode: try container.decodeIfPresent(Int32.self, forKey: .exitCode))
        case "heartbeat":
            self = .heartbeat
        default:
            self = .unknown(type: type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        switch self {
        case .screen(let columns, let rows, let reason):
            try container.encode("screen", forKey: .type)
            try container.encode(columns, forKey: .columns)
            try container.encode(rows, forKey: .rows)
            try container.encode(reason, forKey: .reason)
        case .input(let refused):
            try container.encode("input", forKey: .type)
            try container.encode(refused, forKey: .refused)
        case .refused(let kind, let message):
            try container.encode("refused", forKey: .type)
            try container.encode(kind, forKey: .kind)
            try container.encode(message, forKey: .message)
        case .ended(let reason, let exitCode):
            try container.encode("ended", forKey: .type)
            try container.encode(reason, forKey: .reason)
            try container.encode(exitCode, forKey: .exitCode)
        case .heartbeat:
            try container.encode("heartbeat", forKey: .type)
        case .unknown(let type):
            try container.encode(type, forKey: .type)
        }
    }
}

/// Why a `screen` message was sent. One this build does not know is
/// treated like any other: resize, and let the repaint replace the screen.
public enum ScreenReason: Sendable, Hashable {
    /// The stream has just opened.
    case open
    /// The terminal's size changed.
    case resized
    /// The phone was too slow, and output was skipped.
    case lagged
    /// The daemon lost the terminal and found it again.
    case reattached
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "open": self = .open
        case "resized": self = .resized
        case "lagged": self = .lagged
        case "reattached": self = .reattached
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .open: "open"
        case .resized: "resized"
        case .lagged: "lagged"
        case .reattached: "reattached"
        case .unknown(let raw): raw
        }
    }
}

extension ScreenReason: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Why a stream ended. One this build does not know is handled as
/// `unavailable`.
public enum EndReason: Sendable, Hashable {
    /// The terminal's program ended.
    case exited
    /// The terminal could not be reached for a minute.
    case unavailable
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "exited": self = .exited
        case "unavailable": self = .unavailable
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .exited: "exited"
        case .unavailable: "unavailable"
        case .unknown(let raw): raw
        }
    }

    /// What to act on: an unknown value is handled as `unavailable`.
    public var handledAs: EndReason {
        if case .unknown = self { return .unavailable }
        return self
    }
}

extension EndReason: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
