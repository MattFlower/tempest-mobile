import Foundation

/// What may be started on a Mac from the phone, from `hello`'s features
/// alone (CLAUDE.md rule 2).
public struct StartAccess: Sendable, Equatable {
    /// `launch`: an agent in a worktree Tempest has.
    public var launch: Bool
    /// `create-worktree`: a new worktree.
    public var createWorktree: Bool

    public init(launch: Bool, createWorktree: Bool) {
        self.launch = launch
        self.createWorktree = createWorktree
    }

    public init(hello: Hello?) {
        self.init(
            launch: hello?.supports(.launch) ?? false,
            createWorktree: hello?.supports(.createWorktree) ?? false)
    }

    /// Whether there is anything to offer at all. An older Tempest has
    /// neither, and then nothing in the app speaks of starting.
    public var any: Bool { launch || createWorktree }
}

extension WorktreeRow {
    /// The worktree an agent can be started in from this row. None on an SSH
    /// host, where the phone can't start anything, nor in a folder that is
    /// no worktree of Tempest's.
    public var placeToStart: Worktree? {
        guard let worktree, worktree.host == nil else { return nil }
        return worktree
    }
}

extension ListItem {
    /// An agent started a moment ago that has reported nothing yet. Its
    /// terminal still runs the login shell that becomes it, or did when the
    /// daemon last looked, so input is refused as it is for a shell.
    public func isStarting(now: Date = .now) -> Bool {
        guard isAgent, dot == nil, let createdAt else { return false }
        return abs(now.timeIntervalSince1970 - Double(createdAt) / 1000) < 20
    }
}
