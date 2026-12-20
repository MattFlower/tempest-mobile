/// What the phone may do with an agent, from `hello`'s features alone
/// (CLAUDE.md rule 2): never from a version number.
public struct AgentAccess: Sendable, Equatable {
    /// `read`: the agent screen can be shown. Without it a row of the list
    /// opens the placeholder, as before Tempest 0.45.
    public var read: Bool
    /// `input`: the reply box and the keys. It needs `read` too, since a
    /// key carries the screen it answers.
    public var input: Bool
    /// `seen`: reading on the phone clears the desktop's blue dot.
    public var seen: Bool

    public init(read: Bool, input: Bool, seen: Bool) {
        self.read = read
        self.input = read && input
        self.seen = read && seen
    }

    public init(hello: Hello?) {
        self.init(
            read: hello?.supports(.read) ?? false, input: hello?.supports(.input) ?? false,
            seen: hello?.supports(.seen) ?? false)
    }

    public static let none = AgentAccess(read: false, input: false, seen: false)

    /// Where a row of the list leads.
    public enum Destination: Sendable, Equatable {
        /// The agent screen.
        case agent
        /// What the list knows, and no more: a terminal (session 8), or an
        /// agent of a Mac whose Tempest does not offer `read`.
        case placeholder
    }

    public func destination(for item: ListItem) -> Destination {
        item.isAgent && read ? .agent : .placeholder
    }
}
