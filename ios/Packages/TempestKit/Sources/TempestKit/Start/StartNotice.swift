import Foundation

/// What is said about a start: that it goes on, how it ended, and what the
/// user can do then.
public struct StartNotice: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Start the agent in the worktree that has the name already.
        case useExisting(WorktreeChoice)
        /// Make the branch the repository does not have.
        case makeBranch
    }

    /// The daemon's error kind, when it gave one this build knows.
    public var kind: ErrorKind?
    public var title: String
    public var detail: String
    public var action: Action?

    public init(
        kind: ErrorKind? = nil, title: String, detail: String, action: Action? = nil
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.action = action
    }
}

extension WorkStart {
    private var agentName: String { agentKind?.displayName ?? "The agent" }

    /// "Claude in fix-login", "The worktree fix-login".
    public var what: String {
        agentKind == nil ? "The worktree \(worktreeName)" : "\(agentName) in \(worktreeName)"
    }

    /// What is going on, in a few words.
    public func title(_ progress: StartProgress) -> String {
        switch progress {
        case .noAnswer: "No answer from the Mac"
        case .looking: "Looking for \(makesWorktree ? worktreeName : agentName) on the Mac…"
        case .asking, .working:
            makesWorktree ? "Making \(worktreeName)…" : "Starting \(agentName) in \(worktreeName)…"
        }
    }

    public func detail(_ progress: StartProgress) -> String {
        switch progress {
        case .asking:
            makesWorktree
                ? "In \(repoName)\(agentKind == nil ? "" : ", and \(agentName) in it")."
                : "In \(repoName)."
        case .working:
            makesWorktree
                ? "It can take minutes: a big checkout, or the repository's prepare script. It goes on by itself on the Mac."
                : "The Mac is still at it. It goes on by itself there."
        case .noAnswer:
            isUnderWay
                ? "It was under way. The Mac is asked how it went when it answers again."
                : "It may or may not have arrived. The Mac is asked again when it answers; nothing is started twice."
        case .looking:
            "The Mac can't be asked about it any more, so this phone looks for it there."
        }
    }

    /// How it ended, in words. Nil while it goes on.
    public var ending: StartNotice? {
        guard let outcome else { return nil }
        let nothing = "Nothing was started\(makesWorktree ? " and no worktree was made" : "")."
        switch outcome {
        case .started:
            return StartNotice(
                title: "\(agentName) started", detail: "In \(worktreeName), \(repoName).")
        case .made(let worktree):
            return StartNotice(title: "\(worktree.name) is made", detail: "In \(repoName).")
        case .agentFailed(let worktree, let error?):
            return StartNotice(
                kind: error.kind,
                title: "\(worktree.name) is made, but \(agentName) didn't start",
                detail: Self.sentence(error.message)
                    + "You can start an agent in it. The worktree isn't made again.")
        case .agentFailed(let worktree, nil):
            return StartNotice(
                title: "\(worktree.name) is made, but \(agentName) didn't start",
                detail:
                    "Tempest's phone service on the Mac restarted in between, and may have cut the repository's prepare script short. You can start an agent in it."
            )
        case .uncertain(let error):
            return StartNotice(
                kind: error?.kind, title: "It may have started",
                detail:
                    "The Mac can't say whether \(what) was started. Look in the list before you start it again.\(Self.said(error))"
            )
        case .notFound:
            return StartNotice(
                title: "Nothing was started",
                detail:
                    "The Mac didn't say how it went, and has no sign of \(makesWorktree ? "it" : "an agent from it"). You can start it again."
            )
        case .refused(let error):
            return refusal(error, nothing: nothing)
        }
    }

    private func refusal(_ error: APIError, nothing: String) -> StartNotice {
        func notice(_ title: String, _ detail: String, action: StartNotice.Action? = nil)
            -> StartNotice
        {
            StartNotice(kind: error.kind, title: title, detail: detail, action: action)
        }
        let message = Self.sentence(error.message)
        switch error.kind {
        case .worktreeExists:
            return notice(
                "\(worktreeName) is taken",
                "\(repoName) has a worktree with that name already. \(nothing) Choose another name."
            )
        case .branchNotFound:
            return notice(
                "No branch \(draft.branchName)",
                "\(repoName) has no branch with that name, here or on a remote. \(nothing)",
                action: .makeBranch)
        case .createFailed:
            return notice("The worktree couldn't be made", "\(message)\(nothing)")
        case .agentNotAvailable:
            return notice("\(agentName) isn't installed on the Mac", "\(message)\(nothing)")
        case .bypassRefused:
            return notice("\(agentName) can't be started from the phone", "\(message)\(nothing)")
        case .launchFailed:
            return notice(
                "\(agentName) didn't start", "\(message)It isn't running. You can try again.")
        case .hostNotSupported:
            return notice(
                "Not on another machine",
                "Agents on an SSH host are started on the Mac, not from the phone. \(nothing)")
        case .shellInputOff:
            return notice(
                "A line starts with !",
                "An agent runs such a line as a shell command, and the phone may not do that. \(nothing) Take out the !, or turn on “Allow typing into shells” on the Mac, in Tempest's Settings → Phone."
            )
        case .repositoryNotFound:
            return notice(
                "\(repoName) is no longer in Tempest", "\(nothing) Choose another repository.")
        case .worktreeNotFound:
            return notice(
                "\(worktreeName) is no longer in Tempest", "\(nothing) Choose another worktree.")
        case .tooBusy:
            return notice("The Mac is busy", "\(nothing) Try again in a moment.")
        case .herdrCoreUnavailable:
            return notice(
                "Tempest's terminals aren't running",
                "\(nothing) Open Tempest on the Mac, and try again.")
        case .notFound:
            return notice(
                "This Mac can't start work from the phone", "\(nothing) Update Tempest on the Mac.")
        case .requestIdReused:
            return notice(
                "The app mixed up two requests",
                "That is a fault in this app. \(nothing) Starting it again makes a fresh request.")
        case .badRequest:
            return notice("The Mac didn't accept that", "\(message)\(nothing)")
        default:
            return notice("The Mac couldn't do that", "\(message)\(nothing)")
        }
    }

    /// The Mac's words with a full stop and a space after them, to go on
    /// from; nothing if it had none.
    private static func sentence(_ message: String) -> String {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = message.last else { return "" }
        return ".!?…".contains(last) ? "\(message) " : "\(message). "
    }

    private static func said(_ error: APIError?) -> String {
        guard let error, error.kind != .deliveryUnknown, !error.message.isEmpty else { return "" }
        return " The Mac said: \(error.message)"
    }
}
