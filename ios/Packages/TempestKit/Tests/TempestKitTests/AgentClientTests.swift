import Foundation
import Testing

@testable import TempestKit

/// Level 2 (CLAUDE.md rule 6): reading and answering an agent, through the
/// real client against the in-process fake.
@Suite(.serialized)
struct AgentClientTests {
    static let prompt = AgentScreen(
        agentId: "a1", epoch: "", screen: "hash-1", version: "v1",
        text: "⏺ Running one\n\n Do you want to run one?\n ❯ 1. Yes\n   2. No", columns: 120,
        rows: 36, status: .needsInput, needs: "permission", turn: 3)

    func paired(_ fake: FakeCompanion) -> CompanionClient {
        let key = SoftwarePhoneKey()
        fake.register(key)
        fake.state.withLock { $0.screens["a1"] = Self.prompt }
        return CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [fake.endpoint], key: key,
            configuration: .quick())
    }

    @Test func theScreenIsReadAndAnUnchangedOneComesBackEmpty() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        let screen = try await client.screen(agent: "a1", since: nil)
        #expect(screen.text == Self.prompt.text && !screen.unchanged)
        #expect(screen.epoch == "fake-epoch" && screen.turn == 3 && screen.refusal == nil)
        #expect((screen.columns, screen.rows) == (120, 36))

        let same = try await client.screen(agent: "a1", since: screen.version)
        #expect(same.unchanged && same.text == nil && same.screen == screen.screen)
        #expect(
            fake.state.withLock { $0.reads } == ["screen a1 since=-", "screen a1 since=v1"])
    }

    @Test func historyIsAskedForWithItsLines() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        fake.state.withLock {
            $0.histories["a1"] = AgentHistory(
                agentId: "a1", text: "row 1\nrow 2", truncated: true, complete: false)
        }
        let history = try await client.history(agent: "a1", lines: 200)
        #expect(history.text == "row 1\nrow 2" && history.truncated && !history.complete)
        _ = try await client.history(agent: "a1", lines: nil)
        #expect(
            fake.state.withLock { $0.reads } == ["history a1 lines=200", "history a1 lines=-"])
    }

    /// An id is whatever the daemon sent. One with a slash or a space in
    /// it still names one agent, not another path.
    @Test func anAgentsIdIsOnePathSegmentWhateverIsInIt() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        let odd = "ssh://box/a b?c#d%e"
        fake.state.withLock { $0.screens[odd] = Self.prompt }
        _ = try await client.screen(agent: odd, since: "v 0&x=1")
        #expect(fake.state.withLock { $0.reads } == ["screen \(odd) since=v 0&x=1"])
    }

    @Test func inputCarriesItsIdEpochAndScreen() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        let screen = try await client.screen(agent: "a1", since: nil)

        let sent = try await client.send(
            agent: "a1", SendRequest(requestId: "request-1", epoch: screen.epoch, text: "héllo\n2"))
        #expect(sent == InputReply(requestId: "request-1", repeated: false, stopped: nil))
        let pressed = try await client.press(
            agent: "a1",
            KeyRequest(
                requestId: "request-2", epoch: screen.epoch, screen: screen.screen, key: .yes))
        #expect(!pressed.repeated)
        let stopped = try await client.interrupt(
            agent: "a1", InterruptRequest(requestId: "request-3", epoch: screen.epoch))
        #expect(stopped.stopped == true)

        let state = fake.state.withLock { $0 }
        #expect(state.typed == ["send a1 héllo\n2", "keys a1 y", "interrupt a1"])
        #expect(
            state.inputs == [
                FakeCompanion.Input(
                    agent: "a1", verb: "send", requestId: "request-1", epoch: "fake-epoch",
                    text: "héllo\n2"),
                FakeCompanion.Input(
                    agent: "a1", verb: "keys", requestId: "request-2", epoch: "fake-epoch",
                    screen: "hash-1", key: "y"),
                FakeCompanion.Input(
                    agent: "a1", verb: "interrupt", requestId: "request-3", epoch: "fake-epoch"),
            ])
    }

    /// The connection drops after the daemon carried the request out. The
    /// client asks again with the same body, and nothing is typed twice.
    @Test func aDroppedConnectionIsRetriedWithTheSameIdAndTypedOnce() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        _ = try await client.screen(agent: "a1", since: nil)
        fake.state.withLock { $0.dropInputs = 1 }
        let reply = try await client.send(
            agent: "a1", SendRequest(requestId: "request-1", epoch: "fake-epoch", text: "once"))
        #expect(reply.repeated, "the second try found it already done")
        let state = fake.state.withLock { $0 }
        #expect(state.inputs.map(\.requestId) == ["request-1", "request-1"])
        #expect(state.typed == ["send a1 once"])

        // The same id for something else is the phone's bug, and is refused.
        await #expect {
            try await client.send(
                agent: "a1", SendRequest(requestId: "request-1", epoch: "fake-epoch", text: "other")
            )
        } throws: { error in
            (error as? CompanionError)?.kind == .requestIdReused
        }
        #expect(fake.state.withLock { $0.typed.count } == 1)
    }

    @Test func aSessionThatEndedIsOpenedAgainAndTheInputTypedOnce() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        _ = try await client.screen(agent: "a1", since: nil)
        fake.endSessions()
        _ = try await client.press(
            agent: "a1",
            KeyRequest(requestId: "request-1", epoch: "fake-epoch", screen: "hash-1", key: .enter))
        #expect(fake.state.withLock { $0.typed } == ["keys a1 enter"])
        #expect(fake.state.withLock { $0.sessionsIssued } == 2)
    }

    @Test func aKeyForAScreenThatChangedOrAnotherRunIsRefused() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        await #expect {
            try await client.press(
                agent: "a1",
                KeyRequest(
                    requestId: "request-1", epoch: "fake-epoch", screen: "hash-0", key: .enter))
        } throws: { error in
            (error as? CompanionError)?.kind == .screenChanged
        }
        await #expect {
            try await client.send(
                agent: "a1", SendRequest(requestId: "request-2", epoch: "earlier", text: "x"))
        } throws: { error in
            (error as? CompanionError)?.kind == .epochChanged
        }
        // The same request again gets the same refusal: one id, one outcome.
        await #expect {
            try await client.press(
                agent: "a1",
                KeyRequest(
                    requestId: "request-1", epoch: "fake-epoch", screen: "hash-0", key: .enter))
        } throws: { error in
            (error as? CompanionError)?.kind == .screenChanged
        }
        #expect(fake.state.withLock { $0.typed }.isEmpty)
    }

    /// Each new error kind arrives as itself; one this build has never
    /// heard of is handled as `internal`, with its message kept.
    @Test(arguments: [
        "agent_not_found", "not_an_agent", "agent_not_running", "agent_changed",
        "agent_needs_input", "shell_input_off", "screen_changed", "epoch_changed",
        "request_id_reused", "delivery_unknown", "multiline_unsafe", "host_unreachable",
        "too_busy", "solar_flare",
    ])
    func everyErrorKindArrives(_ kind: String) async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        fake.state.withLock { $0.refusals = [kind] }
        do {
            _ = try await client.send(
                agent: "a1", SendRequest(requestId: "request-1", epoch: "fake-epoch", text: "x"))
            Issue.record("\(kind) was not thrown")
        } catch let error as CompanionError {
            guard case .api(let api, let status) = error else {
                Issue.record("\(error)")
                return
            }
            #expect(api.kind.rawValue == kind && api.message == "fake: \(kind)")
            #expect(status == FakeCompanion.statuses[kind] ?? 500)
            #expect(!error.isNoAnswer, "the daemon answered: it is not retried")
            if kind == "solar_flare" {
                #expect(error.kind == .internal)
            } else {
                #expect(error.kind == ErrorKind(rawValue: kind))
                if case .unknown = api.kind { Issue.record("\(kind) is not known") }
            }
            #expect(error.errorDescription?.isEmpty == false)
        }
        #expect(fake.state.withLock { $0.typed }.isEmpty)
    }

    @Test func aTurnIsMarkedSeenAndNeverGoesBack() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        #expect(try await client.seen(agent: "a1", turn: 3).seenTurn == 3)
        #expect(try await client.seen(agent: "a1", turn: 1).seenTurn == 3)
        await #expect {
            try await client.seen(agent: "a1", turn: 9)
        } throws: { error in
            (error as? CompanionError)?.kind == .badRequest
        }
        await #expect {
            try await client.seen(agent: "nobody", turn: 1)
        } throws: { error in
            (error as? CompanionError)?.kind == .agentNotFound
        }
    }

    /// A daemon of session 6 has none of these endpoints, and says so in
    /// `hello`. Asked anyway, it answers `not_found`.
    @Test func anOlderDaemonOffersNoneOfIt() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        fake.state.withLock {
            $0.features = ["worktrees", "agents", "events", "pairing", "terminals"]
        }
        let hello = try await client.fetchHello()
        #expect(AgentAccess(hello: hello) == .none)
        await #expect {
            try await client.screen(agent: "a1", since: nil)
        } throws: { error in
            (error as? CompanionError)?.kind == .notFound
        }
        await #expect {
            try await client.send(
                agent: "a1", SendRequest(requestId: "request-1", epoch: "fake-epoch", text: "x"))
        } throws: { error in
            (error as? CompanionError)?.kind == .notFound
        }
    }

    /// The model on the real client: a key whose answers are lost on the
    /// way is asked after with the one id until the user gets an answer,
    /// and was pressed once.
    @MainActor @Test func theModelAsksAfterALostKeyWithItsOneId() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        var timing = AgentScreenModel.Timing()
        timing.retryDelay = .milliseconds(1)
        let model = AgentScreenModel(
            agentID: "a1", access: AgentAccess(read: true, input: true, seen: true),
            timing: timing
        ) { client }
        #expect(await model.refresh())
        #expect(model.atPrompt && model.needs == "permission")

        // The client tries twice for each of the model's two tries.
        fake.state.withLock { $0.dropInputs = 4 }
        await model.press(.enter)
        let pending = try #require(model.unanswered)
        #expect(model.notice?.action == .retry)
        await model.retry()
        #expect(model.unanswered == nil && model.notice == nil)

        let state = fake.state.withLock { $0 }
        #expect(state.inputs.count == 5)
        #expect(Set(state.inputs.map(\.requestId)) == [pending.id])
        #expect(Set(state.inputs.map(\.screen)) == ["hash-1"])
        #expect(state.typed == ["keys a1 enter"])
        #expect(UUID(uuidString: pending.id) != nil, "a UUID, as the daemon asks")

        // A turn it finishes is marked seen through the same client.
        fake.state.withLock {
            $0.screens["a1"]?.status = .finishedUnseen
            $0.screens["a1"]?.version = "v2"
        }
        model.setVisible(true)
        await eventually("seen") { fake.state.withLock { $0.seen["a1"] } == 3 }
        model.setVisible(false)
    }
}
