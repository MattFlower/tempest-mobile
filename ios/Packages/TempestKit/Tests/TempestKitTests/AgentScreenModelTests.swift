import Foundation
import Synchronization
import Testing

@testable import TempestKit

/// A Mac that says what the test tells it to, with no network.
final class ScriptedAgent: AgentAPI, Sendable {
    struct State {
        var screen = AgentScreen(
            agentId: "a1", epoch: "e1", screen: "s1", version: "v1", text: "ready",
            status: .idle)
        /// Errors for the next reads of the screen, in order.
        var readErrors: [CompanionError] = []
        var history = AgentHistory(agentId: "a1", text: "ready")
        var historyError: CompanionError?
        /// What the next inputs answer, in order; success after that.
        var answers: [Result<InputReply, CompanionError>] = []
        var seenError: CompanionError?
        /// After a successful input, the screen changes to this.
        var screenAfterInput: AgentScreen?

        var reads: [String?] = []
        var histories = 0
        var sends: [SendRequest] = []
        var keys: [KeyRequest] = []
        var interrupts: [InterruptRequest] = []
        var seen: [UInt64] = []
        var requestIDs: [String] {
            // In the order they arrived is not kept across kinds; tests
            // that need it use one kind.
            sends.map(\.requestId) + keys.map(\.requestId) + interrupts.map(\.requestId)
        }
    }

    let state = Mutex(State())

    func show(_ change: (inout AgentScreen) -> Void) {
        state.withLock { change(&$0.screen) }
    }

    func screen(agent: String, since: String?) async throws -> AgentScreen {
        try state.withLock { state in
            state.reads.append(since)
            if !state.readErrors.isEmpty { throw state.readErrors.removeFirst() }
            var screen = state.screen
            if since == screen.version {
                screen.unchanged = true
                screen.text = nil
                screen.colors = nil
            }
            return screen
        }
    }

    func history(agent: String, lines: Int?) async throws -> AgentHistory {
        try state.withLock { state in
            state.histories += 1
            if let error = state.historyError { throw error }
            return state.history
        }
    }

    private func answer(_ state: inout State, id: String) throws -> InputReply {
        let next =
            state.answers.isEmpty
            ? .success(InputReply(requestId: id)) : state.answers.removeFirst()
        let reply = try next.get()
        if let after = state.screenAfterInput { state.screen = after }
        return reply
    }

    func send(agent: String, _ request: SendRequest) async throws -> InputReply {
        try state.withLock { state in
            state.sends.append(request)
            return try answer(&state, id: request.requestId)
        }
    }

    func press(agent: String, _ request: KeyRequest) async throws -> InputReply {
        try state.withLock { state in
            state.keys.append(request)
            return try answer(&state, id: request.requestId)
        }
    }

    func interrupt(agent: String, _ request: InterruptRequest) async throws -> InputReply {
        try state.withLock { state in
            state.interrupts.append(request)
            return try answer(&state, id: request.requestId)
        }
    }

    func seen(agent: String, turn: UInt64) async throws -> SeenReply {
        try state.withLock { state in
            if let error = state.seenError { throw error }
            state.seen.append(turn)
            return SeenReply(agentId: agent, seenTurn: turn)
        }
    }
}

func refused(_ kind: String, _ message: String = "said the Mac") -> CompanionError {
    .api(
        APIError(kind: ErrorKind(rawValue: kind), message: message),
        status: FakeCompanion.statuses[kind] ?? 500)
}

let lost = CompanionError.transport(.networkConnectionLost)

/// Waits, on the main actor, until `done` or fails after two seconds.
@MainActor
func eventually(
    _ what: String, within seconds: Double = 2,
    sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool
) async {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !done() {
        if ContinuousClock.now > deadline {
            Issue.record("never: \(what)", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// The agent screen's model, with no SwiftUI and no network.
@MainActor
struct AgentScreenModelTests {
    static let full = AgentAccess(read: true, input: true, seen: true)

    /// A model on a scripted Mac. Ids count up: `id-1`, `id-2`, …
    func model(
        _ mac: ScriptedAgent, access: AgentAccess = full, poll: Duration = .milliseconds(20),
        clock: TestClock? = nil
    ) -> AgentScreenModel {
        var timing = AgentScreenModel.Timing()
        timing.poll = poll
        timing.slowestPoll = poll * 2
        timing.retryDelay = .milliseconds(1)
        let counter = Mutex(0)
        timing.makeID = {
            counter.withLock {
                $0 += 1
                return "id-\($0)"
            }
        }
        if let clock { timing.now = { clock.now } }
        return AgentScreenModel(agentID: "a1", access: access, timing: timing) { mac }
    }

    // MARK: Refreshing the screen

    @Test func theScreenIsReadAndAnUnchangedOneKeepsItsText() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        #expect(model.reading == .loading)
        #expect(await model.refresh())
        #expect(model.screenText == "ready" && model.reading == .live)
        #expect(model.status == .idle)

        // The next read names the version it has, and gets no text back.
        mac.show { $0.status = .working }
        #expect(await model.refresh())
        #expect(mac.state.withLock { $0.reads } == [nil, "v1"])
        #expect(model.screenText == "ready", "unchanged: the text stays")
        #expect(model.status == .working, "what goes with it moves on")

        mac.show {
            $0.version = "v2"
            $0.screen = "s2"
            $0.text = "⏺ Running one\n\n Do you want to run one?"
            $0.status = .needsInput
            $0.needs = "permission"
        }
        await model.refresh()
        #expect(model.screenText.contains("Do you want to run one?"))
        #expect(model.shown?.screen == "s2" && model.needs == "permission")
        #expect(model.atPrompt)
    }

    @Test func itIsPolledOnlyWhileInFront() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        func reads() -> Int { mac.state.withLock { $0.reads.count } }

        // Not showing: nothing is asked.
        model.setForeground(true)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(reads() == 0)

        model.setVisible(true)
        await eventually("polled") { reads() >= 3 }
        #expect(model.isInFront)

        // In the background: it stops.
        model.setForeground(false)
        try? await Task.sleep(for: .milliseconds(40))
        let stopped = reads()
        try? await Task.sleep(for: .milliseconds(80))
        #expect(reads() == stopped)

        model.setForeground(true)
        await eventually("polled again") { reads() > stopped }
        model.setVisible(false)
    }

    @Test func anEventForTheAgentReadsTheScreenAtOnce() async {
        let mac = ScriptedAgent()
        // A poll so slow that only a nudge can explain a second read.
        let model = model(mac, poll: .seconds(30))
        model.setVisible(true)
        await eventually("the first read") { model.reading == .live }
        let agent = Agent(
            id: "a1", kind: .claude, label: "A", status: .needsInput, needs: "permission",
            worktreePath: "/w", host: "buildbox")
        mac.show {
            $0.version = "v2"
            $0.text = "Allow?"
            $0.status = .needsInput
        }
        model.agentChanged(agent)
        #expect(model.status == .needsInput, "the event's status shows before the read")
        await eventually("read at once") { model.screenText == "Allow?" }
        #expect(model.host == "buildbox")
        // The same agent again is no reason to read.
        let reads = mac.state.withLock { $0.reads.count }
        model.agentChanged(agent)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.state.withLock { $0.reads.count } == reads)
        model.setVisible(false)
    }

    @Test func aFailedReadIsShownAsStaleNeverAsLive() async {
        let mac = ScriptedAgent()
        let clock = TestClock()
        let model = model(mac, clock: clock)
        await model.refresh()
        let read = clock.now
        clock.advance(30)
        mac.state.withLock { $0.readErrors = [lost] }
        #expect(await model.refresh() == false)
        guard case .stale(let since, let why) = model.reading else {
            Issue.record("\(model.reading)")
            return
        }
        #expect(since == read && !why.isEmpty)
        #expect(model.screenText == "ready", "what was read is kept")
        #expect(!model.canPress(.enter), "nothing is answered from a stale screen")

        // An SSH host out of reach says which.
        model.agentChanged(
            Agent(
                id: "a1", kind: .claude, label: "A", status: .idle, worktreePath: "/w",
                host: "buildbox"))
        mac.state.withLock { $0.readErrors = [refused("host_unreachable")] }
        await model.refresh()
        #expect(model.reading == .stale(since: read, why: "The Mac can't reach buildbox."))

        // And it is live again when the Mac answers.
        await model.refresh()
        #expect(model.reading == .live)
    }

    @Test func aRemovedAgentIsGoneAndNotAskedAfterAgain() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        model.setVisible(true)
        await eventually("read") { model.reading == .live }
        mac.state.withLock {
            $0.readErrors = Array(repeating: refused("agent_not_found"), count: 50)
        }
        await eventually("gone") {
            if case .gone = model.reading { return true }
            return false
        }
        let reads = mac.state.withLock { $0.reads.count }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(mac.state.withLock { $0.reads.count } == reads)
        #expect(model.keyboard == .all && !model.canPress(.enter))
        model.setVisible(false)
    }

    // MARK: History

    @Test func historyIsAskedForOnOpeningAndWhenATurnEndsNeverPolled() async {
        let mac = ScriptedAgent()
        mac.state.withLock {
            $0.screen.text = "row 3\nrow 4\n> "
            $0.screen.status = .working
            $0.history = AgentHistory(agentId: "a1", text: "row 1\nrow 2\nrow 3\nrow 4\n> ")
        }
        let model = model(mac)
        model.setVisible(true)
        await eventually("history") { model.history == .loaded(complete: true, truncated: false) }
        #expect(model.above == "row 1\nrow 2", "joined where the two overlap")
        #expect(model.screenText == "row 3\nrow 4\n> ")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(
            mac.state.withLock { $0.histories } == 1, "many reads of the screen, one of history")

        // The turn ends: asked for once more.
        mac.state.withLock {
            $0.screen.version = "v2"
            $0.screen.status = .finishedUnseen
            $0.screen.turn = 1
            $0.history.complete = false
        }
        await eventually("history again") { mac.state.withLock { $0.histories } == 2 }
        await eventually("loaded") { model.history == .loaded(complete: false, truncated: false) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(mac.state.withLock { $0.histories } == 2)

        // And when the user asks.
        mac.state.withLock { $0.historyError = refused("host_unreachable") }
        await model.loadHistory()
        #expect(model.history == .failed("The Mac can't reach the machine this agent runs on."))
        #expect(model.above == "row 1\nrow 2", "what was read stays")
        model.setVisible(false)
    }

    @Test func theScreenAndItsHistoryHaveTheirColors() async {
        let bold = [TextStyle(bold: true)]
        let run = [StyleRun(start: 0, length: 3, style: 0)]
        let mac = ScriptedAgent()
        mac.state.withLock {
            $0.screen.text = "row 3\n> "
            $0.screen.colors = TextColors(styles: bold, lines: [run, []])
            $0.history = AgentHistory(
                agentId: "a1", text: "row 1\nrow 2\nrow 3\n> ",
                colors: TextColors(styles: bold, lines: [[], run, run, []]))
        }
        let model = model(mac)
        await model.loadHistory()
        #expect(model.above == "row 1\nrow 2")
        #expect(model.aboveColors == TextColors(styles: bold, lines: [[], run]))
        #expect(model.screenColors == TextColors(styles: bold, lines: [run, []]))
        // Unchanged: the colours are those of the text that stays.
        await model.refresh()
        #expect(model.screenColors == TextColors(styles: bold, lines: [run, []]))
        // The same text in other colours, and then in none that are known.
        mac.show {
            $0.version = "v2"
            $0.colors = TextColors(styles: bold, lines: [[], run])
        }
        await model.refresh()
        #expect(model.screenText == "row 3\n> ")
        #expect(model.screenColors == TextColors(styles: bold, lines: [[], run]))
        mac.show {
            $0.version = "v3"
            $0.colors = nil
        }
        await model.refresh()
        #expect(model.screenColors == nil && model.aboveColors != nil)
    }

    // MARK: Request ids

    @Test func eachInputHasANewIdAndCarriesTheScreenAndEpochShown() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        await model.press(.down)
        await model.press(.enter)
        model.draft = "hello there\n"
        await model.send()
        await model.interrupt()

        let state = mac.state.withLock { $0 }
        #expect(state.keys.map(\.requestId) == ["id-1", "id-2"])
        #expect(state.keys.map(\.key) == [.down, .enter])
        #expect(state.keys.allSatisfy { $0.screen == "s1" && $0.epoch == "e1" })
        #expect(state.sends == [SendRequest(requestId: "id-3", epoch: "e1", text: "hello there")])
        #expect(state.interrupts == [InterruptRequest(requestId: "id-4", epoch: "e1")])
        #expect(model.draft.isEmpty, "a sent message leaves the box")
        #expect(model.notice == nil && model.unanswered == nil && model.busy == nil)
    }

    @Test func aKeyCarriesTheScreenReadAfterTheLastOne() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        var next = mac.state.withLock { $0.screen }
        next.screen = "s2"
        next.version = "v2"
        next.text = "second prompt"
        mac.state.withLock { $0.screenAfterInput = next }
        await model.press(.enter)
        #expect(model.screenText == "second prompt", "read at once after its own input")
        await model.press(.enter)
        #expect(mac.state.withLock { $0.keys.map(\.screen) } == ["s1", "s2"])
    }

    @Test func aRetryAfterADroppedConnectionReusesTheId() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        // No answer, twice: once by itself, then it is the user's call.
        mac.state.withLock { $0.answers = [.failure(lost), .failure(.unreachable)] }
        await model.press(.enter)
        #expect(mac.state.withLock { $0.keys.map(\.requestId) } == ["id-1", "id-1"])
        #expect(model.unanswered?.id == "id-1")
        #expect(model.notice?.action == .retry)
        #expect(model.notice?.detail.contains("may or may not") == true)

        // The user tries again: the same id, the same screen, and it is done.
        mac.state.withLock {
            $0.answers = [.success(InputReply(requestId: "id-1", repeated: true))]
        }
        await model.retry()
        let keys = mac.state.withLock { $0.keys }
        #expect(keys.map(\.requestId) == ["id-1", "id-1", "id-1"])
        #expect(Set(keys.map(\.screen)) == ["s1"])
        #expect(model.unanswered == nil && model.notice == nil)

        // The next thing the user does is a new request.
        await model.press(.enter)
        #expect(mac.state.withLock { $0.keys.last?.requestId } == "id-2")
    }

    @Test func aMessageThatGotNoAnswerStaysInTheBoxAndIsRetriedByItsId() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        mac.state.withLock { $0.answers = [.failure(lost), .failure(lost)] }
        model.draft = "ship it"
        await model.send()
        #expect(model.draft == "ship it")
        await model.retry()
        #expect(mac.state.withLock { $0.sends.map(\.requestId) } == ["id-1", "id-1", "id-1"])
        #expect(model.draft.isEmpty)
    }

    @Test func retryingIsGivenUpAfterTenMinutes() async {
        let mac = ScriptedAgent()
        let clock = TestClock()
        let model = model(mac, clock: clock)
        await model.refresh()
        mac.state.withLock { $0.answers = [.failure(lost), .failure(lost)] }
        await model.interrupt()
        #expect(model.unanswered != nil)
        clock.advance(601)
        await model.retry()
        #expect(mac.state.withLock { $0.interrupts.count } == 2, "not asked again")
        #expect(model.unanswered == nil && model.notice?.action == nil)
        #expect(model.notice?.detail.contains("Look at the screen") == true)
    }

    // MARK: Refusals

    @Test func aChangedScreenIsShownAndTheKeyIsNeverSentAgain() async {
        let mac = ScriptedAgent()
        mac.show {
            $0.text = "Do you want to run one?"
            $0.status = .needsInput
        }
        let model = model(mac)
        await model.refresh()
        // The prompt changes on the Mac before the key gets there.
        mac.show {
            $0.screen = "s2"
            $0.version = "v2"
            $0.text = "Do you want to run two?"
        }
        mac.state.withLock { $0.answers = [.failure(refused("screen_changed"))] }
        await model.press(.enter)

        #expect(mac.state.withLock { $0.keys.count } == 1, "never resent on its own")
        #expect(model.notice?.kind == .screenChanged)
        #expect(model.notice?.title == "The screen changed")
        #expect(model.notice?.detail.contains("Enter wasn't pressed") == true)
        #expect(model.notice?.action == nil, "no retry is offered: the user reads and decides")
        #expect(model.unanswered == nil)
        #expect(model.screenText == "Do you want to run two?", "the new screen is shown")

        // Pressing again answers the screen now shown, as a new request.
        await model.press(.enter)
        let keys = mac.state.withLock { $0.keys }
        #expect(keys.map(\.screen) == ["s1", "s2"] && keys.map(\.requestId) == ["id-1", "id-2"])
        #expect(model.notice == nil)
    }

    @Test func afterARestartAMessageGoesAgainButAKeyDoesNot() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        // The daemon restarted: another epoch, and it knows no ids.
        mac.show { $0.epoch = "e2" }
        mac.state.withLock { $0.answers = [.failure(refused("epoch_changed"))] }
        model.draft = "carry on"
        await model.send()
        let sends = mac.state.withLock { $0.sends }
        #expect(sends.map(\.epoch) == ["e1", "e2"], "the new epoch comes from the screen")
        #expect(sends.map(\.requestId) == ["id-1", "id-2"])
        #expect(model.notice == nil && model.draft.isEmpty)

        // A key answered the old run's screen: the user must look first.
        mac.show { $0.epoch = "e3" }
        mac.state.withLock { $0.answers = [.failure(refused("epoch_changed"))] }
        await model.press(.enter)
        #expect(mac.state.withLock { $0.keys.count } == 1)
        #expect(model.notice?.kind == .epochChanged)
        #expect(model.notice?.detail.contains("Enter wasn't pressed") == true)
        #expect(model.shown?.epoch == "e3")
    }

    @Test func aRetryToldTheEpochChangedSaysItMayHaveArrived() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        mac.state.withLock {
            $0.answers = [.failure(lost), .failure(refused("epoch_changed"))]
        }
        model.draft = "deploy"
        await model.send()
        #expect(mac.state.withLock { $0.sends.count } == 2, "not sent a third time")
        #expect(model.notice?.kind == .epochChanged)
        #expect(model.notice?.detail.contains("may or may not have been typed") == true)
        #expect(model.draft == "deploy", "kept, for the user to decide")
    }

    @Test func aMessageAtAPromptIsNotSentAndARefusedOneIsKept() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        model.draft = "   \n"
        #expect(!model.canSend, "nothing to send")
        model.draft = "yes please"
        #expect(model.canSend)

        // A prompt the agent does not report: the daemon refuses.
        mac.state.withLock { $0.answers = [.failure(refused("agent_needs_input"))] }
        await model.send()
        #expect(model.notice?.kind == .agentNeedsInput)
        #expect(model.notice?.detail.contains("keys") == true)
        #expect(model.draft == "yes please")

        // One it does report: not sent at all.
        mac.show { $0.status = .needsInput }
        await model.refresh()
        #expect(model.atPrompt && !model.canSend && model.canWrite)
        await model.send()
        #expect(mac.state.withLock { $0.sends.count } == 1)
    }

    @Test func severalLinesCanGoAsOne() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        mac.state.withLock { $0.answers = [.failure(refused("multiline_unsafe"))] }
        model.draft = "first\nsecond\n\nthird"
        await model.send()
        #expect(model.notice?.action == .sendAsOneLine)
        await model.sendAsOneLine()
        let sends = mac.state.withLock { $0.sends }
        #expect(sends.map(\.text) == ["first\nsecond\n\nthird", "first second third"])
        #expect(sends.map(\.requestId) == ["id-1", "id-2"], "another message, another id")
    }

    @Test func whatTheDaemonWouldRefuseIsNotOffered() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        #expect(model.keyboard == .all && model.canWrite && model.canInterrupt)

        // A shell, or an agent's own shell mode: only what can leave it.
        mac.show { $0.inputRefused = "shell_input_off" }
        await model.refresh()
        #expect(model.keyboard == .leavingShellMode && !model.canWrite)
        #expect(model.canPress(.esc) && model.canPress(.backspace) && model.canPress(.ctrlC))
        #expect(!model.canPress(.enter) && !model.canPress(.yes))
        #expect(model.canInterrupt)
        model.draft = "ls"
        await model.send()
        await model.press(.enter)
        #expect(mac.state.withLock { $0.sends.isEmpty && $0.keys.isEmpty })

        // Ended, and a reason this build does not know: nothing at all.
        for reason in ["agent_not_running", "quarantined"] {
            mac.show { $0.inputRefused = reason }
            await model.refresh()
            #expect(model.keyboard == .none && !model.canWrite && !model.canInterrupt)
            #expect(!model.canPress(.esc))
        }
    }

    @Test func anInterruptThatDidNotStopItSaysSo() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        mac.state.withLock {
            $0.answers = [.success(InputReply(requestId: "id-1", stopped: false))]
        }
        await model.interrupt()
        #expect(model.notice?.title == "Still working")
        await model.interrupt()
        #expect(model.notice == nil)
    }

    /// What the phone taps the hand for: a message that arrived, and
    /// stopping the agent. Not a key, nor what was refused.
    @Test func onlySendingAndStoppingAreFelt() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        await model.press(.enter)
        #expect(model.felt == nil)
        model.draft = "hello"
        await model.send()
        #expect(model.felt == .init(what: .sent, count: 1))
        await model.interrupt()
        #expect(model.felt == .init(what: .interrupted, count: 2))
        await model.press(.ctrlC)
        #expect(model.felt == .init(what: .interrupted, count: 3), "two alike are two")
        mac.state.withLock { $0.answers = [.failure(refused("agent_busy"))] }
        model.draft = "again"
        await model.send()
        #expect(model.felt?.count == 3)
    }

    @Test func aMessageTooLongForTheDaemonIsNotSent() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        await model.refresh()
        model.draft = String(repeating: "x", count: 17_000)
        await model.send()
        #expect(mac.state.withLock { $0.sends.isEmpty })
        #expect(model.notice?.title == "Too long to send from the phone")
    }

    /// Every kind the daemon can answer input with has words of its own,
    /// and one this build has never heard of is shown generically.
    @Test(arguments: [
        ("shell_input_off", "The phone doesn't type into shells"),
        ("agent_not_running", "This agent has ended"),
        ("agent_needs_input", "The agent is waiting at a prompt"),
        ("screen_changed", "The screen changed"),
        ("epoch_changed", "Tempest's phone service restarted"),
        ("delivery_unknown", "It may or may not have arrived"),
        ("multiline_unsafe", "Several lines can't be sent there now"),
        ("host_unreachable", "Can't reach buildbox"),
        ("agent_changed", "Another terminal took this agent's place"),
        ("agent_not_found", "This agent is gone"),
        ("too_busy", "The Mac is busy"),
        ("request_id_reused", "The app mixed up two requests"),
        ("herdr_core_unavailable", "Your message wasn't typed"),
        ("internal", "The Mac couldn't do that"),
        ("solar_flare", "The Mac couldn't do that"),
    ])
    func everyRefusalHasWordsOfItsOwn(kind: String, title: String) {
        let notice = InputNotice.refusal(
            refused(kind, "it said this"), for: .send("hello"), host: "buildbox")
        #expect(notice.title == title)
        #expect(!notice.detail.isEmpty)
        #expect(notice.action == (kind == "multiline_unsafe" ? .sendAsOneLine : nil))
        if kind == "solar_flare" || kind == "internal" {
            #expect(notice.detail.contains("it said this"), "the Mac's own words are shown")
            #expect(notice.detail.contains("may or may not"), "nothing is claimed")
        }
    }

    @Test func aLineThatWouldRunInAShellSaysWhy() {
        let notice = InputNotice.refusal(refused("shell_input_off"), for: .send("ok\n  !rm -rf x"))
        #expect(notice.title == "Not sent: it would run in a shell")
        let key = InputNotice.refusal(refused("shell_input_off"), for: .key(.enter, screen: "s"))
        #expect(key.detail.hasPrefix("Enter wasn't pressed."))
    }

    // MARK: Seen

    /// Closed and opened again, an agent has two views for a moment, and
    /// the old one may be the last to say anything.
    @Test func anOldViewLeavingDoesNotStopTheNewOne() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        model.setVisible(true, to: "old")
        model.setVisible(true, to: "new")
        model.setVisible(false, to: "old")
        #expect(model.isInFront)
        await eventually("read") { model.reading == .live }

        model.setVisible(false, to: "new")
        #expect(!model.isInFront)
    }

    @Test func aFinishedTurnIsMarkedSeenOnlyWhileInFront() async {
        let mac = ScriptedAgent()
        mac.show {
            $0.status = .finishedUnseen
            $0.turn = 3
        }
        let model = model(mac)
        func seen() -> [UInt64] { mac.state.withLock { $0.seen } }

        // Read, but not showing (the list is in front): not seen.
        await model.refresh()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(seen().isEmpty)

        // Showing, but the app is in the background: not seen.
        model.setForeground(false)
        model.setVisible(true)
        await model.refresh()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(seen().isEmpty)

        // In front: seen, with the turn of the screen read, and once.
        model.setForeground(true)
        await eventually("seen") { seen() == [3] }
        #expect(model.seenTurn == 3)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(seen() == [3], "the same turn is not marked again")

        // The next turn finishes while it is in front.
        mac.show {
            $0.turn = 4
            $0.version = "v2"
            $0.text = "done again"
        }
        await eventually("the next turn") { seen() == [3, 4] }

        // And one that finishes after the phone last read is never marked:
        // the app went to the background first.
        model.setForeground(false)
        mac.show {
            $0.turn = 5
            $0.version = "v3"
        }
        model.agentChanged(
            Agent(
                id: "a1", kind: .claude, label: "A", status: .finishedUnseen, worktreePath: "/w",
                turn: 5))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(seen() == [3, 4])
        model.setVisible(false)
    }

    @Test func theTurnMarkedIsTheOneTheScreenCarriedNotTheLists() async {
        let mac = ScriptedAgent()
        mac.show {
            $0.status = .finishedUnseen
            $0.turn = 2
        }
        let model = model(mac, poll: .seconds(30))
        // The list already knows of a later turn than the screen read.
        model.agentChanged(
            Agent(
                id: "a1", kind: .claude, label: "A", status: .finishedUnseen, worktreePath: "/w",
                turn: 7))
        model.setVisible(true)
        await eventually("seen") { mac.state.withLock { $0.seen } == [2] }
        model.setVisible(false)
    }

    @Test func onlyAFinishedUnseenTurnIsMarked() async {
        let mac = ScriptedAgent()
        let model = model(mac)
        model.setVisible(true)
        for status in [AgentStatus.idle, .working, .needsInput, .exited, .unknown("resting")] {
            mac.show {
                $0.status = status
                $0.turn += 1
                $0.version += "x"
            }
            await model.refresh()
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.state.withLock { $0.seen }.isEmpty)
        model.setVisible(false)
    }

    @Test func aFailedSeenIsTriedAgainLater() async {
        let mac = ScriptedAgent()
        let clock = TestClock()
        mac.show {
            $0.status = .finishedUnseen
            $0.turn = 1
        }
        mac.state.withLock { $0.seenError = lost }
        let model = model(mac, clock: clock)
        model.setVisible(true)
        await eventually("read") { model.reading == .live }
        try? await Task.sleep(for: .milliseconds(40))
        mac.state.withLock { $0.seenError = nil }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(mac.state.withLock { $0.seen }.isEmpty, "not on every read")
        clock.advance(6)
        await eventually("seen in the end") { mac.state.withLock { $0.seen } == [1] }
        model.setVisible(false)
    }

    // MARK: Gating

    /// The daemon of session 6 (Tempest 0.36 to 0.44): no `read`, `input`
    /// or `seen`. Rows stay placeholders and nothing is asked of it.
    @Test func againstASession6DaemonRowsStayPlaceholders() async throws {
        let hello = try JSONDecoder().decode(Hello.self, from: try Session6.data("hello.json"))
        #expect(!hello.supports(.read) && !hello.supports(.input) && !hello.supports(.seen))
        let access = AgentAccess(hello: hello)
        #expect(access == .none)

        // Its lists still decode, with no title and no turn.
        var state = LiveState()
        state.apply(
            try JSONDecoder().decode(Event.self, from: try Session6.data("event-snapshot.json")))
        let agents = try JSONDecoder().decode(
            AgentList.self, from: try Session6.data("agents.json"))
        state.agents = agents.agents
        state.worktrees = try JSONDecoder().decode(
            WorktreeList.self, from: try Session6.data("worktrees.json")
        ).worktrees
        state.terminals = try JSONDecoder().decode(
            TerminalList.self, from: try Session6.data("terminals.json")
        ).terminals
        #expect(state.agents.allSatisfy { $0.turn == nil })
        #expect(state.worktrees.allSatisfy { $0.title == nil })
        let list = AgentListModel(state, hello: hello)
        #expect(!list.allItems.isEmpty)
        for item in list.allItems {
            #expect(access.destination(for: item) == .placeholder)
            #expect(item.worktreeTitle == nil)
        }
        #expect(list.repos.first?.worktrees.first?.name == state.worktrees.first?.name)

        // And a model for one of its agents asks for nothing.
        let mac = ScriptedAgent()
        let model = model(mac, access: access)
        model.setVisible(true)
        #expect(await model.refresh() == false)
        await model.loadHistory()
        model.draft = "hello"
        await model.send()
        await model.press(.enter)
        await model.interrupt()
        try? await Task.sleep(for: .milliseconds(60))
        let asked = mac.state.withLock { $0 }
        #expect(asked.reads.isEmpty && asked.histories == 0 && asked.requestIDs.isEmpty)
        #expect(asked.seen.isEmpty)
        #expect(model.keyboard == .none && !model.canWrite)
        model.setVisible(false)
    }

    /// A daemon that offers `read` alone: the screen, and nothing to answer
    /// with. One with `read` and `input` but no `seen` marks nothing.
    @Test func theScreenIsReadOnlyOrUnmarkedAsTheFeaturesAllow() async throws {
        var hello = try JSONDecoder().decode(Hello.self, from: try Session6.data("hello.json"))
        hello.features.append("read")
        let readOnly = AgentAccess(hello: hello)
        #expect(readOnly == AgentAccess(read: true, input: false, seen: false))
        let agent = ListItem(
            Agent(id: "a1", kind: .unknown("jules"), label: "A", status: .idle, worktreePath: "/w"))
        let shell = ListItem(Terminal(id: "s", label: "Shell", status: .idle, worktreePath: "/w"))
        #expect(readOnly.destination(for: agent) == .agent, "an unknown kind is still an agent")
        #expect(agent.kindText == "Jules")
        #expect(readOnly.destination(for: shell) == .placeholder, "terminals are session 8's")

        let mac = ScriptedAgent()
        mac.show {
            $0.status = .finishedUnseen
            $0.turn = 1
        }
        let model = model(mac, access: readOnly)
        model.setVisible(true)
        await eventually("read") { model.reading == .live }
        #expect(model.keyboard == .none && !model.canWrite && !model.canInterrupt)
        model.draft = "hello"
        await model.send()
        await model.press(.enter)
        await model.interrupt()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.state.withLock { $0.requestIDs.isEmpty && $0.seen.isEmpty })

        // `input` arrives (the Mac was updated, and said hello again).
        hello.features.append("input")
        model.access = AgentAccess(hello: hello)
        #expect(model.keyboard == .all)
        await model.press(.enter)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.state.withLock { $0.keys.count == 1 && $0.seen.isEmpty })

        // `input` or `seen` without `read` are nothing: a key needs a screen.
        #expect(AgentAccess(read: false, input: true, seen: true) == .none)
        model.setVisible(false)
    }
}

/// The contract fixtures as session 6 vendored them (tempest3 `6616562`,
/// Tempest 0.36), kept to test the app against a daemon that cannot yet be
/// read or answered.
enum Session6 {
    static func data(_ name: String) throws -> Data {
        try Data(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "Resources/session6-daemon/\(name)"))
    }
}

struct ScreenTextTests {
    @Test func oddBytesAreDrawnNotObeyed() {
        let raw = "ok\u{1B}[31m\u{0}\u{7}\u{7F}\u{9B}end\r\nnext\ttab"
        #expect(ScreenText.display(raw) == "ok␛[31m␀␇␡\u{FFFD}end\nnext\ttab")
        // Characters that would make a prompt read otherwise than stored.
        #expect(
            ScreenText.display("rm \u{202E}txt.exe\u{202C} \u{2066}x\u{2069}") == "rm txt.exe x")
        #expect(ScreenText.display("one\u{2028}line\u{2029}still") == "one line still")
        // Ordinary text of any script, emoji and box drawing are left alone.
        let plain = "┌─┐ ❯ 1. Yes ⏺ 日本語 👩🏽‍💻 e\u{301} العربية"
        #expect(ScreenText.display(plain) == plain)
        #expect(ScreenText.display("") == "")
    }

    /// Text no terminal should hold, straight from JSON: it decodes or is
    /// refused, and is drawn either way without a crash.
    @Test(arguments: [
        #""\ud83d""#, #""\udc00\ud800""#, #""a\u0000b\uffff\ufffe""#,
        #""\u202e\u0007\u001b]0;title\u0007""#,
    ])
    func textFromJSONNeverCrashes(_ json: String) {
        let body = Data(
            #"{"agentId":"a","epoch":"e","screen":"s","version":"v","unchanged":false,"text":\#(json),"truncated":false,"columns":80,"rows":24,"status":"idle","turn":0}"#
                .utf8)
        if let screen = try? JSONDecoder().decode(AgentScreen.self, from: body) {
            let drawn = ScreenText.display(screen.text ?? "")
            #expect(!drawn.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" && $0 != "\t" })
        }
    }

    @Test func aVeryLongLineAndAVeryLongScreenAreKeptWhole() {
        let line = String(repeating: "wide ", count: 20_000)
        #expect(ScreenText.display(line).count == line.count)
        let tall = (0..<5_000).map { "row \($0)" }.joined(separator: "\n")
        #expect(ScreenText.above(history: tall, screen: "row 4998\nrow 4999").hasSuffix("row 4997"))
    }

    /// Colours go with the text through all that is done to it before it is
    /// drawn.
    @Test func colorsStayWithTheirText() {
        func run(_ start: Int, _ length: Int) -> StyleRun {
            StyleRun(start: start, length: length, style: 0)
        }
        func colors(_ lines: [[StyleRun]]) -> TextColors {
            TextColors(styles: [TextStyle(bold: true)], lines: lines)
        }
        // A character that is left out; one that is replaced; none.
        let raw = "a\u{202E}bc \u{200F}de\n\u{1B}x\u{2028}y\nplain"
        #expect(ScreenText.display(raw) == "abc de\n␛x y\nplain")
        #expect(
            ScreenText.colors(colors([[run(0, 3), run(5, 3)], [run(3, 1)], []]), of: raw)
                == colors([[run(0, 2), run(4, 2)], [run(3, 1)], []]))
        #expect(ScreenText.colors(colors([[run(1, 1)]]), of: "a\u{202E}b") == colors([[]]))
        // Those of another text are none.
        #expect(ScreenText.colors(colors([[]]), of: raw) == nil)
        #expect(ScreenText.colors(nil, of: raw) == nil)

        let history = "one  \r\ntwo\nthree\nfour"
        let above = ScreenText.above(history: history, screen: "three\nfour")
        #expect(above == "one\ntwo")
        let all = colors([[run(0, 3)], [run(1, 1)], [run(2, 1)], []])
        #expect(
            ScreenText.colors(all, of: above, from: history) == colors([[run(0, 3)], [run(1, 1)]]))
        #expect(ScreenText.colors(colors([[]]), of: above, from: history) == nil)
    }

    @Test func historyJoinsTheScreenWhereTheyOverlap() {
        let history = "one\ntwo\nthree\nfour\nfive"
        // The screen is the end of the history.
        #expect(ScreenText.above(history: history, screen: "four\nfive") == "one\ntwo\nthree")
        // Spaces at line ends and empty lines at the end do not matter.
        #expect(ScreenText.above(history: "one\ntwo  \nthree\n\n", screen: "two\nthree ") == "one")
        // It scrolled a line between the two reads.
        #expect(
            ScreenText.above(history: history, screen: "three\nfour\nfive\nsix") == "one\ntwo")
        // It was redrawn meanwhile: the screen's own length is taken off.
        #expect(ScreenText.above(history: history, screen: "⏺ ask\n❯ 1. Yes") == "one\ntwo\nthree")
        // A chance match of one line does not count as the overlap.
        #expect(
            ScreenText.above(history: "a\nb\nc\n\nprompt", screen: "prompt\nx\ny\nz") == "a")
        // Nothing above the screen, and no screen at all.
        #expect(ScreenText.above(history: "four\nfive", screen: "four\nfive") == "")
        #expect(ScreenText.above(history: history, screen: "") == history)
        #expect(ScreenText.above(history: "", screen: "x") == "")
    }
}

struct WorktreeTitleTests {
    @Test func aWorktreesTitleIsShownInPlaceOfItsName() throws {
        let titled = Worktree(
            id: "w1", name: "read-and-answer", path: "/code/w1", repoId: "r", repoName: "R",
            title: "Agent screen")
        let plain = Worktree(id: "w2", name: "main", path: "/code/w2", repoId: "r", repoName: "R")
        let blank = Worktree(
            id: "w3", name: "spare", path: "/code/w3", repoId: "r", repoName: "R", title: "")
        let agents = [
            Agent(
                id: "a", kind: .claude, label: "A", status: .needsInput, worktreePath: "/code/w1",
                worktreeId: "w1", worktreeName: "read-and-answer", reportsStatus: true),
            // Matched by its path, as an older agent entry would be.
            Agent(id: "b", kind: .vibe, label: "B", status: .idle, worktreePath: "/code/w1"),
            Agent(
                id: "c", kind: .codex, label: "C", status: .idle, worktreePath: "/code/w2",
                worktreeId: "w2", worktreeName: "main"),
        ]
        let list = AgentListModel(
            LiveState(worktrees: [titled, plain, blank], agents: agents),
            hello: AgentListModelTests.current)
        #expect(list.repos.first?.worktrees.map(\.name) == ["Agent screen", "main", "spare"])
        #expect(list.item(id: "a")?.worktreeText == "Agent screen")
        #expect(list.item(id: "b")?.worktreeText == "Agent screen")
        #expect(list.item(id: "c")?.worktreeText == "main")
        #expect(list.needsYou.first?.worktreeText == "Agent screen")
        #expect(list.item(id: "b")?.kindText == "Vibe")

        // The recorded worktree has a title, and it travels both ways.
        let recorded = try JSONDecoder().decode(
            WorktreeList.self, from: try Contract.data("worktrees.json"))
        #expect(recorded.worktrees.first?.title == "Fix the login page")
        let again = try JSONDecoder().decode(
            WorktreeList.self, from: try JSONEncoder().encode(recorded))
        #expect(again == recorded)
    }
}
