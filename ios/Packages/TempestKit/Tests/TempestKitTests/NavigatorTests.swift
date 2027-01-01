import Testing

@testable import TempestKit

/// What is open, and how something outside the list opens an agent.
@MainActor
struct NavigatorTests {
    typealias List = AgentListModelTests

    /// Two repositories: one agent needs input, one has finished unseen.
    static let list = AgentListModel(
        LiveState(
            worktrees: [
                List.worktree("web", repo: "web"),
                List.worktree("old", repo: "web", hidden: true),
                List.worktree("api", repo: "api"),
            ],
            agents: [
                List.agent("a1", in: "web", created: 1),
                List.agent("a2", in: "web", status: .needsInput, since: 5, created: 2),
                List.agent("tucked", in: "old", created: 3),
                List.agent("a3", in: "api", status: .finishedUnseen, since: 1, created: 4),
            ],
            terminals: [List.shell("t1", in: "api", created: 5)]), hello: List.current)

    final class Macs {
        var shown: String?
        var paired: Set<String> = ["m1", "m2"]
    }

    static func navigator(_ macs: Macs = Macs()) -> Navigator {
        Navigator(knows: { macs.paired.contains($0) }, show: { macs.shown = $0 })
    }

    @Test func backIsOneStepAtATime() {
        let navigator = Navigator()
        navigator.open(agent: "a", on: "mac", live: true)
        #expect(navigator.above.count == 1)
        navigator.back()
        #expect(navigator.above.isEmpty)
        #expect(navigator.opened?.item == "a")
        navigator.back()
        #expect(navigator.opened == nil)
    }

    @Test func anAgentIsOpenedByItsIdBeforeTheListHasIt() {
        let macs = Macs()
        let navigator = Self.navigator(macs)
        #expect(navigator.open(agent: "just-started", on: "m2"))
        #expect(macs.shown == "m2", "its Mac's list is the one shown")
        #expect(navigator.opened == ItemRoute(mac: "m2", item: "just-started", isAgent: true))
        #expect(navigator.above.isEmpty)
        // The list follows to that Mac, which closes nothing.
        navigator.shows(mac: "m2")
        #expect(navigator.opened?.item == "just-started")
    }

    @Test func openingClosesASheetAndReplacesWhatWasOpen() {
        let navigator = Self.navigator()
        navigator.choose(ItemRoute(mac: "m1", item: "t1", isAgent: false))
        navigator.sheet = .settings
        navigator.open(agent: "a1", on: "m1")
        #expect(navigator.sheet == nil)
        #expect(navigator.front == ItemRoute(mac: "m1", item: "a1", isAgent: true))
    }

    @Test func anUnknownMacOpensNothing() {
        let macs = Macs()
        let navigator = Self.navigator(macs)
        navigator.open(agent: "a1", on: "m1")
        navigator.sheet = .settings
        #expect(!navigator.open(agent: "a9", on: "removed"))
        #expect(navigator.opened?.item == "a1")
        #expect(navigator.sheet == .settings)
        #expect(macs.shown == "m1")
    }

    @Test func anAgentAlreadyOpenStaysAsItIs() {
        let navigator = Self.navigator()
        navigator.open(agent: "a1", on: "m1", live: true)
        #expect(navigator.front?.live == true)
        navigator.open(agent: "a1", on: "m1")
        #expect(navigator.front?.live == true, "its live terminal is not closed under the user")
        navigator.open(agent: "a1", on: "m1", live: true)
        #expect(navigator.above.count == 1, "nor opened twice")
    }

    @Test func anotherMacsListClosesWhatWasOpen() {
        let navigator = Self.navigator()
        navigator.open(agent: "a1", on: "m1", live: true)
        navigator.shows(mac: "m1")
        #expect(navigator.opened != nil)
        navigator.shows(mac: "m2")
        #expect(navigator.opened == nil && navigator.above.isEmpty)
        navigator.open(agent: "a1", on: "m1")
        navigator.shows(mac: nil)
        #expect(navigator.opened == nil, "the last Mac was removed")
    }

    @Test func theLiveTerminalIsToggledForAgentsOnly() {
        let navigator = Self.navigator()
        navigator.toggleLive()
        #expect(navigator.front == nil && !navigator.canToggleLive)
        navigator.choose(ItemRoute(mac: "m1", item: "t1", isAgent: false))
        navigator.toggleLive()
        #expect(navigator.above.isEmpty && !navigator.canToggleLive, "a shell is live already")
        navigator.choose(ItemRoute(mac: "m1", item: "a1", isAgent: true))
        navigator.toggleLive()
        #expect(navigator.front == ItemRoute(mac: "m1", item: "a1", isAgent: true, live: true))
        navigator.toggleLive()
        #expect(navigator.front == navigator.opened)
        navigator.toggleLive()
        navigator.choose(ItemRoute(mac: "m1", item: "a2", isAgent: true))
        #expect(navigator.above.isEmpty, "it belonged to the agent before")
    }

    @Test func steppingGoesThroughTheListAsShownAndRoundTheEnd() {
        let navigator = Self.navigator()
        #expect(Self.list.shownItems.map(\.id) == ["a1", "a2", "a3", "t1"], "not the hidden one")
        var visited: [String?] = []
        for _ in 0..<5 {
            navigator.step(.next, in: Self.list, on: "m1")
            visited.append(navigator.opened?.item)
        }
        #expect(visited == ["a1", "a2", "a3", "t1", "a1"])
        #expect(navigator.opened?.isAgent == true)
        navigator.step(.previous, in: Self.list, on: "m1")
        #expect(navigator.opened == ItemRoute(mac: "m1", item: "t1", isAgent: false))
        navigator.close()
        navigator.step(.previous, in: Self.list, on: "m1")
        #expect(navigator.opened?.item == "t1", "from nothing, back is the last")
        navigator.choose(ItemRoute(mac: "m1", item: "tucked", isAgent: true))
        navigator.step(.next, in: Self.list, on: "m1")
        #expect(navigator.opened?.item == "a1", "from one not shown, from the top")
        navigator.step(.next, in: AgentListModel(LiveState(), hello: nil), on: "m1")
        #expect(navigator.opened?.item == "a1", "an empty list changes nothing")
    }

    @Test func theNextThatNeedsYouGoesRound() {
        let navigator = Self.navigator()
        var visited: [String?] = []
        for _ in 0..<3 {
            navigator.nextNeedingYou(in: Self.list, on: "m1")
            visited.append(navigator.opened?.item)
        }
        #expect(visited == ["a2", "a3", "a2"])
        navigator.nextNeedingYou(in: AgentListModel(LiveState(), hello: nil), on: "m1")
        #expect(navigator.opened?.item == "a2", "nobody waits: stay")
    }

    @Test func aWorktreeJustMadeIsShownInTheList() {
        let navigator = Navigator(knows: { $0 == "mac" })
        navigator.open(agent: "a", on: "mac", live: true)
        navigator.sheet = .start
        #expect(!navigator.reveal(worktree: "wt", on: "other") && navigator.sheet == .start)
        #expect(navigator.reveal(worktree: "wt", on: "mac"))
        #expect(navigator.opened == nil && navigator.sheet == nil && navigator.revealed == "wt")
        // Until something is opened.
        navigator.open(agent: "a", on: "mac")
        #expect(navigator.revealed == nil)
    }
}
