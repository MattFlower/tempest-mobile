import Foundation

/// One thing the user did to an agent from the phone.
public enum InputAction: Sendable, Equatable {
    /// A message: typed, then Enter.
    case send(String)
    /// One named key, for the screen with this `screen` hash.
    case key(Key, screen: String)
    /// Esc until it stops working.
    case interrupt

    /// "wasn't typed", "wasn't pressed": what did not happen, in words.
    var notDone: String {
        switch self {
        case .send: "Your message wasn't typed"
        case .key(let key, _): "\(key.name) wasn't pressed"
        case .interrupt: "The agent wasn't interrupted"
        }
    }

    var maybeDone: String {
        switch self {
        case .send: "Your message may or may not have been typed"
        case .key(let key, _): "\(key.name) may or may not have been pressed"
        case .interrupt: "The agent may or may not have been interrupted"
        }
    }
}

extension Key {
    /// What the key is called on its button and in messages.
    public var name: String {
        switch self {
        case .enter: "Enter"
        case .esc: "Esc"
        case .tab: "Tab"
        case .shiftTab: "Shift-Tab"
        case .up: "Up"
        case .down: "Down"
        case .left: "Left"
        case .right: "Right"
        case .space: "Space"
        case .backspace: "Backspace"
        case .pageUp: "Page Up"
        case .pageDown: "Page Down"
        case .ctrlC: "Ctrl-C"
        default: rawValue
        }
    }
}

/// What the agent screen says after an input was refused, went unanswered,
/// or needs a word: what happened, and what the user can do about it.
public struct InputNotice: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Ask again with the same request id: nothing is typed twice.
        case retry
        /// Send the message with its lines joined into one.
        case sendAsOneLine
    }

    /// The daemon's error kind, when it gave one this build knows.
    public var kind: ErrorKind?
    public var title: String
    public var detail: String
    public var action: Action?

    public init(kind: ErrorKind? = nil, title: String, detail: String, action: Action? = nil) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.action = action
    }

    /// No answer came. `canRetry` is false once it is too long ago for the
    /// daemon to be sure to remember the request.
    static func unanswered(_ action: InputAction, error: CompanionError, canRetry: Bool)
        -> InputNotice
    {
        InputNotice(
            title: "No answer from the Mac",
            detail: canRetry
                ? "\(action.maybeDone). Trying again is safe: it is never done twice."
                : "\(action.maybeDone). Look at the screen before doing it again.",
            action: canRetry ? .retry : nil)
    }

    /// The daemon refused `action`. `retried` says that an earlier try of
    /// the same request got no answer, so "nothing was typed" cannot be
    /// claimed where the daemon may have forgotten it.
    static func refusal(
        _ error: CompanionError, for action: InputAction, retried: Bool = false,
        host: String? = nil
    ) -> InputNotice {
        guard case .api(let api, _) = error else {
            return InputNotice(title: action.notDone, detail: error.localizedDescription)
        }
        let kind = api.kind.handledAs
        let nothing = "\(action.notDone)."
        func notice(_ title: String, _ detail: String, action: Action? = nil) -> InputNotice {
            InputNotice(kind: kind, title: title, detail: detail, action: action)
        }
        switch kind {
        case .shellInputOff:
            if case .send(let text) = action,
                text.split(separator: "\n").contains(where: {
                    $0.drop(while: \.isWhitespace).first.map { "!！".contains($0) } ?? false
                })
            {
                return notice(
                    "Not sent: it would run in a shell",
                    "An agent runs a line that starts with ! as a shell command, and the phone never types into a shell. Send it without the !."
                )
            }
            return notice(
                "The phone doesn't type into shells",
                "\(nothing) What's in this terminal now is a shell, or can't be told from one. If the agent's own prompt is in shell mode (!), Esc or Backspace leaves it; otherwise answer on the Mac."
            )
        case .agentNotRunning:
            return notice("This agent has ended", "\(nothing) You can still read what it left.")
        case .agentNeedsInput:
            return notice(
                "The agent is waiting at a prompt",
                "\(nothing) Answer the prompt with the keys first, then send your message.")
        case .screenChanged:
            return notice(
                "The screen changed",
                "\(nothing) What you answered is no longer there. This is the screen now: press again if it still applies."
            )
        case .epochChanged:
            return retried
                ? notice(
                    "Tempest's phone service restarted",
                    "\(action.maybeDone): the first try got no answer, and the Mac has forgotten it. Look at the screen before doing it again."
                )
                : notice(
                    "Tempest's phone service restarted",
                    "\(nothing) This is the screen now: do it again if it still applies.")
        case .deliveryUnknown:
            return notice(
                "It may or may not have arrived",
                "\(action.maybeDone). Look at the screen before doing it again.")
        case .multilineUnsafe:
            return notice(
                "Several lines can't be sent there now",
                "\(nothing) It can go as one line instead.", action: .sendAsOneLine)
        case .hostUnreachable:
            return notice(
                "Can't reach \(host ?? "the agent's machine")",
                "\(nothing) The Mac has lost its connection to \(host ?? "the machine this agent runs on"). What is shown is what was last read."
            )
        case .agentChanged:
            return notice(
                "Another terminal took this agent's place",
                "\(nothing) This is the screen now: do it again if it still applies.")
        case .agentNotFound:
            return notice("This agent is gone", "\(nothing) Its terminal was removed on the Mac.")
        case .tooBusy:
            return notice(
                "The Mac is busy",
                "\(nothing) Somebody may be typing on the Mac. Try again in a moment.")
        case .requestIdReused:
            return notice(
                "The app mixed up two requests",
                "\(nothing) That is a fault in this app. Doing it again makes a fresh request.")
        case .herdrCoreUnavailable, .notPaired:
            return notice(action.notDone, error.localizedDescription)
        case .unauthorized:
            return notice(
                action.notDone, "The Mac didn't accept this phone's session. Try again.")
        case .badRequest:
            return notice(action.notDone, "The Mac didn't accept the request: \(api.message)")
        default:
            // `internal`, and every kind this build does not know. Such a
            // kind may be a refusal or not, so nothing is claimed.
            let said = api.message.isEmpty ? "" : " The Mac said: \(api.message)"
            return notice(
                "The Mac couldn't do that",
                "\(action.maybeDone). Look at the screen before doing it again.\(said)")
        }
    }
}
