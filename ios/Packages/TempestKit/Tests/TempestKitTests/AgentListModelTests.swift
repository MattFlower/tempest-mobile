import Foundation
import Testing

@testable import TempestKit

/// The agent list's view model, with no SwiftUI and no network.
struct AgentListModelTests {
    static let current = Hello(
        name: "tempest-companion", version: "0.37.0", apiVersions: ["v1"],
        features: ["worktrees", "agents", "events", "pairing", "terminals"])

    static func worktree(
        _ id: String, repo: String, host: String? = nil, dot: AgentStatus? = nil,
        hidden: Bool = false
    ) -> Worktree {
        Worktree(
            id: id, name: id, path: host.map { "ssh://\($0)/\(id)" } ?? "/code/\(id)",
            repoId: repo, repoName: repo.uppercased(), status: dot, dot: dot, host: host,
            hidden: hidden)
    }

    static func agent(
        _ id: String, in worktree: String?, status: AgentStatus = .idle,
        reports: Bool? = true, placement: Placement? = .inTab, since: UInt64? = nil,
        created: UInt64? = nil
    ) -> Agent {
        Agent(
            id: id, kind: .claude, label: id, status: status, statusSince: since,
            worktreePath: worktree.map { "/code/\($0)" } ?? "/elsewhere/\(id)",
            worktreeId: worktree, createdAt: created, placement: placement,
            reportsStatus: reports)
    }

    static func shell(
        _ id: String, in worktree: String, status: AgentStatus = .idle, reports: Bool = false,
        created: UInt64? = nil
    ) -> Terminal {
        Terminal(
            id: id, label: id, status: status, reportsStatus: reports,
            worktreePath: "/code/\(worktree)", worktreeId: worktree, createdAt: created,
            placement: .inTab)
    }

    // MARK: Grouping and order

    @Test func groupsByRepositoryWorktreeAndHostAsTheSidebarDoes() {
        let state = LiveState(
            worktrees: [
                Self.worktree("web-main", repo: "web"),
                Self.worktree("api-main", repo: "api"),
                Self.worktree("web-fix", repo: "web"),
                Self.worktree("web-old", repo: "web", hidden: true),
                // A working copy on a host of a repository of this Mac's.
                Self.worktree("web-on-box", repo: "web", host: "box"),
                // A folder of another repository there, and a plain folder.
                Self.worktree("tools-main", repo: "ssh://box/src/tools", host: "box"),
                Self.worktree("scratch", repo: "ssh://box", host: "box"),
                Self.worktree("notes", repo: "ssh://pi", host: "pi"),
            ],
            agents: [Self.agent("a1", in: "web-fix"), Self.agent("a2", in: "web-on-box")])
        let model = AgentListModel(state, hello: Self.current)

        #expect(model.repos.map(\.id) == ["web", "api"], "in order of first mention")
        let web = model.repos[0]
        #expect(web.name == "WEB")
        #expect(web.worktrees.map(\.id) == ["web-main", "web-fix", "web-on-box"])
        #expect(web.worktrees.map(\.machine) == [nil, nil, "box"], "a host folder is tagged")
        #expect(web.hidden.map(\.id) == ["web-old"])
        #expect(web.worktrees[1].items.map(\.id) == ["a1"])
        #expect(web.worktrees[2].items.map(\.id) == ["a2"])

        #expect(model.hosts.map(\.id) == ["box", "pi"])
        let box = model.hosts[0]
        #expect(box.folders.map(\.id) == ["scratch"])
        #expect(box.repos.map(\.id) == ["ssh://box/src/tools"])
        #expect(box.repos[0].worktrees.map(\.id) == ["tools-main"])
        #expect(box.repos[0].worktrees[0].machine == nil, "under its machine, untagged")
        #expect(model.hosts[1].folders.map(\.id) == ["notes"])
        #expect(model.elsewhere.isEmpty)
    }

    @Test func itemsAreOrderedAsTheyStartedAndMatchedByIdOrPath() {
        var byPath = Self.agent("c", in: nil, created: 1)
        byPath.worktreePath = "/code/w"
        let state = LiveState(
            worktrees: [Self.worktree("w", repo: "r")],
            agents: [Self.agent("b", in: "w", created: 30), byPath, Self.agent("d", in: "w")],
            terminals: [Self.shell("s", in: "w", created: 20)])
        let model = AgentListModel(state, hello: Self.current)
        #expect(model.repos[0].worktrees[0].items.map(\.id) == ["c", "s", "b", "d"])
    }

    @Test func agentsInAWorktreeTheDaemonDoesNotListAreElsewhere() {
        var named = Self.agent("x", in: nil)
        named.worktreeName = "gone"
        let state = LiveState(
            worktrees: [], agents: [named, Self.agent("y", in: nil), Self.agent("z", in: nil)])
        let model = AgentListModel(state, hello: Self.current)
        #expect(model.repos.isEmpty && model.hosts.isEmpty)
        #expect(model.elsewhere.map(\.name) == ["gone", "y", "z"])
        #expect(model.elsewhere.allSatisfy { $0.dot == nil && $0.worktree == nil })
        #expect(model.item(id: "y")?.label == "y")
    }

    // MARK: Needs you

    @Test func needsYouIsWhatWaitsNeedsInputFirstThenOldestFirst() {
        let state = LiveState(
            worktrees: [Self.worktree("w", repo: "r", hidden: true)],
            agents: [
                Self.agent("done-late", in: "w", status: .finishedUnseen, since: 50),
                Self.agent("asks-late", in: "w", status: .needsInput, since: 40),
                Self.agent("done-early", in: "w", status: .finishedUnseen, since: 10),
                Self.agent("asks-early", in: "w", status: .needsInput, since: 20),
                Self.agent("asks-whenever", in: "w", status: .needsInput, since: nil),
                Self.agent("works", in: "w", status: .working, since: 1),
                Self.agent("idles", in: "w", status: .idle, since: 1),
                Self.agent("ended", in: "w", status: .exited, since: 1),
            ],
            terminals: [Self.shell("build", in: "w", status: .finishedUnseen, reports: true)])
        let model = AgentListModel(state, hello: Self.current)
        #expect(
            model.needsYou.map(\.id) == [
                "asks-early", "asks-late", "asks-whenever", "done-early", "done-late", "build",
            ])
    }

    @Test func needsYouIsEmptyWhenNothingWaits() {
        let state = LiveState(
            worktrees: [Self.worktree("w", repo: "r")],
            agents: [Self.agent("a", in: "w", status: .working)])
        #expect(AgentListModel(state, hello: Self.current).needsYou.isEmpty)
        #expect(AgentListModel(LiveState(), hello: Self.current).isEmpty)
    }

    // MARK: Background agents

    @Test(arguments: [
        (Placement?.some(.inTab), Placement?.none),
        (.noTab, .noTab),
        (.orphaned, .orphaned),
        (.unknown("floating"), .noTab),
        (nil, nil),
    ])
    func backgroundAgentsAreThoseWithNoTab(placement: Placement?, background: Placement?) {
        let state = LiveState(
            worktrees: [Self.worktree("w", repo: "r")],
            agents: [Self.agent("a", in: "w", placement: placement)])
        let item = AgentListModel(state, hello: Self.current).item(id: "a")
        #expect(item?.background == background)
    }

    // MARK: Dots

    @Test(arguments: [
        (AgentStatus.needsInput, Bool?.some(true), StatusDot?.some(.needsInput)),
        (.working, true, .working),
        (.finishedUnseen, true, .finishedUnseen),
        (.idle, true, .idle),
        (.idle, false, nil),
        (.working, false, nil),
        (.exited, true, nil),
        (.exited, nil, nil),
        (.unknown("compacting"), true, .unknown),
        (.unknown("compacting"), false, .unknown),
        // A daemon before 0.37 does not say: the dot follows the status.
        (.idle, nil, .idle),
        (.needsInput, nil, .needsInput),
    ])
    func anItemsDotIsTheSidebars(status: AgentStatus, reports: Bool?, dot: StatusDot?) {
        #expect(StatusDot(status: status, reportsStatus: reports) == dot)
    }

    @Test(arguments: [
        (AgentStatus?.some(.needsInput), StatusDot.needsInput),
        (.working, .working),
        (.finishedUnseen, .finishedUnseen),
        (.idle, .empty),
        (nil, .empty),
        (.unknown("compacting"), .unknown),
    ])
    func aWorktreesDotIsTheDaemons(dot: AgentStatus?, expected: StatusDot) {
        // `status` says otherwise, and is not what the dot follows.
        var worktree = Self.worktree("w", repo: "r", dot: dot)
        worktree.status = .exited
        #expect(StatusDot(worktree: worktree) == expected)
    }

    @Test(arguments: [
        (AgentStatus?.some(.needsInput), StatusDot.needsInput),
        (.working, .working),
        (.finishedUnseen, .finishedUnseen),
        (.idle, .empty),
        (.exited, .empty),
        (nil, .empty),
        (.unknown("compacting"), .unknown),
    ])
    func withoutADotAWorktreeFallsBackToItsStatus(status: AgentStatus?, expected: StatusDot) {
        let worktree = Worktree(
            id: "w", name: "w", path: "/w", repoId: "r", repoName: "r", status: status,
            hasDot: false)
        #expect(StatusDot(worktree: worktree) == expected)
    }

    @Test func everyDotHasAnAccessibilityLabel() {
        let dots: [StatusDot] = [.needsInput, .working, .finishedUnseen, .idle, .unknown, .empty]
        #expect(Set(dots.map(\.accessibilityLabel)).count == dots.count)
        #expect(dots.allSatisfy { !$0.accessibilityLabel.isEmpty })
    }

    // MARK: Events

    /// Every kind of event, applied to the state the model is built from.
    @Test func everyEventKindReachesTheList() {
        var state = LiveState()
        func model() -> AgentListModel { AgentListModel(state, hello: Self.current) }
        let w = Self.worktree("w", repo: "r", dot: .idle)
        state.apply(
            .snapshot(
                seq: 1, epoch: "e", worktrees: [w], agents: [Self.agent("a", in: "w")],
                terminals: [Self.shell("s", in: "w")]))
        #expect(model().allItems.map(\.id) == ["a", "s"])

        state.apply(.agent(seq: 2, agent: Self.agent("a", in: "w", status: .needsInput)))
        #expect(model().needsYou.map(\.id) == ["a"])

        var asking = w
        asking.dot = .needsInput
        state.apply(.worktrees(seq: 3, worktrees: [asking]))
        #expect(model().repos[0].worktrees[0].dot == .needsInput)

        state.apply(.terminal(seq: 4, terminal: Self.shell("s", in: "w", status: .exited)))
        #expect(model().item(id: "s")?.statusText == "Exited")
        #expect(model().item(id: "s")?.dot == nil)

        state.apply(.heartbeat(seq: 4))
        state.apply(.unknown(type: "pageShown", seq: 5))
        #expect(state.seq == 5)
        #expect(model().allItems.count == 2)

        // A status this build does not know is a grey dot, not a crash.
        state.apply(.agent(seq: 6, agent: Self.agent("a", in: "w", status: .unknown("dozing"))))
        let dozing = model().item(id: "a")
        #expect(dozing?.dot == .unknown)
        #expect(dozing?.statusText == "Unknown status")
        #expect(model().needsYou.isEmpty)

        state.apply(.terminalRemoved(seq: 7, id: "s"))
        state.apply(.agentRemoved(seq: 8, id: "a"))
        #expect(model().allItems.isEmpty)
        #expect(!model().isEmpty, "the worktree is still listed")
    }

    // MARK: Gating and older daemons

    @Test func terminalsAreShownOnlyWhenHelloOffersThem() {
        let state = LiveState(
            worktrees: [Self.worktree("w", repo: "r")], agents: [],
            terminals: [Self.shell("s", in: "w", status: .needsInput, reports: true)])
        var hello = Self.current
        #expect(AgentListModel(state, hello: hello).allItems.count == 1)
        hello.features.removeAll { $0 == "terminals" }
        let model = AgentListModel(state, hello: hello)
        #expect(!model.showsTerminals)
        #expect(model.allItems.isEmpty && model.needsYou.isEmpty)
    }

    /// A session 5-era daemon (Tempest 0.30 to 0.36): no terminals, no
    /// `dot`, `placement` or `reportsStatus`. The app still shows the plain
    /// agent list, from the fixtures it recorded.
    @Test func aSession5DaemonStillGetsThePlainAgentList() throws {
        let hello = try JSONDecoder().decode(Hello.self, from: try Old.data("hello.json"))
        #expect(!hello.supports(.terminals))
        var state = LiveState()
        state.apply(try JSONDecoder().decode(Event.self, from: try Old.data("event-snapshot.json")))
        state.apply(
            try JSONDecoder().decode(Event.self, from: try Old.data("event-agent-working.json")))
        let worktrees = try JSONDecoder().decode(
            WorktreeList.self, from: try Old.data("worktrees.json"))
        #expect(worktrees.worktrees.allSatisfy { !$0.hasDot })
        let model = AgentListModel(state, hello: hello)

        #expect(model.repos.count == 1)
        let row = try #require(model.repos.first?.worktrees.first)
        #expect(row.items.count == 1)
        let agent = try #require(row.items.first)
        #expect(agent.status == .working && agent.dot == .working, "the dot follows the status")
        #expect(agent.background == nil, "no placement: not called a background agent")
        // The worktree's dot falls back to its status.
        #expect(row.dot == StatusDot(worktree: try #require(state.worktrees.first)))
        #expect(row.worktree?.hasDot == false)
    }

    /// What VoiceOver reads for a row: words for everything the row draws.
    @Test func aRowIsSpokenInWords() throws {
        let asked = Date(timeIntervalSince1970: 10_000)
        var waiting = Self.agent(
            "dark mode", in: "web", status: .needsInput, placement: .noTab, since: 9_820_000)
        waiting.needs = "permission"
        waiting.worktreeName = "web"
        let state = LiveState(
            worktrees: [Self.worktree("web", repo: "web")],
            agents: [waiting, Self.agent("tidy", in: "web", since: 1)],
            terminals: [Self.shell("build", in: "web", status: .exited)])
        let model = AgentListModel(state, hello: Self.current)
        func spoken(_ id: String, _ inWorktree: Bool) throws -> String {
            try #require(model.item(id: id)).spoken(inWorktree: inWorktree, now: asked)
        }
        #expect(
            try spoken("dark mode", true)
                == "dark mode, needs input: permission, for 3 minutes, Claude, in web, no tab open on the Mac"
        )
        #expect(try spoken("tidy", false) == "tidy, idle, Claude")
        #expect(try spoken("build", false) == "build, exited, Shell")
    }

    /// A daemon that offers no event stream: the agent list alone, polled.
    @Test func agentsAloneStillMakeAList() {
        var state = LiveState()
        state.agents = [Self.agent("a", in: "w", status: .needsInput)]
        let hello = Hello(
            name: "tempest-companion", version: "", apiVersions: ["v1"], features: ["agents"])
        let model = AgentListModel(state, hello: hello)
        #expect(model.elsewhere.flatMap(\.items).map(\.id) == ["a"])
        #expect(model.needsYou.map(\.id) == ["a"])
    }
}

/// Fixtures recorded by a session 5-era daemon (tempest3 `1a32a9a`), kept
/// to test that the app still works against one.
enum Old {
    static func data(_ name: String) throws -> Data {
        try Data(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "Resources/session5-daemon/\(name)"))
    }
}
