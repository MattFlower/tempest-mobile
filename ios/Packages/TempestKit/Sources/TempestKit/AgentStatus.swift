/// An agent's status as the daemon reports it, matching the desktop sidebar.
///
/// The API only grows within `/v1`, so the daemon may send a status this build
/// has never heard of. That decodes as `.unknown` and is drawn as a grey dot,
/// never as a decoding failure (PLAN.md section 3, rule 2).
public enum AgentStatus: Sendable, Hashable {
    case working
    case needsInput
    case finishedUnseen
    case idle
    case exited
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "working": self = .working
        case "needsInput": self = .needsInput
        case "finishedUnseen": self = .finishedUnseen
        case "idle": self = .idle
        case "exited": self = .exited
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .working: "working"
        case .needsInput: "needsInput"
        case .finishedUnseen: "finishedUnseen"
        case .idle: "idle"
        case .exited: "exited"
        case .unknown(let raw): raw
        }
    }
}

extension AgentStatus: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
