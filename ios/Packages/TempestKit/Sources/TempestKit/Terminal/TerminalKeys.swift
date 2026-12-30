import Foundation

/// A key of the bar above the keyboard, as the bytes a terminal sends.
public enum TerminalKey: Sendable, Hashable {
    case esc
    case tab
    case up
    case down
    case left
    case right
    /// Delete forward, the character under the cursor. The phone's own
    /// keyboard has only the other one, Backspace.
    case delete
    /// A character the phone's keyboard keeps two screens away.
    case character(Character)

    /// `applicationCursor` is the terminal's DECCKM mode, which changes
    /// what the arrows send.
    public func bytes(applicationCursor: Bool = false) -> Data {
        let lead: [UInt8] = applicationCursor ? [0x1b, 0x4f] : [0x1b, 0x5b]
        switch self {
        case .esc: return Data([0x1b])
        case .tab: return Data([0x09])
        case .up: return Data(lead + [0x41])
        case .down: return Data(lead + [0x42])
        case .right: return Data(lead + [0x43])
        case .left: return Data(lead + [0x44])
        case .delete: return Data([0x1b, 0x5b, 0x33, 0x7e])
        case .character(let character): return Data(String(character).utf8)
        }
    }

    public var name: String {
        switch self {
        case .esc: "Escape"
        case .tab: "Tab"
        case .up: "Up"
        case .down: "Down"
        case .left: "Left"
        case .right: "Right"
        case .delete: "Delete forward"
        case .character(let character): String(character)
        }
    }
}

/// What a terminal's keyboard does to bytes before they are sent.
public enum TerminalInput {
    /// One key with Ctrl held, as a terminal sends it. A letter becomes
    /// its control character (Ctrl-C is 3); an arrow, Home or End gets the
    /// Ctrl modifier (`CSI 1;5 A`). Anything else, and anything that is
    /// more than one key, goes as it is.
    public static func withControl(_ bytes: Data) -> Data {
        let all = [UInt8](bytes)
        if all.count == 1 {
            switch all[0] {
            case 0x40...0x5f, 0x61...0x7a: return Data([all[0] & 0x1f])
            case 0x20, 0x32: return Data([0x00])  // Ctrl-Space, Ctrl-2
            case 0x33...0x37: return Data([all[0] - 0x33 + 0x1b])  // Ctrl-3 … Ctrl-7
            case 0x2f: return Data([0x1f])  // Ctrl-/
            case 0x38, 0x3f: return Data([0x7f])  // Ctrl-8, Ctrl-?
            default: return bytes
            }
        }
        // ESC [ A or ESC O A: an arrow, Home (H) or End (F).
        if all.count == 3, all[0] == 0x1b, all[1] == 0x5b || all[1] == 0x4f,
            [0x41, 0x42, 0x43, 0x44, 0x46, 0x48].contains(all[2])
        {
            return Data([0x1b, 0x5b, 0x31, 0x3b, 0x35, all[2]])
        }
        return bytes
    }

    /// How many lines `text` holds: one more than its line breaks, not
    /// counting one at the very end.
    public static func lineCount(_ text: String) -> Int {
        var count = 1 + text.count(where: \.isNewline)
        if let end = text.last, end.isNewline { count -= 1 }
        return max(count, 1)
    }

    /// Whether pasting `text` could run something without another key:
    /// it holds a line break anywhere, the last character included.
    public static func hasLineBreak(_ text: String) -> Bool {
        text.contains(where: \.isNewline)
    }

    /// `text` as a terminal pastes it. Each line break is a carriage
    /// return, as Enter is. When the program asked for bracketed paste the
    /// text goes between its markers, and an end marker inside the text is
    /// taken out, so that what is pasted cannot end the paste early.
    public static func pasted(_ text: String, bracketed: Bool) -> Data {
        var text = text.replacingOccurrences(of: "\r\n", with: "\r")
        text = String(text.map { $0.isNewline ? "\r" : $0 })
        guard bracketed else { return Data(text.utf8) }
        // Until none is left: taking one out can join the pieces around
        // it into another.
        while text.contains("\u{1b}[201~") {
            text = text.replacingOccurrences(of: "\u{1b}[201~", with: "")
        }
        return Data("\u{1b}[200~\(text)\u{1b}[201~".utf8)
    }

    /// `bytes` in pieces of at most `limit`, never cutting a UTF-8
    /// character in two. `limit` is at least 4, the longest character.
    public static func frames(_ bytes: Data, limit: Int = CompanionAPI.maxTypedFrame) -> [Data] {
        precondition(limit >= 4, "a frame must hold a whole UTF-8 character")
        guard bytes.count > limit else { return bytes.isEmpty ? [] : [bytes] }
        let all = [UInt8](bytes)
        var frames: [Data] = []
        var start = 0
        while start < all.count {
            var end = min(start + limit, all.count)
            // Back off a continuation byte (10xxxxxx), to the start of its character.
            while end < all.count, end > start + 1, all[end] & 0xc0 == 0x80 { end -= 1 }
            frames.append(Data(all[start..<end]))
            start = end
        }
        return frames
    }
}

/// What the terminal screen says after the daemon refused something typed:
/// what happened, and what the user can do about it.
public struct TerminalNotice: Sendable, Equatable {
    /// The daemon's error kind, when this build knows it.
    public var kind: ErrorKind?
    public var title: String
    public var detail: String

    public init(kind: ErrorKind? = nil, title: String, detail: String) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }

    /// How to allow typing into shells. Only the Mac can.
    public static let howToAllowShells =
        "To type here, turn on “Allow typing into shells” in Tempest on the Mac: Settings → Phone. It can't be turned on from the phone."

    /// A `refused` message on the stream: `kind`, and the daemon's own
    /// words. `isAgent` says whether the terminal was opened as an agent's.
    public static func refusal(_ kind: ErrorKind, message: String, isAgent: Bool) -> TerminalNotice
    {
        let handled = kind.handledAs
        let said = message.isEmpty ? "" : " The Mac said: \(message)"
        func notice(_ title: String, _ detail: String) -> TerminalNotice {
            TerminalNotice(kind: handled, title: title, detail: detail)
        }
        switch handled {
        case .shellInputOff:
            return isAgent
                ? notice(
                    "Not typed: it could reach a shell",
                    "The agent's prompt is in shell mode (!), a shell runs in its terminal, or the key opens something over the agent. Esc, ⌫ and Ctrl-C still go through.\(said)"
                )
                : notice("Typing into shells is off", "Nothing was typed. \(howToAllowShells)")
        case .multilineUnsafe:
            return notice(
                "Too many lines at once",
                "Nothing of it was typed. An agent takes a few lines at a time here, so that each can be checked on its screen. Send it as a message from the agent's screen instead."
            )
        case .agentNotRunning:
            return notice("The program has ended", "Nothing was typed.")
        case .agentChanged:
            return notice(
                "Another terminal took this one's place",
                "Nothing was typed into it. Look at the screen, and type again if it still applies."
            )
        case .herdrCoreUnavailable:
            return notice(
                "The terminal isn't attached just now",
                "Nothing was typed. The Mac is finding the terminal again; type once the screen is back."
            )
        case .hostUnreachable:
            return notice(
                "The Mac can't reach this terminal's machine", "What you typed did not get there.")
        case .tooBusy:
            return notice(
                "The Mac is busy",
                "What you typed was not taken. Somebody may be typing on the Mac. Try again in a moment."
            )
        default:
            // `internal`, and every kind this build does not know. Some of
            // the frame may have been typed before it was refused.
            return notice(
                "The Mac didn't type that",
                "Some of it may have been typed before it was refused: look at the screen.\(said)")
        }
    }
}
