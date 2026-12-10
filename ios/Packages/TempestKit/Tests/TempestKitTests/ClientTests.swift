import Foundation
import Synchronization
import Testing

@testable import TempestKit

/// A clock the test moves by hand.
final class TestClock: Sendable {
    private let current = Mutex(Date(timeIntervalSince1970: 1_796_000_000))
    var now: Date { current.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 += seconds } }
}

extension ClientConfiguration {
    static func quick(_ clock: TestClock? = nil) -> ClientConfiguration {
        var configuration = ClientConfiguration()
        configuration.probeTimeout = 2
        configuration.requestTimeout = 5
        configuration.firstRetry = 0.05
        configuration.maxRetry = 0.2
        configuration.silenceTimeout = 3
        if let clock { configuration.now = { clock.now } }
        return configuration
    }
}

/// Reads updates until `wanted` matches one, or fails after `seconds`.
func next(
    _ updates: inout AsyncStream<CompanionClient.StreamUpdate>.Iterator,
    within seconds: Double = 5,
    where wanted: (CompanionClient.StreamUpdate) -> Bool
) async throws -> CompanionClient.StreamUpdate {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        guard let update = await updates.next() else { break }
        if wanted(update) { return update }
    }
    throw TimedOut()
}

struct TimedOut: Error {}

func isEvent(_ update: CompanionClient.StreamUpdate) -> Bool {
    if case .event = update { return true }
    return false
}

let worker = Agent(id: "a1", kind: .claude, label: "Worker", status: .idle, worktreePath: "/w")

func withStatus(_ status: AgentStatus) -> Agent {
    var agent = worker
    agent.status = status
    return agent
}

/// Level 2 (CLAUDE.md rule 6): the client against an in-process fake.
@Suite(.serialized)
struct ClientTests {
    func paired(
        _ fake: FakeCompanion, clock: TestClock? = nil
    ) -> (CompanionClient, SoftwarePhoneKey) {
        let key = SoftwarePhoneKey()
        fake.register(key)
        let client = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [fake.endpoint], key: key,
            configuration: .quick(clock))
        return (client, key)
    }

    @Test func aSessionIsOpenedAndReplacedBeforeItEnds() async throws {
        let fake = try await FakeCompanion()
        fake.state.withLock { $0.agents = [worker] }
        let clock = TestClock()
        let (client, _) = paired(fake, clock: clock)

        #expect(try await client.agents() == [worker])
        #expect(try await client.agents() == [worker])
        #expect(fake.state.withLock { $0.sessionsIssued } == 1)

        // 14 minutes on, less than the margin is left: a new session first.
        clock.advance(14 * 60 + 1)
        #expect(try await client.agents() == [worker])
        #expect(fake.state.withLock { $0.sessionsIssued } == 2)
    }

    @Test func aRefusedSessionIsOpenedAgainOnce() async throws {
        let fake = try await FakeCompanion()
        let (client, _) = paired(fake)
        _ = try await client.agents()
        // The daemon restarted: the token is unknown now.
        fake.endSessions()
        _ = try await client.agents()
        #expect(fake.state.withLock { $0.sessionsIssued } == 2)

        // Refused every time: one retry, then the error.
        fake.state.withLock { $0.alwaysUnauthorized = true }
        await #expect {
            try await client.agents()
        } throws: { error in
            (error as? CompanionError)?.kind == .unauthorized
        }
        #expect(fake.state.withLock { $0.sessionsIssued } == 3)
    }

    @Test func concurrentRequestsShareOneSession() async throws {
        let fake = try await FakeCompanion()
        let (client, _) = paired(fake)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { _ = try await client.agents() } }
            try await group.waitForAll()
        }
        #expect(fake.state.withLock { $0.sessionsIssued } == 1)
    }

    @Test func aWrongCertificateIsRefused() async throws {
        let fake = try await FakeCompanion()
        let key = SoftwarePhoneKey()
        fake.register(key)
        let client = CompanionClient(
            fingerprint: String(repeating: "0", count: 64), endpoints: [fake.endpoint], key: key,
            configuration: .quick())
        await #expect(throws: CompanionError.wrongCertificate) { try await client.connect() }
        await #expect(throws: CompanionError.wrongCertificate) { try await client.agents() }
        // Nothing was ever sent to it: TLS ended before a request.
        #expect(fake.state.withLock { $0.requests }.isEmpty)
        #expect(await client.endpoint == nil)
    }

    @Test func theFirstAddressToAnswerIsUsedAndRemembered() async throws {
        let fake = try await FakeCompanion()
        let key = SoftwarePhoneKey()
        fake.register(key)
        // A port nothing listens on, an address that never answers, then the Mac.
        let dead = Endpoint(host: "127.0.0.1", port: 1)
        let silent = Endpoint(host: "192.0.2.1", port: fake.port)
        let client = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [dead, silent, fake.endpoint], key: key,
            configuration: .quick())
        let remembered = Mutex<[Endpoint]>([])
        await client.onEndpointChange { endpoint in remembered.withLock { $0.append(endpoint) } }
        #expect(try await client.connect() == fake.endpoint)
        #expect(remembered.withLock { $0 } == [fake.endpoint])
        #expect(await client.hello?.supports(.events) == true)

        // A remembered address is tried first, and found again if it stops answering.
        let moved = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [fake.endpoint], key: key, remembered: dead,
            configuration: .quick())
        #expect(try await moved.agents() == [])
        #expect(await moved.endpoint == fake.endpoint)
    }

    /// The app's first request is `hello`, with the last launch's address:
    /// a network that has gone (a cable unplugged) must not be all it tries.
    @Test func helloLooksForTheMacWhenTheRememberedAddressIsGone() async throws {
        let fake = try await FakeCompanion()
        let key = SoftwarePhoneKey()
        fake.register(key)
        let dead = Endpoint(host: "127.0.0.1", port: 1)
        let client = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [dead, fake.endpoint], key: key,
            remembered: dead, configuration: .quick())
        #expect(try await client.fetchHello().supports(.events))
        #expect(await client.endpoint == fake.endpoint)

        // With nowhere left to look, the error says so in plain words, and
        // the next try looks everywhere again.
        let lost = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [dead], key: key, remembered: dead,
            configuration: .quick())
        await #expect(throws: CompanionError.unreachable) { try await lost.fetchHello() }
        #expect(await lost.endpoint == nil)
        await lost.discovered([fake.endpoint])
        #expect(try await lost.fetchHello().supports(.events))

        for code in [URLError.Code.cannotConnectToHost, .timedOut, .notConnectedToInternet] {
            #expect(
                CompanionError.transport(code).localizedDescription
                    == CompanionError.unreachable.localizedDescription)
        }
    }

    @Test func bonjourAddressesAreTriedButTheCertificateDecides() async throws {
        let fake = try await FakeCompanion()
        let other = try await FakeCompanion()  // the same certificate, another "Mac"
        let key = SoftwarePhoneKey()
        fake.register(key)
        let client = CompanionClient(
            fingerprint: String(repeating: "1", count: 64), endpoints: [], key: key,
            configuration: .quick())
        await client.discovered([other.endpoint])
        await #expect(throws: CompanionError.wrongCertificate) { try await client.connect() }

        let found = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [Endpoint(host: "127.0.0.1", port: 1)],
            key: key, configuration: .quick())
        await found.discovered([fake.endpoint])
        #expect(try await found.connect() == fake.endpoint)
    }

    @Test func aRemovedPhoneIsToldNotPaired() async throws {
        let fake = try await FakeCompanion()
        let (client, key) = paired(fake)
        _ = try await client.agents()
        fake.state.withLock { $0.phones[key.phoneId] = nil }
        fake.endSessions()
        await #expect {
            try await client.agents()
        } throws: { error in
            (error as? CompanionError)?.kind == .notPaired
        }
    }

    @Test func pairingAllowedAndDenied() async throws {
        let fake = try await FakeCompanion()
        let secrets = MemoryStore()
        let vault = KeyVault(store: secrets, kind: .software)
        let code = PairingCode(
            name: "Fake Mac", addresses: ["127.0.0.1"], port: fake.port,
            fingerprint: fake.fingerprint, code: FakeCompanion.code)

        let pairing = try Pairing(code: code, vault: vault)
        #expect(pairing.checkDigits.count == 6)
        let mac = try await pairing.complete(phoneName: "Test phone", configuration: .quick())
        #expect(mac.phoneId == pairing.key.phoneId)
        #expect(mac.name == "Fake Mac" && mac.lastEndpoint == fake.endpoint)
        // The key it kept opens sessions.
        let client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints,
            key: try vault.load(mac.keyReference), configuration: .quick())
        _ = try await client.agents()

        fake.state.withLock { $0.pairing = .deny }
        let denied = try Pairing(code: code, vault: vault)
        await #expect {
            try await denied.complete(phoneName: "Test phone", configuration: .quick())
        } throws: { error in
            (error as? CompanionError)?.kind == .approvalDenied
        }
        #expect(throws: KeyError.notFound) { try vault.load(denied.keyReference) }

        var wrong = code
        wrong.code = String(repeating: "0", count: 32)
        let closed = try Pairing(code: wrong, vault: vault)
        await #expect {
            try await closed.complete(phoneName: "Test phone", configuration: .quick())
        } throws: { error in
            (error as? CompanionError)?.kind == .pairingClosed
        }
    }

    // MARK: Events

    @Test func eventsArriveAndResumeAfterADrop() async throws {
        let fake = try await FakeCompanion()
        fake.onEvents { index, _, socket in
            switch index {
            case 0:
                await socket.send(.snapshot(seq: 4, epoch: "e1", worktrees: [], agents: [worker]))
                await socket.send(.agent(seq: 5, agent: withStatus(.working)))
                try? await Task.sleep(for: .milliseconds(200))
                socket.drop()
            default:
                // Resumed: a change already applied, then the next one.
                await socket.send(.agent(seq: 5, agent: withStatus(.working)))
                await socket.send(.agent(seq: 6, agent: withStatus(.needsInput)))
                await socket.send(.heartbeat(seq: 6))
                await socket.hold()
            }
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        var state = LiveState()
        for _ in 0..<3 {
            if case .event(let event) = try await next(&updates, where: isEvent) {
                state.apply(event)
            }
        }
        #expect(state.agents.map(\.status) == [.needsInput])
        #expect((state.epoch, state.seq) == ("e1", 6))
        #expect(fake.state.withLock { $0.eventConnections } == ["", "epoch=e1&since=5"])
    }

    @Test func aResumeTheDaemonCannotFillGetsASnapshot() async throws {
        let fake = try await FakeCompanion()
        fake.onEvents { index, query, socket in
            switch index {
            case 0:
                await socket.send(.snapshot(seq: 9, epoch: "old", worktrees: [], agents: [worker]))
                socket.drop()
            case 1:
                // Another epoch (the daemon restarted): a fresh snapshot.
                #expect(query["epoch"] == "old")
                await socket.send(.snapshot(seq: 1, epoch: "new", worktrees: [], agents: []))
                // Then a gap: seq 3 without 2. The phone must start over.
                await socket.send(.agent(seq: 3, agent: worker))
                await socket.hold()
            default:
                await socket.send(.snapshot(seq: 3, epoch: "new", worktrees: [], agents: [worker]))
                await socket.hold()
            }
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        var seen: [Event] = []
        for _ in 0..<3 {
            if case .event(let event) = try await next(&updates, where: isEvent) {
                seen.append(event)
            }
        }
        #expect(
            seen == [
                .snapshot(seq: 9, epoch: "old", worktrees: [], agents: [worker]),
                .snapshot(seq: 1, epoch: "new", worktrees: [], agents: []),
                .snapshot(seq: 3, epoch: "new", worktrees: [], agents: [worker]),
            ])
        #expect(
            fake.state.withLock { $0.eventConnections } == ["", "epoch=old&since=9", ""])
    }

    @Test func aRefusedResumeStartsAgainWithoutOne() async throws {
        let fake = try await FakeCompanion()
        fake.onEvents { index, _, socket in
            if index == 0 {
                await socket.send(.snapshot(seq: 2, epoch: "refuse", worktrees: [], agents: []))
                socket.drop()
            } else {
                await socket.send(.snapshot(seq: 7, epoch: "fresh", worktrees: [], agents: []))
                await socket.hold()
            }
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        _ = try await next(&updates, where: isEvent)
        let second = try await next(&updates, where: isEvent)
        #expect(second == .event(.snapshot(seq: 7, epoch: "fresh", worktrees: [], agents: [])))
        // The handshake with ?epoch=refuse answered 400; the next had no resume.
        #expect(
            fake.state.withLock { $0.eventConnections } == ["", "epoch=refuse&since=2", ""])
    }

    @Test func aClosedSessionOpensANewOneAndResumes() async throws {
        let fake = try await FakeCompanion()
        fake.onEvents { index, _, socket in
            if index == 0 {
                await socket.send(.snapshot(seq: 3, epoch: "e", worktrees: [], agents: [worker]))
                // The token still works here, so only the close code can
                // tell the phone to open a new session.
                await socket.close(4401)
            } else {
                await socket.send(.agent(seq: 4, agent: withStatus(.finishedUnseen)))
                await socket.hold()
            }
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        _ = try await next(&updates, where: isEvent)
        var between: [CompanionClient.StreamUpdate] = []
        let change = try await next(&updates) { update in
            between.append(update)
            return isEvent(update)
        }
        #expect(change == .event(.agent(seq: 4, agent: withStatus(.finishedUnseen))))
        #expect(fake.state.withLock { $0.sessionsIssued } == 2)
        #expect(fake.state.withLock { $0.eventConnections } == ["", "epoch=e&since=3"])
        // An ordinary end of session shows no error.
        #expect(!between.contains { if case .disconnected = $0 { true } else { false } })
    }

    @Test func unknownEventKindsAndValuesAreSkippedOrKept() async throws {
        let fake = try await FakeCompanion()
        fake.onEvents { _, _, socket in
            await socket.send(.snapshot(seq: 1, epoch: "e", worktrees: [], agents: []))
            // A change of a kind this build does not know takes seq 2, and
            // a message with no seq takes none: neither leaves a gap.
            await socket.send(#"{"type":"terminalOutput","seq":2,"bytes":"AA=="}"#)
            await socket.send(#"{"type":"daemonState","connected":true}"#)
            await socket.send(
                #"{"type":"agent","seq":3,"hue":"teal","agent":{"id":"x","kind":"jules","label":"J","status":"compacting","worktreePath":"/w","sparkle":1}}"#
            )
            await socket.hold()
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        _ = try await next(&updates, where: isEvent)
        let change = try await next(&updates, where: isEvent)
        guard case .event(.agent(let seq, let agent)) = change else {
            Issue.record("expected an agent, got \(change)")
            return
        }
        #expect(seq == 3)
        #expect(agent.kind == .unknown("jules"))
        #expect(agent.status == .unknown("compacting"))
        #expect(fake.state.withLock { $0.eventConnections } == [""], "no reconnect was needed")
    }

    /// Terminal events (Tempest 0.37) are applied in order with the rest,
    /// count towards `seq`, and a gap in them asks for a snapshot.
    @Test func terminalEventsArriveInOrder() async throws {
        let shell = Terminal(id: "s1", label: "Server", status: .idle, worktreePath: "/w")
        let finished = Terminal(
            id: "s1", label: "Server", status: .exited, exitCode: 130, worktreePath: "/w")
        let fake = try await FakeCompanion()
        fake.onEvents { index, _, socket in
            if index == 0 {
                await socket.send(
                    .snapshot(
                        seq: 1, epoch: "e", worktrees: [], agents: [worker], terminals: [shell]))
                await socket.send(.terminal(seq: 2, terminal: finished))
                await socket.send(.agent(seq: 3, agent: withStatus(.working)))
                await socket.send(.terminalRemoved(seq: 4, id: "s1"))
                // Then a gap: 6 without 5.
                await socket.send(
                    .terminal(
                        seq: 6,
                        terminal: Terminal(id: "s2", label: "B", status: .idle, worktreePath: "/w"))
                )
                await socket.hold()
            } else {
                await socket.send(.snapshot(seq: 6, epoch: "e", worktrees: [], agents: []))
                await socket.hold()
            }
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        var state = LiveState()
        var seen: [Event] = []
        for _ in 0..<4 {
            if case .event(let event) = try await next(&updates, where: isEvent) {
                seen.append(event)
                state.apply(event)
                if seen.count == 2 { #expect(state.terminals == [finished]) }
            }
        }
        #expect(seen.map(\.seq) == [1, 2, 3, 4])
        #expect(state.terminals.isEmpty && state.agents.map(\.status) == [.working])
        let fresh = try await next(&updates, where: isEvent)
        #expect(fresh == .event(.snapshot(seq: 6, epoch: "e", worktrees: [], agents: [])))
        #expect(fake.state.withLock { $0.eventConnections } == ["", ""], "a gap starts over")
    }

    @Test func theTerminalListIsAskedForWhenOffered() async throws {
        let fake = try await FakeCompanion()
        let shell = Terminal(
            id: "s1", label: "Server", status: .working, reportsStatus: true, worktreePath: "/w",
            placement: .noTab)
        fake.state.withLock { $0.terminals = [shell] }
        let (client, _) = paired(fake)
        #expect(try await client.fetchHello().supports(.terminals))
        #expect(try await client.terminals() == [shell])
        // A daemon without them answers not_found, as any unknown path.
        fake.state.withLock { $0.features.removeAll { $0 == "terminals" } }
        #expect(try await !client.fetchHello().supports(.terminals))
        await #expect {
            try await client.terminals()
        } throws: { error in
            (error as? CompanionError)?.kind == .notFound
        }
    }

    @Test func heartbeatsAreReported() async throws {
        let fake = try await FakeCompanion()
        fake.onEvents { _, _, socket in
            await socket.send(.snapshot(seq: 2, epoch: "e", worktrees: [], agents: []))
            await socket.send(.heartbeat(seq: 2))
            await socket.hold()
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        _ = try await next(&updates, where: isEvent)
        let beat = try await next(&updates) { $0 == .heartbeat }
        #expect(beat == .heartbeat)
    }

    @Test func aRemovedPhoneEndsTheStream() async throws {
        let fake = try await FakeCompanion()
        let (client, key) = paired(fake)
        fake.state.withLock { $0.phones[key.phoneId] = nil }
        var updates = client.events().makeAsyncIterator()
        let update = try await next(&updates) { update in
            if case .disconnected = update { return true }
            return false
        }
        guard case .disconnected(let error) = update else { return }
        #expect(error.kind == .notPaired)
        #expect(await updates.next() == nil, "the stream finished")
    }

    @Test func theStreamReconnectsAfterTheMacComesBack() async throws {
        let fake = try await FakeCompanion()
        let opened = Mutex(0)
        fake.onEvents { index, _, socket in
            opened.withLock { $0 += 1 }
            await socket.send(.snapshot(seq: 1, epoch: "e\(index)", worktrees: [], agents: []))
            if index < 2 {
                socket.drop()
            } else {
                await socket.hold()
            }
        }
        let (client, _) = paired(fake)
        var updates = client.events().makeAsyncIterator()
        for _ in 0..<3 { _ = try await next(&updates, where: isEvent) }
        #expect(opened.withLock { $0 } == 3)
    }
}
