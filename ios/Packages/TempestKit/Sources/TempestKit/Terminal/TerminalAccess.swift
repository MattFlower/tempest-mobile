/// What the phone may do with live terminals, from `hello` alone (CLAUDE.md
/// rule 2): its features, and the Mac's "Allow typing into shells" switch.
public struct TerminalAccess: Sendable, Equatable {
    /// `terminal-stream`: a terminal can be watched live. Without it a
    /// shell opens the placeholder and an agent has only its text screen.
    public var stream: Bool
    /// `terminal-input`: typing on the stream. It needs `stream` too.
    public var input: Bool
    /// `shellInput`: the Mac's user allows typing into shells. Absent
    /// (an older daemon, or a `hello` asked without a session) means off.
    public var shellInput: Bool

    public init(stream: Bool, input: Bool, shellInput: Bool = false) {
        self.stream = stream
        self.input = stream && input
        self.shellInput = self.input && shellInput
    }

    public init(hello: Hello?) {
        self.init(
            stream: hello?.supports(.terminalStream) ?? false,
            input: hello?.supports(.terminalInput) ?? false,
            shellInput: hello?.shellInput ?? false)
    }

    public static let none = TerminalAccess(stream: false, input: false)
}

extension AgentAccess {
    /// Where a row of the list leads, with live terminals counted: an
    /// agent to its screen (which offers the live terminal from there), a
    /// shell to its live terminal, and either to the placeholder when the
    /// Mac's Tempest offers neither.
    public func destination(for item: ListItem, terminals: TerminalAccess) -> Destination {
        if item.isAgent && read { return .agent }
        return terminals.stream ? .terminal : .placeholder
    }
}
