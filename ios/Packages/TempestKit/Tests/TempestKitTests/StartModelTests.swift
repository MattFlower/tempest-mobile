import Foundation
import Synchronization
import Testing

@testable import TempestKit

/// Where a model under test keeps things, across "restarts" of the app.
final class MemoryStarts: StartStore {
    let kept = Mutex<[String: Data]>([:])
    /// As on a phone that has not been unlocked since it started.
    let isLocked = Mutex(false)
    var text: String {
        kept.withLock { $0.values.map { String(decoding: $0, as: UTF8.self) } }.joined()
    }
    func read(mac: String) throws -> Data? {
        if isLocked.withLock({ $0 }) { throw CocoaError(.fileReadNoPermission) }
        return kept.withLock { $0[mac] }
    }
    func write(_ data: Data, mac: String) throws { kept.withLock { $0[mac] = data } }
    func delete(mac: String) throws { kept.withLock { $0[mac] = nil } }
}

/// The fake daemon, a real client paired with it, and what the event stream
/// would have said.
@MainActor
final class StartRig {
    let fake: FakeCompanion
    let client: CompanionClient
    let store = MemoryStarts()
    let clock = TestClock()
    var mac: StartModel.Mac
    var ends: [StartModel.Destination] = []
    var awake = 0
    var wasAwake = 0

    static let all = ["events", "launch", "create-worktree"]
    static let main = Worktree(
        id: "repo-1", name: "app", path: "/demo/app", repoId: "repo-1", repoName: "app")
    static let login = Worktree(
        id: "wt-login", name: "login", path: "/demo/login", repoId: "repo-1", repoName: "app",
        title: "The login page")
    static let site = Worktree(
        id: "repo-2", name: "site", path: "/demo/site", repoId: "repo-2", repoName: "site")
    static let far = Worktree(
        id: "ssh://box/srv", name: "srv", path: "/srv", repoId: "ssh://box", repoName: "box",
        host: "box")
    static let claude = AgentOption(
        kind: .claude, name: "Claude", planMode: true, efforts: ["low", "high"],
        models: [
            ModelOption(id: "opus", name: "Opus"),
            ModelOption(id: "haiku", name: "Haiku", efforts: ["low"]),
        ])
    static let pi = AgentOption(
        kind: .pi, name: "Pi", refused: .bypassRefused, message: "Pi asks nobody",
        planMode: false, efforts: [], models: [])
    static let codex = AgentOption(
        kind: .codex, name: "Codex", planMode: false, efforts: ["low", "ultra"], models: [])
    static let options = LaunchOptions(
        repositories: [
            Repository(id: "repo-1", name: "app", path: "/demo/app", vcs: "git"),
            Repository(id: "repo-2", name: "site", path: "/demo/site", vcs: "jj"),
        ], agents: [pi, codex, claude])

    init(features: [String] = StartRig.all) async throws {
        fake = try await FakeCompanion()
        let key = SoftwarePhoneKey()
        fake.register(key)
        client = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [fake.endpoint], key: key,
            configuration: .quick())
        let worktrees = [Self.main, Self.login, Self.site, Self.far]
        fake.state.withLock {
            $0.features = features
            $0.worktrees = worktrees
            $0.starts.options = Self.options
        }
        var live = LiveState(worktrees: worktrees, agents: [])
        live.epoch = "fake-epoch"
        mac = StartModel.Mac(
            api: client, isLive: true, live: live,
            hello: Hello(name: "", version: "", apiVersions: ["v1"], features: features),
            phoneId: "phone-1")
    }

    /// The app, opened on what was kept. Ids are `id-00001`, and so on.
    func model(ids: String = "id") -> StartModel {
        var timing = StartModel.Timing()
        timing.poll = .milliseconds(10)
        timing.saveDelay = .milliseconds(1)
        timing.patience = 0
        timing.lookWindow = 0.2
        timing.now = { [clock] in clock.now }
        let count = Mutex(0)
        timing.makeID = {
            count.withLock {
                $0 += 1
                return "\(ids)-\(String(format: "%05d", $0))"
            }
        }
        let model = StartModel(macID: "mac", store: store, timing: timing) { self.mac }
        model.onEnd = { self.ends.append($0) }
        model.keepAwake = {
            self.awake += 1
            self.wasAwake += 1
            return { self.awake -= 1 }
        }
        return model
    }

    /// One with the form open and filled in.
    func form(_ prompt: String = "Fix the login", ids: String = "id") async -> StartModel {
        let model = model(ids: ids)
        model.open()
        await eventually("the options") { model.options != nil && model.draft.kind != nil }
        model.draft.prompt = prompt
        return model
    }

    var starts: FakeStarts { fake.state.withLock { $0.starts } }
    func set(_ change: (inout FakeStarts) -> Void) {
        fake.state.withLock { change(&$0.starts) }
    }

    /// The daemon starts again, and the event stream says so.
    func restart() {
        fake.restart(epoch: "next-epoch")
        mac.live.epoch = "next-epoch"
    }
}

/// Starting work, through the real client against the in-process fake.
@MainActor
@Suite(.serialized)
struct StartModelTests {
    // MARK: The ordinary way

    @Test func anAgentIsStartedOnceAndOpened() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        model.draft.worktree = WorktreeChoice(StartRig.login)
        model.choose(model: "opus")
        model.draft.effort = "high"
        model.draft.plans = true
        #expect(model.canStart)
        model.start()
        #expect(model.watched == "id-00001" && model.draft.prompt.isEmpty)
        // A second tap on the same button is nothing.
        model.start()
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
        #expect(rig.starts.done == ["launch wt-login claude: Fix the login"])
        #expect(model.starts.isEmpty && model.watched == nil && model.notice == nil)
        let sent = try JSONDecoder().decode(
            LaunchRequest.self, from: try #require(rig.starts.bodies.first))
        #expect(
            sent
                == LaunchRequest(
                    requestId: "id-00001", epoch: "fake-epoch", worktreeId: "wt-login",
                    agent: AgentStart(
                        kind: .claude, mode: .plan, model: "opus", effort: "high",
                        prompt: "Fix the login")))
        // The app was kept running while the request was out, and no longer.
        #expect(rig.wasAwake > 0 && rig.awake == 0)
    }

    @Test func aWorktreeIsMadeWithAnAgentOrWithout() async throws {
        let rig = try await StartRig()
        let model = await rig.form("Please fix the login page, then ship it")
        model.draft.place = .newWorktree
        #expect(model.worktreeName == "fix-login-page-ship")
        model.draft.branchName = "sam/login"
        model.start()
        await eventually("its agent opens") { rig.ends == [.agent("agent-1")] }
        #expect(
            rig.starts.done == [
                "create fix-login-page-ship",
                "launch wt-fix-login-page-ship claude: Please fix the login page, then ship it",
            ])

        model.open()
        #expect(model.draft.place == .newWorktree && model.draft.branchName.isEmpty)
        model.draft.startsAgent = false
        model.draft.title = "Größere Schrift"
        model.start()
        await eventually("the list opens") {
            rig.ends.last == .worktree("wt-grossere-schrift")
                || rig.ends.last == .worktree("wt-groere-schrift")
        }
        let sent = try JSONDecoder().decode(
            CreateWorktreeRequest.self, from: try #require(rig.starts.bodies.last))
        #expect(sent.agent == nil && sent.branch == nil && sent.title == "Größere Schrift")
    }

    @Test func whatTheMacHadToSayIsKeptUntilItIsPutAway() async throws {
        let rig = try await StartRig()
        rig.set { $0.notes = ["Prepare script failed (exit 3)"] }
        let model = await rig.form()
        model.start()
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
        #expect(model.starts.map(\.notes) == [["Prepare script failed (exit 3)"]])
        model.opened(agent: "agent-0")
        #expect(model.starts.count == 1)
        model.dismiss("id-00001")
        #expect(model.starts.isEmpty)
    }

    // MARK: Never twice

    /// The connection drops before the daemon has the request, and then
    /// after it has: one id throughout, and one agent.
    @Test(arguments: [true, false]) func aDroppedConnectionStartsItOnce(before: Bool) async throws {
        let rig = try await StartRig()
        rig.set { if before { $0.dropBefore = 3 } else { $0.dropAfter = 3 } }
        let model = await rig.form()
        model.start()
        await eventually("the agent opens", within: 8) { rig.ends == [.agent("agent-0")] }
        #expect(rig.starts.done.count == 1)
        #expect(rig.starts.arrived.count == 4 && Set(rig.starts.arrived) == ["id-00001"])
    }

    @Test func itWaitsForAMacThatIsAwayAndThenAsks() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        rig.set { $0.dropAfter = 2 }
        model.start()
        await eventually("no answer is said") { model.progress["id-00001"] == .noAnswer }
        rig.mac.isLive = false
        #expect(model[("id-00001")]?.wentUnanswered == true)
        let asked = rig.starts.arrived.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.starts.arrived.count <= asked + 1, "nothing is asked of a Mac that is away")
        rig.mac.isLive = true
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
        #expect(rig.starts.done.count == 1)
    }

    @Test func oneUnderWayIsWaitedForWhileTheUserIsElsewhere() async throws {
        let rig = try await StartRig()
        rig.set { $0.working = 5 }
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.start()
        await eventually("it is under way") { model.progress["id-00001"] == .working }
        model.leave()
        // Another can be started meanwhile, and gets an id of its own. The
        // name of the first is taken.
        model.open()
        model.draft.prompt = "Fix the login"
        #expect(model.worktreeName == "fix-login-2")
        await eventually("it has ended") { model["id-00001"]?.outcome != nil }
        #expect(rig.ends.isEmpty, "the user is not taken from where they are")
        #expect(model["id-00001"]?.outcome == .started(agent: "agent-1"))
        #expect(model["id-00001"]?.ending?.title == "Claude started")
        #expect(Set(rig.starts.arrived) == ["id-00001"] && rig.starts.done.count == 2)
        #expect(model.draft.prompt == "Fix the login", "what is being written is left alone")
        model.opened(agent: "agent-1")
        #expect(model.starts.isEmpty)
    }

    // MARK: The daemon restarts

    @Test func afterARestartAnAgentIsFoundByTheIdItCarries() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        rig.set { $0.dropAfter = 2 }
        model.start()
        await eventually("no answer") { model["id-00001"]?.wentUnanswered == true }
        rig.mac.isLive = false
        // It is back, and has not heard from herdr-core yet: its first
        // snapshot has no agent in it, which means nothing.
        rig.set { $0.hasNoLists = true }
        rig.restart()
        rig.mac.isLive = true
        await eventually("it is looked for") { model["id-00001"]?.isForgotten == true }
        try await Task.sleep(for: .milliseconds(60))
        #expect(model["id-00001"]?.outcome == nil && rig.ends.isEmpty)
        rig.set { $0.hasNoLists = false }
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
        #expect(rig.starts.done.count == 1)
    }

    /// The stream has not said so yet when the daemon answers that it has
    /// another epoch: nothing was started, and the user may try again.
    @Test func aRestartBeforeItWasTakenGivesTheFormBack() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        rig.fake.restart(epoch: "next-epoch")
        model.start()
        await eventually("the form is back") { model.notice != nil }
        #expect(model.notice?.title == "Nothing was started")
        #expect(model.draft.prompt == "Fix the login" && model.starts.isEmpty && rig.ends.isEmpty)
        #expect(rig.starts.done.isEmpty && rig.starts.arrived == ["id-00001"])
        // Trying again is another request, in the new run.
        rig.mac.live.epoch = "next-epoch"
        model.start()
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
        #expect(rig.starts.arrived == ["id-00001", "id-00002"])
    }

    @Test func aRestartBetweenWorktreeAndAgentGoesOnFromTheWorktree() async throws {
        let rig = try await StartRig()
        rig.set {
            $0.stopsBeforeAgent = true
            $0.working = 1000
        }
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.start()
        await eventually("it is under way") { model["id-00001"]?.isUnderWay == true }
        rig.restart()
        await eventually("the form is back") { model.notice != nil }
        #expect(model.notice?.title == "fix-login is made, but Claude didn't start")
        #expect(model.draft.place == .worktree && model.draft.worktree?.id == "wt-fix-login")
        #expect(model.draft.prompt == "Fix the login")
        rig.set { $0.working = 0 }
        rig.mac.live.worktrees = rig.fake.state.withLock { $0.worktrees }
        model.start()
        await eventually("the agent opens") { !rig.ends.isEmpty }
        #expect(
            rig.starts.done == ["create fix-login", "launch wt-fix-login claude: Fix the login"])
    }

    /// A daemon that has just started lists no worktrees for a moment. That
    /// is not taken to mean that none was made.
    @Test func aDaemonThatHasNotLookedForWorktreesIsGivenTime() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.draft.startsAgent = false
        model.draft.name = "quiet"
        rig.set { $0.dropAfter = 2 }
        model.start()
        await eventually("no answer") { model["id-00001"]?.wentUnanswered == true }
        rig.mac.isLive = false
        let worktrees = rig.fake.state.withLock { state in
            defer { state.worktrees = [] }
            return state.worktrees
        }
        rig.restart()
        rig.mac.isLive = true
        await eventually("it is looked for") { model["id-00001"]?.isForgotten == true }
        try await Task.sleep(for: .milliseconds(60))
        #expect(model["id-00001"]?.outcome == nil)
        rig.fake.state.withLock { $0.worktrees = worktrees }
        await eventually("the worktree is shown") { rig.ends == [.worktree("wt-quiet")] }
        #expect(rig.starts.done == ["create quiet"])
        #expect(model.starts.first?.notes.count == 1, "its prepare script may not have finished")
    }

    // MARK: The app restarts

    @Test func theAppClosedInTheMiddleAsksAfterTheSameOne() async throws {
        let rig = try await StartRig()
        do {
            let model = await rig.form()
            rig.set { $0.dropAfter = 2 }
            model.start()
            #expect(rig.store.text.contains("id-00001"), "it is kept before it is sent")
            await eventually("no answer") { model["id-00001"]?.wentUnanswered == true }
            rig.mac.isLive = false
            model.leave()
            model.save()
        }
        let asked = rig.starts.arrived.count
        let model = rig.model(ids: "other")
        #expect(model.starts.map(\.id) == ["id-00001"])
        rig.mac.isLive = true
        await eventually("it has ended") { model["id-00001"]?.outcome != nil }
        #expect(model["id-00001"]?.outcome == .started(agent: "agent-0"))
        #expect(rig.ends.isEmpty, "a card says so; nothing opens by itself")
        #expect(rig.starts.done.count == 1)
        #expect(rig.starts.arrived.count > asked && Set(rig.starts.arrived) == ["id-00001"])
        // And what was sent is not kept.
        #expect(!rig.store.text.contains("Fix the login"))
    }

    /// iOS may open the app before the phone is unlocked. What was kept is
    /// not lost by that, nor written over.
    @Test func whatCannotBeReadYetIsReadLater() async throws {
        let rig = try await StartRig()
        do {
            let model = await rig.form()
            rig.set { $0.dropAfter = 2 }
            model.start()
            await eventually("no answer") { model["id-00001"]?.wentUnanswered == true }
            rig.mac.isLive = false
            model.leave()
            model.open()
            model.draft.prompt = "Half a prom"
            model.save()
        }
        rig.store.isLocked.withLock { $0 = true }
        let model = rig.model(ids: "other")
        #expect(model.starts.isEmpty && model.draft.prompt.isEmpty)
        model.save()
        #expect(rig.store.text.contains("Half a prom"))
        rig.store.isLocked.withLock { $0 = false }
        model.save()
        #expect(model.starts.map(\.id) == ["id-00001"] && model.draft.prompt == "Half a prom")
        rig.mac.isLive = true
        await eventually("it has ended") { model["id-00001"]?.outcome != nil }
        #expect(rig.starts.done.count == 1)
    }

    /// Long after, the daemon may have forgotten the id, and would start it
    /// again: it is not asked. Nor is it asked by a phone paired anew, whose
    /// ids it keeps apart.
    @Test(arguments: ["late", "late under way", "paired again"])
    func oneTheMacMayHaveForgottenIsLookedForAndNeverSent(_ why: String) async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        rig.set {
            if why == "late under way" { $0.working = 1000 } else { $0.dropAfter = 2 }
        }
        model.start()
        await eventually("it was taken") {
            model["id-00001"]?.wentUnanswered == true || model["id-00001"]?.isUnderWay == true
        }
        rig.mac.isLive = false
        // Any request on its way is over.
        try await Task.sleep(for: .milliseconds(100))
        let asked = rig.starts.arrived.count
        rig.set { $0.outcomes.removeAll() }
        switch why {
        case "late": rig.clock.advance(601)
        case "late under way": rig.clock.advance(3001)
        default: rig.mac.phoneId = "phone-2"
        }
        rig.mac.isLive = true
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
        #expect(rig.starts.done.count == 1 && rig.starts.arrived.count == asked)
    }

    @Test func oneUnderWayIsAskedAboutForLongerThanOneUnanswered() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        rig.set { $0.working = 1000 }
        model.start()
        await eventually("it is under way") { model["id-00001"]?.isUnderWay == true }
        rig.clock.advance(601)
        let asked = rig.starts.arrived.count
        await eventually("it is asked about still") { rig.starts.arrived.count > asked + 2 }
        rig.set { $0.working = 0 }
        await eventually("the agent opens") { rig.ends == [.agent("agent-0")] }
    }

    // MARK: When it comes to nothing

    @Test func anAgentThatFailsLeavesItsWorktreeToStartOneIn() async throws {
        let rig = try await StartRig()
        rig.set {
            $0.agentError = "launch_failed"
            $0.notes = ["Prepare script failed"]
        }
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.draft.title = "Log in"
        model.start()
        await eventually("the form is back") { model.notice != nil }
        #expect(model.notice?.kind == .launchFailed)
        #expect(model.notice?.title == "Log in is made, but Claude didn't start")
        #expect(model.notice?.detail.contains("Prepare script failed") == true)
        #expect(model.draft.place == .worktree && model.draft.worktree?.name == "Log in")
        #expect(model.draft.prompt == "Fix the login" && model.draft.title.isEmpty)
        rig.mac.live.worktrees = rig.fake.state.withLock { $0.worktrees }
        rig.set { $0.notes = [] }
        #expect(model.canStart)
        model.start()
        await eventually("the agent opens") { !rig.ends.isEmpty }
        #expect(rig.starts.done == ["create log-in", "launch wt-log-in claude: Fix the login"])
    }

    /// The same with the user elsewhere: it is said, and the form is theirs.
    @Test func anEndingWaitsForAUserWhoLeft() async throws {
        let rig = try await StartRig()
        rig.set {
            $0.agentError = "launch_failed"
            $0.working = 3
        }
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.start()
        model.leave()
        model.open()
        model.draft.prompt = "Something else"
        await eventually("it has ended") { model["id-00001"]?.outcome != nil }
        #expect(model.draft.prompt == "Something else" && model.notice == nil)
        #expect(model["id-00001"]?.ending?.title == "fix-login is made, but Claude didn't start")
        model.takeBack("id-00001")
        #expect(model.draft.prompt == "Fix the login")
        #expect(model.draft.worktree?.id == "wt-fix-login" && model.starts.isEmpty)
    }

    @Test(arguments: ["delivery_unknown", "a_kind_from_later"])
    func whatMayHaveStartedIsSaidAndNeverTriedAgain(_ kind: String) async throws {
        let rig = try await StartRig()
        rig.set { $0.refusals = [kind] }
        let model = await rig.form()
        model.start()
        await eventually("the list is shown") { rig.ends == [.list] }
        #expect(model["id-00001"]?.ending?.title == "It may have started")
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.starts.arrived == ["id-00001"])
        // It is the user's to start again.
        model.takeBack("id-00001")
        #expect(model.draft.prompt == "Fix the login")
        model.start()
        await eventually("the agent opens") { rig.ends.last == .agent("agent-0") }
        #expect(rig.starts.arrived == ["id-00001", "id-00002"])
    }

    @Test func aRefusalGivesTheFormBackAndTheNextTryIsNew() async throws {
        let rig = try await StartRig()
        for (count, kind) in ["too_busy", "herdr_core_unavailable", "bypass_refused"].enumerated() {
            rig.set { $0.refusals = [kind] }
            let model = await rig.form("Try \(count)", ids: "try\(count)")
            model.start()
            await eventually("the form is back") { model.notice != nil }
            #expect(model.notice?.kind?.rawValue == kind)
            #expect(model.draft.prompt == "Try \(count)" && model.starts.isEmpty)
            #expect(model.canStart)
            model.start()
            await eventually("the agent opens") { rig.ends.count == count + 1 }
            #expect(rig.starts.arrived.suffix(2) == ["try\(count)-00001", "try\(count)-00002"])
        }
    }

    @Test func aNameThatIsTakenOffersTheWorktreeThatHasIt() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.draft.name = "Login"
        #expect(model.problems[.name] != nil && !model.canStart)
        #expect(model.namesake?.id == "wt-login")
        // Made on the Mac a moment ago: only the daemon knows.
        rig.mac.live.worktrees.removeAll { $0.id == "wt-login" }
        #expect(model.canStart)
        model.start()
        await eventually("the form is back") { model.notice != nil }
        #expect(model.notice?.kind == .worktreeExists && model.notice?.action == nil)
        rig.mac.live.worktrees = rig.fake.state.withLock { $0.worktrees }
        model.take(.useExisting(try #require(model.namesake)))
        #expect(model.draft.place == .worktree && model.draft.worktree?.name == "The login page")
        #expect(model.canStart && model.notice == nil)
    }

    @Test func aBranchThatIsNotThereCanBeMade() async throws {
        let rig = try await StartRig()
        rig.set { $0.refusals = ["branch_not_found"] }
        let model = await rig.form()
        model.draft.place = .newWorktree
        model.draft.branch = .existing
        #expect(!model.canStart && model.lacks == "Name the branch.")
        model.draft.branchName = "old-work"
        model.start()
        await eventually("the form is back") { model.notice != nil }
        #expect(model.notice?.action == .makeBranch)
        model.take(.makeBranch)
        model.start()
        await eventually("the agent opens") { !rig.ends.isEmpty }
        let sent = try JSONDecoder().decode(
            CreateWorktreeRequest.self, from: try #require(rig.starts.bodies.last))
        #expect(sent.branch == BranchChoice(name: "old-work", existing: false))
    }

    @Test func givingUpOnOneSaysThatItMayHaveStarted() async throws {
        let rig = try await StartRig()
        rig.set { $0.dropBefore = 1000 }
        let model = await rig.form()
        model.start()
        await eventually("no answer", within: 8) { model["id-00001"]?.wentUnanswered == true }
        model.giveUp("id-00001")
        #expect(model.starts.isEmpty && model.watched == nil)
        #expect(model.notice?.title == "It may have started")
        #expect(model.draft.prompt == "Fix the login")
        let asked = rig.starts.arrived.count
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.starts.arrived.count <= asked + 1)
    }

    // MARK: The form

    /// Refused as a shell until the daemon sees that it is an agent: that is
    /// said of one just started, and of no other.
    @Test func anAgentJustStartedIsKnown() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        func item(age: Double, reports: Bool?) -> ListItem {
            ListItem(
                Agent(
                    id: "a", kind: .claude, label: "", status: .idle, worktreePath: "/demo",
                    createdAt: UInt64((now.timeIntervalSince1970 - age) * 1000),
                    reportsStatus: reports))
        }
        #expect(item(age: 3, reports: false).isStarting(now: now))
        // The phone's clock and the Mac's are not quite the same.
        #expect(item(age: -3, reports: false).isStarting(now: now))
        #expect(!item(age: 3, reports: true).isStarting(now: now))
        #expect(!item(age: 60, reports: false).isStarting(now: now))
        #expect(!item(age: 3, reports: nil).isStarting(now: now))
    }

    /// A row of the list offers an agent where one can be started.
    @Test func anSSHHostsWorktreeOffersNothing() async throws {
        let rig = try await StartRig()
        // One of this Mac's repository, out on a host.
        var out = StartRig.login
        (out.id, out.host) = ("ssh://box/login", "box")
        rig.mac.live.worktrees.append(out)
        let list = AgentListModel(rig.mac.live, hello: rig.mac.hello)
        let rows = list.repos.flatMap(\.worktrees)
        #expect(rows.contains { $0.worktree?.id == out.id })
        #expect(
            Set(rows.compactMap { $0.placeToStart?.id })
                == [StartRig.main.id, StartRig.login.id, StartRig.site.id])
    }

    @Test func anOlderTempestHasNeither() async throws {
        #expect(!StartAccess(hello: nil).any)
        let old = Hello(name: "", version: "0.61.0", apiVersions: ["v1"], features: ["agents"])
        #expect(!StartAccess(hello: old).any)
        let rig = try await StartRig(features: ["events", "launch"])
        let model = await rig.form()
        #expect(model.access == StartAccess(launch: true, createWorktree: false))
        model.draft.place = .newWorktree
        model.fillIn()
        #expect(model.draft.place == .worktree)

        let only = try await StartRig(features: ["events", "create-worktree"])
        let other = only.model()
        other.open()
        #expect(other.draft.place == .newWorktree && !other.startsAgent)
        #expect(other.repositories.map(\.id) == ["repo-1", "repo-2"])
        other.draft.name = "bare"
        other.start()
        await eventually("it is made") { only.ends == [.worktree("wt-bare")] }
    }

    @Test func itBeginsWithClaudeAndWhereTheLastWorkWas() async throws {
        let rig = try await StartRig()
        rig.mac.live.agents = [
            Agent(
                id: "a", kind: .codex, label: "", status: .idle, worktreePath: "/demo/app",
                worktreeId: "repo-1", createdAt: 1),
            Agent(
                id: "b", kind: .codex, label: "", status: .idle, worktreePath: "/demo/site",
                worktreeId: "repo-2", createdAt: 2),
            Agent(
                id: "c", kind: .codex, label: "", status: .idle, worktreePath: "/srv",
                worktreeId: "ssh://box/srv", host: "box", createdAt: 3),
        ]
        let model = await rig.form("")
        #expect(model.draft.kind == .claude && model.draft.place == .worktree)
        #expect(model.draft.worktree?.id == "repo-2" && model.draft.repoId == "repo-2")
        #expect(!model.worktreeGroups.flatMap(\.worktrees).contains { $0.host != nil })
        #expect(model.canStart, "an agent can start without a prompt")

        // And then with what was used last, but never with what was written,
        // nor in plan mode.
        model.draft.worktree = WorktreeChoice(StartRig.login)
        model.choose(.codex)
        model.draft.effort = "ultra"
        model.draft.prompt = "Secret plans"
        model.start()
        await eventually("the agent opens") { !rig.ends.isEmpty }
        #expect(!rig.store.text.contains("Secret plans"))
        let again = rig.model()
        again.open()
        #expect(again.draft.kind == .codex && again.draft.effort == "ultra")
        #expect(again.draft.worktree?.id == "wt-login" && again.draft.repoId == "repo-1")
        #expect(again.draft.prompt.isEmpty && !again.draft.plans)
        #expect(again.recentWorktrees.map(\.id) == ["wt-login", "repo-2", "repo-1"])
    }

    @Test func halfAPromptIsThereAgainWhateverHappens() async throws {
        let rig = try await StartRig()
        do {
            let model = await rig.form("Half a prom")
            model.draft.place = .newWorktree
            // The Mac is lost, and the sheet put away and opened again.
            rig.mac.isLive = false
            rig.mac.live = LiveState()
            #expect(!model.canStart && model.lacks?.contains("is kept") == true)
            model.open()
            #expect(model.draft.prompt == "Half a prom" && model.draft.place == .newWorktree)
            // Saved by itself, soon after the last key.
            await eventually("it is kept") { rig.store.text.contains("Half a prom") }
        }
        let model = rig.model()
        model.open(in: StartRig.login)
        #expect(model.draft.prompt == "Half a prom")
        #expect(model.draft.place == .worktree && model.draft.worktree?.id == "wt-login")
    }

    @Test func anAgentTheMacRefusesIsNotChosenAndNotStarted() async throws {
        let rig = try await StartRig()
        rig.set { $0.options.agents = [StartRig.pi, StartRig.codex] }
        let model = await rig.form()
        #expect(model.draft.kind == .codex)
        model.choose(.pi)
        #expect(model.problems[.agent] == "Pi can't be started from the phone." && !model.canStart)
        #expect(model.agent?.message == "Pi asks nobody")
        model.choose(.vibe)
        #expect(model.problems[.agent] == "Vibe isn't installed on the Mac.")
    }

    @Test func effortsAreThoseOfTheModel() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        model.draft.effort = "high"
        model.choose(model: " opus ")
        #expect(model.efforts == ["low", "high"] && model.draft.effort == "high")
        model.choose(model: "haiku")
        #expect(model.efforts == ["low"] && model.draft.effort == nil)
        // One that is not on the list may be typed.
        model.choose(model: "claude-opus-5-5[1m]")
        #expect(model.efforts == ["low", "high"] && model.canStart)
        model.choose(model: "two words")
        #expect(model.problems[.model] != nil)
        // Each agent keeps its own.
        model.choose(.codex)
        #expect(model.draft.model.isEmpty)
    }

    @Test func whatTheMacWouldRefuseIsSaidWhileTyping() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        #expect(model.caution == nil)
        model.draft.prompt = "Look:\n  !rm -rf build"
        #expect(model.caution != nil && model.canStart, "the Mac decides")
        rig.mac.hello?.shellInput = true
        #expect(model.caution == nil)
        model.draft.prompt = String(repeating: "ü", count: 8 * 1024)
        #expect(model.problems[.prompt] != nil && !model.canStart)

        model.draft.prompt = ""
        model.draft.place = .newWorktree
        model.draft.repoId = "repo-2"
        #expect(!model.canNameBranch, "a Jujutsu workspace has no branch of its own")
        model.draft.branchName = "a b"
        #expect(model.problems.isEmpty)
        model.draft.branch = .existing
        #expect(model.problems[.branch] != nil)
        model.draft.worktree = WorktreeChoice(
            Worktree(id: "gone", name: "gone", path: "", repoId: "", repoName: ""))
        model.draft.place = .worktree
        #expect(model.problems[.worktree] == "gone is no longer on the Mac. Choose another.")
    }

    @Test func aMacThatIsRemovedLeavesNothingBehind() async throws {
        let rig = try await StartRig()
        let model = await rig.form("Secret")
        model.save()
        #expect(rig.store.text.contains("Secret"))
        model.forget()
        model.draft.prompt = "More"
        model.save()
        #expect(rig.store.text.isEmpty)
    }

    /// Every kind the daemon may answer with says what happened in words of
    /// its own, and none of them offers what the phone may not do.
    @Test func everyRefusalIsPutInWords() async throws {
        let rig = try await StartRig()
        let model = await rig.form()
        rig.mac.isLive = true
        model.start()
        var start = try #require(model["id-00001"])
        for kind in [
            "bad_request", "repository_not_found", "worktree_not_found", "branch_not_found",
            "worktree_exists", "create_failed", "agent_not_available", "bypass_refused",
            "launch_failed", "host_not_supported", "shell_input_off", "too_busy",
            "herdr_core_unavailable", "request_id_reused", "not_found", "internal",
        ] {
            start.outcome = .refused(APIError(kind: ErrorKind(rawValue: kind), message: "why"))
            let notice = try #require(start.ending)
            #expect(!notice.title.isEmpty && !notice.detail.isEmpty, "\(kind)")
            #expect(!(notice.title + notice.detail).lowercased().contains("bypass"), "\(kind)")
            let told = ["bad_request", "create_failed", "bypass_refused", "launch_failed"]
            if told.contains(kind) { #expect(notice.detail.contains("why. "), "\(kind)") }
        }
    }
}

/// The fields' rules, with the daemon's own examples
/// (tempest3 `crates/tempest-companion/src/checks.rs`).
struct StartRulesTests {
    static let never = [
        "-x", "--upload-pack=touch /tmp/x", "/etc/passwd", "../up", "a/../b", "..", "a\nb",
        "a\0b", "a\u{1b}[31m", "a b", "$(id)", "`id`", "a;id", "a|id", "a'b", "a\"b", "~/x",
    ]

    @Test func names() {
        for name in Self.never + [
            "a/b", ".hidden", "a.b", "a:b", String(repeating: "x", count: 101),
        ] {
            #expect(StartRules.name(name) != nil, "\(name)")
        }
        for name in ["fix-login", "TEM_42", "größe", "7"] {
            #expect(StartRules.name(name) == nil, "\(name)")
        }
    }

    @Test func branches() {
        let bad = [
            "a/", "/a", "a//b", ".a", "a/.b", "a.", "a.lock", "a.lock/b", "HEAD", "@", "a@{1}",
            "HEAD~1", "a^", "a:b", "a?", "a*", "a[b", "a\\b", "refs/heads/main", "all()", "x&y",
            String(repeating: "x", count: 201),
        ]
        for name in Self.never + bad { #expect(StartRules.branch(name) != nil, "\(name)") }
        for name in ["main", "feature/login-2", "user@host/fix_#12", "v1.2", "upstream/main"] {
            #expect(StartRules.branch(name) == nil, "\(name)")
        }
    }

    @Test func titlesAndModels() {
        for title in [
            "-x", " --x", "a\nb", "a\u{1b}[31m", "a\u{202e}b", String(repeating: "x", count: 81),
        ] {
            #expect(StartRules.title(title) != nil, "\(title)")
        }
        for title in ["Fix /login… again", "Wait... what?", "$(id) is text"] {
            #expect(StartRules.title(title) == nil, "\(title)")
        }
        for model in Self.never + ["größe", "a,b", "a=b", String(repeating: "x", count: 101)] {
            #expect(StartRules.model(model) != nil, "\(model)")
        }
        for model in ["opus", "claude-opus-5-5[1m]", "gpt-6.2-astra", "openai/gpt-4o", "qwen3:8b"] {
            #expect(StartRules.model(model) == nil, "\(model)")
        }
    }

    @Test func aNameIsMadeFromWhatIsAsked() {
        func name(_ text: String, _ taken: Set<String> = []) -> String {
            StartRules.suggestedName(for: text, taken: taken)
        }
        #expect(name("Can you please fix the login page?") == "fix-login-page")
        #expect(name("Don't crash when the café list is empty") == "dont-crash-when-cafe")
        #expect(name("/review the code") == "review-code")
        #expect(name("") == "new-work" && name("!!! …", ["new-work"]) == "new-work-2")
        #expect(name("Fix login", ["fix-login", "fix-login-2"]) == "fix-login-3")
        #expect(
            name("Internationalization of everything everywhere")
                == "internationalization-everything")
        for text in ["修复登录", "Исправь вход", "🎉", "-- drop", "a/../b", "$(id)"] {
            #expect(StartRules.name(name(text)) == nil, "\(text): \(name(text))")
        }
    }
}

/// What is kept of starts on a real phone: a file for each Mac.
struct StartFilesTests {
    @Test func aFileForEachMac() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "starts-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = StartFiles(folder: folder)
        #expect(try files.read(mac: "aa") == nil)
        try files.write(Data("one".utf8), mac: "aa")
        try files.write(Data("two".utf8), mac: "aa")
        #expect(try files.read(mac: "aa") == Data("two".utf8))
        #expect(try files.read(mac: "bb") == nil)
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        try files.delete(mac: "aa")
        try files.delete(mac: "aa")
        #expect(try files.read(mac: "aa") == nil)
    }
}
