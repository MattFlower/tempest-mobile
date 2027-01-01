import Foundation

/// One thing the user asked to be started, from the tap until they have
/// seen how it ended. Kept on the phone, so that closing the app in between
/// neither loses it nor starts it twice.
public struct WorkStart: Codable, Sendable, Equatable, Identifiable {
    /// What was asked, word for word: the daemon takes the same id again
    /// only with the same request.
    public enum Request: Codable, Sendable, Equatable {
        case launch(LaunchRequest)
        case create(CreateWorktreeRequest)
    }

    /// How it ended.
    public enum Outcome: Codable, Sendable, Equatable {
        /// The agent runs.
        case started(agent: String)
        /// The worktree is made, and no agent was asked for.
        case made(WorktreeChoice)
        /// The worktree is made and its agent did not start: why, or nil if
        /// that is not known, since the daemon restarted in between.
        case agentFailed(WorktreeChoice, APIError?)
        /// Nothing was started and no worktree was made.
        case refused(APIError)
        /// It may have been started, and nobody can say.
        case uncertain(APIError?)
        /// No answer came, and the Mac has nothing of it: nothing was
        /// started, or what was has been removed since.
        case notFound
    }

    /// The `requestId`: an agent started for it carries it.
    public var id: String
    public var request: Request
    /// This phone, as the Mac knows it. Paired again it is another, and the
    /// Mac knows nothing of what it asked before.
    public var phoneId: String
    /// What the form had, to put back if it comes to nothing.
    public var draft: StartDraft
    /// What to call the place: the worktree, and its repository.
    public var worktreeName: String
    public var repoName: String
    public var askedAt: Date
    /// Whether the Mac has said that it is under way.
    public var isUnderWay = false
    /// Whether a try got no answer, so that it may have been taken.
    public var wentUnanswered = false
    /// The Mac can't be asked about it any more: the daemon restarted, or it
    /// is too long ago. What came of it is looked up in the lists instead.
    public var isForgotten = false
    public var outcome: Outcome?
    /// What the Mac had to say beside that, for people.
    public var notes: [String] = []

    public var epoch: String {
        switch request {
        case .launch(let request): request.epoch
        case .create(let request): request.epoch
        }
    }

    public var agentKind: AgentKind? {
        switch request {
        case .launch(let request): request.agent.kind
        case .create(let request): request.agent?.kind
        }
    }

    public var makesWorktree: Bool {
        if case .create = request { return true }
        return false
    }
}

/// How a start stands while it has no outcome, for the screen.
public enum StartProgress: Sendable, Equatable {
    /// Asked just now.
    case asking
    /// The Mac has said that it is under way.
    case working
    /// The Mac does not answer. It is asked again when it does.
    case noAnswer
    /// The daemon restarted, or it was long ago: looking in the Mac's lists.
    case looking
}
