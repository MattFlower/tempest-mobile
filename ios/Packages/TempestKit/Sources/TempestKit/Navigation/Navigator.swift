import Observation

/// What is open beside the list, or over it on a narrow screen.
public struct ItemRoute: Hashable, Sendable {
    public var mac: String
    /// The agent's or terminal's id.
    public var item: String
    /// Whether it is an agent. Kept here, since the item may not be in the
    /// list (yet, or any more) when the route is drawn.
    public var isAgent: Bool
    /// An agent's live terminal, rather than its screen as text.
    public var live: Bool

    public init(mac: String, item: String, isAgent: Bool, live: Bool = false) {
        self.mac = mac
        self.item = item
        self.isAgent = isAgent
        self.live = live
    }

    public init(mac: String, item: ListItem) {
        self.init(mac: mac, item: item.id, isAgent: item.isAgent)
    }
}

/// Where the user is in the app: what is open, what is pushed over it, and
/// which sheet is up. The views only draw it, so that folding or unfolding
/// the phone changes how it is laid out and nothing else.
///
/// Everything that opens something goes through here: a tap in the list, a
/// keyboard shortcut, and code that has only an agent's id
/// (``open(agent:on:live:)``).
@MainActor
@Observable
public final class Navigator {
    public enum Sheet: String, Identifiable, Sendable {
        case pairing
        case macs
        case settings
        /// A new agent, or a new worktree.
        case start

        public var id: String { rawValue }
    }

    public enum Step: Sendable {
        case next
        case previous
    }

    /// What the list has open: the item beside it, or over it on a narrow
    /// screen. Nil is the list by itself.
    public private(set) var opened: ItemRoute?
    /// What is pushed over that: an agent's live terminal.
    public var above: [ItemRoute] = []
    public var sheet: Sheet?
    /// A worktree the list should bring into sight and light up: one just
    /// made, with nothing in it to open.
    public private(set) var revealed: String?

    @ObservationIgnored private let knows: @MainActor (String) -> Bool
    @ObservationIgnored private let show: @MainActor (String) -> Void

    /// `knows` says whether a Mac is paired; `show` makes it the one whose
    /// list is shown.
    public init(
        knows: @escaping @MainActor (String) -> Bool = { _ in true },
        show: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.knows = knows
        self.show = show
    }

    /// What is in front: the topmost of what is open.
    public var front: ItemRoute? { above.last ?? opened }

    /// Open an agent by its id, from anywhere: the one just started, or the
    /// one a notification is about.
    ///
    /// The agent need not be in the list yet, nor its Mac connected: the
    /// screen fills in when they are. An agent that is open already stays
    /// as it is, with its live terminal if that is what was open. False if
    /// this phone does not know the Mac; nothing is opened then.
    @discardableResult
    public func open(agent id: String, on mac: String, live: Bool = false) -> Bool {
        guard knows(mac) else { return false }
        sheet = nil
        let route = ItemRoute(mac: mac, item: id, isAgent: true)
        if opened != route { choose(route) }
        if live, above.isEmpty { toggleLive() }
        show(mac)
        return true
    }

    /// Show a worktree in the list, by itself on a narrow screen. It need
    /// not be in the list yet.
    @discardableResult
    public func reveal(worktree id: String, on mac: String) -> Bool {
        guard knows(mac) else { return false }
        sheet = nil
        close()
        revealed = id
        show(mac)
        return true
    }

    /// The list's choice: a row was tapped, or (nil) the user went back to
    /// the list.
    public func choose(_ route: ItemRoute?) {
        guard route != opened else { return }
        opened = route
        above = []
        revealed = nil
    }

    public func close() { choose(nil) }

    /// One step back on a narrow screen: from a live terminal to its agent,
    /// and from there to the list.
    public func back() {
        if above.isEmpty { close() } else { above.removeLast() }
    }

    /// The list now shows this Mac. What was open on another is closed.
    public func shows(mac: String?) {
        if let opened, opened.mac != mac { close() }
    }

    /// An agent's live terminal over its screen, or back to its screen.
    public func toggleLive() {
        guard let opened, opened.isAgent else { return }
        if above.isEmpty {
            above = [ItemRoute(mac: opened.mac, item: opened.item, isAgent: true, live: true)]
        } else {
            above = []
        }
    }

    /// Whether ``toggleLive()`` has anything to do.
    public var canToggleLive: Bool { opened?.isAgent ?? false }

    /// The next or the previous row of the list, round the end.
    public func step(_ step: Step, in list: AgentListModel, on mac: String) {
        let rows = list.shownItems
        guard !rows.isEmpty else { return }
        let index: Int
        if let opened, let at = rows.firstIndex(where: { $0.id == opened.item }) {
            index = (at + (step == .next ? 1 : rows.count - 1)) % rows.count
        } else {
            index = step == .next ? 0 : rows.count - 1
        }
        choose(ItemRoute(mac: mac, item: rows[index]))
    }

    /// The next agent that needs the user, as ⌘⇧A does on the desktop:
    /// the first of "Needs you", or the one after the one that is open.
    public func nextNeedingYou(in list: AgentListModel, on mac: String) {
        let waiting = list.needsYou
        guard !waiting.isEmpty else { return }
        let at = waiting.firstIndex { $0.id == opened?.item }
        choose(ItemRoute(mac: mac, item: waiting[at.map { ($0 + 1) % waiting.count } ?? 0]))
    }
}
