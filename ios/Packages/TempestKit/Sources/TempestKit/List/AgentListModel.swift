import Foundation

/// The phone's agent list, worked out from what the event stream says the
/// Mac has now. No SwiftUI: the views only draw it.
///
/// It is arranged as Tempest's sidebar arranges it (`docs/companion-api.md`,
/// "SSH host folders"): repositories in the daemon's order, each with its
/// worktrees, those on SSH hosts that belong to it after them, and those
/// hidden from the sidebar under a line of their own. Then a section for
/// each SSH host, with its plain folders and its own repositories. Each
/// worktree lists its agents and terminals. "Needs you" is the waiting
/// part of the desktop's Attention list (⌘⇧A).
public struct AgentListModel: Sendable, Equatable {
    /// Agents (and terminals) waiting for the person: those that need input,
    /// then those with a finished turn nobody has seen, each oldest first.
    public var needsYou: [ListItem]
    /// This Mac's repositories, in the sidebar's order.
    public var repos: [RepoGroup]
    /// SSH hosts with folders that belong to none of this Mac's repositories.
    public var hosts: [HostGroup]
    /// Agents and terminals whose worktree the daemon does not list, by
    /// folder. With a daemon that lists no worktrees, this is everything.
    public var elsewhere: [WorktreeRow]
    /// Whether the daemon offers terminals (`hello`'s `terminals`).
    public var showsTerminals: Bool

    public init(_ state: LiveState, hello: Hello?) {
        let showsTerminals = hello?.supports(.terminals) ?? false
        self.showsTerminals = showsTerminals
        // Each says its worktree's title, where the sidebar shows one.
        let titleOfID = Dictionary(
            state.worktrees.compactMap { worktree in worktree.title.map { (worktree.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        let titleOfPath = Dictionary(
            state.worktrees.compactMap { worktree in worktree.title.map { (worktree.path, $0) } },
            uniquingKeysWith: { first, _ in first })
        let items =
            (state.agents.map(ListItem.init)
            + (showsTerminals ? state.terminals.map(ListItem.init) : []))
            .map { item in
                var item = item
                let title =
                    item.worktreeId.flatMap { titleOfID[$0] } ?? titleOfPath[item.worktreePath]
                if let title, !title.isEmpty { item.worktreeTitle = title }
                return item
            }

        // Each item goes to the worktree it names, by id and else by path.
        var byWorktree: [String: [ListItem]] = [:]
        var homeless: [ListItem] = []
        let ids = Set(state.worktrees.map(\.id))
        let idOfPath = Dictionary(
            state.worktrees.map { ($0.path, $0.id) }, uniquingKeysWith: { first, _ in first })
        for item in items {
            if let id = item.worktreeId, ids.contains(id) {
                byWorktree[id, default: []].append(item)
            } else if let id = idOfPath[item.worktreePath] {
                byWorktree[id, default: []].append(item)
            } else {
                homeless.append(item)
            }
        }

        // Repositories of this Mac, then hosts, each in order of first mention.
        let localRepos = Set(state.worktrees.filter { $0.host == nil }.map(\.repoId))
        var repos: [RepoGroup] = []
        var hosts: [HostGroup] = []
        for worktree in state.worktrees {
            let row = WorktreeRow(
                worktree, items: Self.ordered(byWorktree[worktree.id] ?? []),
                machine: worktree.host)
            if worktree.host == nil || localRepos.contains(worktree.repoId) {
                Self.add(row, to: &repos, id: worktree.repoId, name: worktree.repoName)
            } else if let machine = worktree.host {
                if !hosts.contains(where: { $0.id == machine }) {
                    hosts.append(HostGroup(id: machine))
                }
                let index = hosts.firstIndex { $0.id == machine } ?? 0
                if worktree.repoId == "ssh://\(machine)" {
                    hosts[index].folders.append(row.withoutMachine)
                } else {
                    Self.add(
                        row.withoutMachine, to: &hosts[index].repos, id: worktree.repoId,
                        name: worktree.repoName)
                }
            }
        }
        self.repos = repos
        self.hosts = hosts

        var folders: [String] = []
        var elsewhere: [String: [ListItem]] = [:]
        for item in homeless {
            if elsewhere[item.worktreePath] == nil { folders.append(item.worktreePath) }
            elsewhere[item.worktreePath, default: []].append(item)
        }
        self.elsewhere = folders.map { path in
            let items = elsewhere[path] ?? []
            return WorktreeRow(
                folder: path, name: items.lazy.compactMap(\.worktreeName).first,
                items: Self.ordered(items))
        }

        needsYou =
            items
            .filter { $0.waitingRank != nil }
            .sorted { a, b in
                (a.waitingRank ?? 0, a.statusSince ?? .max, a.id)
                    < (b.waitingRank ?? 0, b.statusSince ?? .max, b.id)
            }
    }

    /// Nothing at all to list.
    public var isEmpty: Bool {
        repos.isEmpty && hosts.isEmpty && elsewhere.isEmpty
    }

    /// Every agent and terminal listed, wherever it is.
    public var allItems: [ListItem] {
        let rows =
            repos.flatMap(\.allRows)
            + hosts.flatMap { $0.folders + $0.repos.flatMap(\.allRows) } + elsewhere
        return rows.flatMap(\.items)
    }

    public func item(id: String) -> ListItem? {
        allItems.first { $0.id == id }
    }

    /// The agents and terminals the list shows, top to bottom, once each:
    /// "Needs you" repeats some, and those of hidden worktrees are folded.
    public var shownItems: [ListItem] {
        let rows =
            repos.flatMap(\.worktrees)
            + hosts.flatMap { $0.folders + $0.repos.flatMap(\.worktrees) } + elsewhere
        return rows.flatMap(\.items)
    }

    /// Within a worktree: in the order they started, as tabs open, oldest
    /// first. The daemon does not say the tabs' order.
    static func ordered(_ items: [ListItem]) -> [ListItem] {
        items.sorted { a, b in
            (a.createdAt ?? .max, a.label, a.id) < (b.createdAt ?? .max, b.label, b.id)
        }
    }

    private static func add(
        _ row: WorktreeRow, to groups: inout [RepoGroup], id: String, name: String
    ) {
        if !groups.contains(where: { $0.id == id }) {
            groups.append(RepoGroup(id: id, name: name))
        }
        let index = groups.firstIndex { $0.id == id } ?? 0
        if row.worktree?.hidden == true {
            groups[index].hidden.append(row)
        } else {
            groups[index].worktrees.append(row)
        }
    }
}

/// A repository, as the sidebar heads its worktrees.
public struct RepoGroup: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var worktrees: [WorktreeRow] = []
    /// Hidden from the sidebar: listed under "Hidden", folded.
    public var hidden: [WorktreeRow] = []

    var allRows: [WorktreeRow] { worktrees + hidden }
}

/// An SSH host, with the folders of it that belong to none of this Mac's
/// repositories.
public struct HostGroup: Sendable, Equatable, Identifiable {
    /// The machine's name.
    public var id: String
    public var name: String { id }
    /// Plain folders, straight under the machine.
    public var folders: [WorktreeRow] = []
    /// Repositories there, with their worktrees.
    public var repos: [RepoGroup] = []
}

/// One worktree (or host folder) and what runs in it.
public struct WorktreeRow: Sendable, Equatable, Identifiable {
    public var id: String
    /// Nil for a folder the daemon does not list as a worktree.
    public var worktree: Worktree?
    /// What to call it: the worktree's title when the user or an agent
    /// gave it one, as the sidebar shows, and its name otherwise.
    public var name: String
    /// The sidebar's dot beside it; nil for a folder it does not list.
    public var dot: StatusDot?
    /// For a host folder listed with one of this Mac's repositories, the
    /// machine it is on, as the sidebar tags it.
    public var machine: String?
    public var items: [ListItem]

    init(_ worktree: Worktree, items: [ListItem], machine: String?) {
        id = worktree.id
        self.worktree = worktree
        name = worktree.displayName
        dot = StatusDot(worktree: worktree)
        self.machine = machine
        self.items = items
    }

    init(folder path: String, name: String?, items: [ListItem]) {
        id = path
        worktree = nil
        self.name =
            name ?? path.split(separator: "/").last.map(String.init) ?? (path.isEmpty ? "—" : path)
        dot = nil
        machine = nil
        self.items = items
    }

    var withoutMachine: WorktreeRow {
        var row = self
        row.machine = nil
        return row
    }
}

/// An agent or a plain terminal, as a row of the list.
public struct ListItem: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case agent(AgentKind)
        /// `shell`, or another word the daemon sent.
        case terminal(String)
    }

    public var id: String
    public var kind: Kind
    public var label: String
    public var status: AgentStatus
    public var needs: String?
    public var statusSince: UInt64?
    public var createdAt: UInt64?
    public var exitCode: Int32?
    public var placement: Placement?
    public var host: String?
    public var worktreePath: String
    public var worktreeId: String?
    public var worktreeName: String?
    /// Its worktree's title, when it has one (from Tempest 0.45).
    public var worktreeTitle: String?
    /// The dot beside it, or nil where the sidebar draws none.
    public var dot: StatusDot?

    init(_ agent: Agent) {
        id = agent.id
        kind = .agent(agent.kind)
        label = agent.label
        status = agent.status
        needs = agent.needs
        statusSince = agent.statusSince
        createdAt = agent.createdAt
        exitCode = agent.exitCode
        placement = agent.placement
        host = agent.host
        worktreePath = agent.worktreePath
        worktreeId = agent.worktreeId
        worktreeName = agent.worktreeName
        dot = StatusDot(status: agent.status, reportsStatus: agent.reportsStatus)
    }

    init(_ terminal: Terminal) {
        id = terminal.id
        kind = .terminal(terminal.kind)
        label = terminal.label
        status = terminal.status
        needs = nil
        statusSince = terminal.statusSince
        createdAt = terminal.createdAt
        exitCode = terminal.exitCode
        placement = terminal.placement
        host = terminal.host
        worktreePath = terminal.worktreePath
        worktreeId = terminal.worktreeId
        worktreeName = terminal.worktreeName
        dot = StatusDot(status: terminal.status, reportsStatus: terminal.reportsStatus)
    }

    /// What to call its worktree: the title, else the name, else the folder.
    public var worktreeText: String {
        worktreeTitle ?? worktreeName ?? worktreePath
    }

    public var isAgent: Bool {
        if case .agent = kind { return true }
        return false
    }

    /// Running with no tab open on the Mac, as the Session Manager says:
    /// `noTab`, `orphaned`, or a placement this build does not know. Nil
    /// when it has a tab, or when the daemon could not say.
    public var background: Placement? {
        switch placement?.handledAs {
        case .noTab: .noTab
        case .orphaned: .orphaned
        default: nil
        }
    }

    /// Where it falls in "Needs you", if it is there at all.
    var waitingRank: Int? {
        guard dot != nil else { return nil }
        switch status {
        case .needsInput: return 0
        case .finishedUnseen: return 1
        default: return nil
        }
    }

    /// Its status in words, as the desktop's Attention list puts it. What a
    /// prompt waits on is `needs`.
    public var statusText: String {
        switch status {
        case .needsInput: return "Needs input"
        case .working: return "Working"
        case .finishedUnseen: return "Finished"
        case .idle: return "Idle"
        case .exited:
            if let exitCode { return "Exited (\(exitCode))" }
            return "Exited"
        case .unknown: return "Unknown status"
        }
    }

    /// The whole row for VoiceOver, most telling first: "Dark mode, needs
    /// input: permission, for 3 minutes, Claude, in weather-app". `now` is
    /// when it is read out.
    public func spoken(inWorktree: Bool, now: Date) -> String {
        var status = statusText.lowercased()
        if self.status == .needsInput, let needs, !needs.isEmpty { status += ": \(needs)" }
        var parts = [label, status]
        if let statusSince, self.status != .idle {
            let seconds = Int(max(0, now.timeIntervalSince1970 - Double(statusSince) / 1000))
            func count(_ number: Int, _ unit: String) -> String {
                "for \(number) \(unit)\(number == 1 ? "" : "s")"
            }
            switch seconds {
            case ..<60: parts.append("just now")
            case ..<3600: parts.append(count(seconds / 60, "minute"))
            case ..<86400: parts.append(count(seconds / 3600, "hour"))
            default: parts.append(count(seconds / 86400, "day"))
            }
        }
        parts.append(kindText)
        if inWorktree { parts.append("in \(worktreeText)") }
        switch background {
        case .noTab: parts.append("no tab open on the Mac")
        case .orphaned: parts.append("orphaned")
        default: break
        }
        return parts.joined(separator: ", ")
    }

    /// What it is, in words: the agent's name, or the terminal's kind.
    public var kindText: String {
        switch kind {
        case .agent(.claude): "Claude"
        case .agent(.codex): "Codex"
        case .agent(.pi): "Pi"
        case .agent(.antigravity): "Antigravity"
        case .agent(.vibe): "Vibe"
        case .agent(.unknown(let raw)): raw.isEmpty ? "Agent" : raw.capitalized
        case .terminal("shell"): "Shell"
        case .terminal(let raw): raw.isEmpty ? "Terminal" : raw.capitalized
        }
    }
}

/// A status dot: the desktop sidebar's colours and meanings
/// (`app_view/agents.rs`, `activity_color`).
public enum StatusDot: Sendable, Hashable {
    /// Red.
    case needsInput
    /// Green.
    case working
    /// Blue.
    case finishedUnseen
    /// Grey: waiting for a prompt.
    case idle
    /// Grey: a status this build does not know.
    case unknown
    /// A worktree's empty ring: nothing there is working, waiting or
    /// unseen.
    case empty

    /// The dot for an agent or terminal; nil where the sidebar draws none:
    /// once it has exited, and before it has reported anything. From a
    /// daemon before Tempest 0.37, which does not say whether it reports,
    /// the dot follows the status.
    public init?(status: AgentStatus, reportsStatus: Bool?) {
        switch status {
        case .exited: return nil
        case .unknown: self = .unknown
        case _ where reportsStatus == false: return nil
        case .needsInput: self = .needsInput
        case .working: self = .working
        case .finishedUnseen: self = .finishedUnseen
        case .idle: self = .idle
        }
    }

    /// A worktree's dot: the daemon's `dot`, which is exactly the sidebar's.
    /// A daemon before Tempest 0.37 has no `dot`, so it falls back to
    /// `status`, the Mac's own summary of the worktree's agents. That is
    /// the same dot but for shells (which such a daemon does not list
    /// anyway). Idle, exited and nothing all show the empty ring, as the
    /// sidebar does.
    public init(worktree: Worktree) {
        switch worktree.hasDot ? worktree.dot : worktree.status {
        case .needsInput: self = .needsInput
        case .working: self = .working
        case .finishedUnseen: self = .finishedUnseen
        case .unknown: self = .unknown
        case .idle, .exited, nil: self = .empty
        }
    }

    /// For VoiceOver.
    public var accessibilityLabel: String {
        switch self {
        case .needsInput: "Needs input"
        case .working: "Working"
        case .finishedUnseen: "Finished, not seen yet"
        case .idle: "Idle"
        case .unknown: "Unknown status"
        case .empty: "Nothing working or waiting"
        }
    }
}
