import Foundation
import Synchronization
import Testing

@testable import TempestKit

/// Reads a terminal's updates until `wanted` matches one, or fails after
/// `seconds`. Returns everything read, the match last.
func read(
    _ updates: inout AsyncStream<TerminalUpdate>.Iterator, within seconds: Double = 5,
    until wanted: @Sendable (TerminalUpdate) -> Bool
) async throws -> [TerminalUpdate] {
    var seen: [TerminalUpdate] = []
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        guard let update = await updates.next() else { break }
        seen.append(update)
        if wanted(update) { return seen }
    }
    Issue.record("the stream ended or timed out after \(seen)")
    throw TimedOut()
}

/// Level 2 (CLAUDE.md rule 6): a terminal's stream, through the real client
/// against the in-process fake.
@Suite(.serialized)
struct TerminalClientTests {
    func paired(_ fake: FakeCompanion) -> CompanionClient {
        let key = SoftwarePhoneKey()
        fake.register(key)
        return CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [fake.endpoint], key: key,
            configuration: .quick())
    }

    static let open = StreamMessage.screen(columns: 100, rows: 30, reason: .open)

    @Test func theStreamCarriesMessagesAndOutputInOrderAndWhatIsTyped() async throws {
        let fake = try await FakeCompanion()
        let typed = Mutex<[Data]>([])
        fake.onStream { _, _, socket in
            await socket.send(Self.open)
            await socket.send(.input(refused: nil))
            await socket.send(output: Data([0x1b, 0x63, 0x24, 0x20]))
            // From a later daemon: skipped, as is text that is no message.
            await socket.send(#"{"type":"title","title":"vim"}"#)
            await socket.send("not json")
            await socket.send(.heartbeat)
            // Two frames typed, echoed as they arrive.
            for _ in 0..<2 {
                guard let bytes = await socket.typed() else { return }
                typed.withLock { $0.append(bytes) }
                await socket.send(output: bytes)
            }
            await socket.send(.refused(kind: .shellInputOff, message: "no"))
            await socket.send(.ended(reason: .exited, exitCode: 0))
            await socket.close(1000)
        }
        let client = paired(fake)
        let link = client.openTerminal(id: "ssh://box/a b?c", history: 300)
        var updates = link.updates.makeAsyncIterator()
        let opening = try await read(&updates) { $0 == .message(.heartbeat) }
        #expect(
            opening == [
                .connecting, .message(Self.open), .message(.input(refused: nil)),
                .output(Data([0x1b, 0x63, 0x24, 0x20])), .message(.heartbeat),
            ])
        // Typed in order, binary, exactly as given.
        link.type(Data("ls".utf8))
        link.type(Data([0x0d]))
        let rest = try await read(&updates) {
            if case .message(.ended) = $0 { return true }
            return false
        }
        #expect(
            rest == [
                .output(Data("ls".utf8)), .output(Data([0x0d])),
                .message(.refused(kind: .shellInputOff, message: "no")),
                .message(.ended(reason: .exited, exitCode: 0)),
            ])
        // The end is final: the updates finish, and it is not opened again.
        #expect(await updates.next() == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(typed.withLock { $0 } == [Data("ls".utf8), Data([0x0d])])
        let state = fake.state.withLock { $0 }
        #expect(state.streamConnections == ["ssh://box/a b?c history=300"])
        #expect(state.sessionsIssued == 1)
    }

    /// The daemon closes with 4401 when the session ends: a new session, a
    /// new stream, and it starts with the screen again.
    @Test func aSessionThatEndsIsOpenedAgainAndTheStreamStartsFromTheScreen() async throws {
        let fake = try await FakeCompanion()
        let typed = Mutex<[String]>([])
        fake.onStream { index, _, socket in
            await socket.send(.screen(columns: 80 + UInt16(index), rows: 24, reason: .open))
            await socket.send(.input(refused: nil))
            await socket.send(output: "screen \(index)")
            if index == 0 {
                fake.endSessions()
                await socket.close(4401)
            } else {
                while let bytes = await socket.typed() {
                    typed.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) }
                    await socket.send(output: bytes)
                }
            }
        }
        let client = paired(fake)
        let link = client.openTerminal(id: "t1", history: 0)
        defer { link.close() }
        var updates = link.updates.makeAsyncIterator()
        let seen = try await read(&updates) { $0 == .output(Data("screen 1".utf8)) }
        #expect(
            seen == [
                .connecting,
                .message(.screen(columns: 80, rows: 24, reason: .open)),
                .message(.input(refused: nil)), .output(Data("screen 0".utf8)),
                // No error is shown for it: straight back, under a new session.
                .connecting,
                .message(.screen(columns: 81, rows: 24, reason: .open)),
                .message(.input(refused: nil)), .output(Data("screen 1".utf8)),
            ])
        #expect(fake.state.withLock { $0.sessionsIssued } == 2)
        #expect(fake.state.withLock { $0.streamConnections } == ["t1 history=-", "t1 history=-"])
        // And the new one is typed into.
        link.type(Data("x".utf8))
        _ = try await read(&updates) { $0 == .output(Data("x".utf8)) }
        #expect(typed.withLock { $0 } == ["x"])
    }

    @Test func aDroppedConnectionIsOpenedAgainWithBackoff() async throws {
        let fake = try await FakeCompanion()
        fake.onStream { index, _, socket in
            await socket.send(Self.open)
            await socket.send(output: "screen \(index)")
            if index < 2 { socket.drop() } else { await socket.hold() }
        }
        let client = paired(fake)
        let link = client.openTerminal(id: "t1", history: 0)
        defer { link.close() }
        var updates = link.updates.makeAsyncIterator()
        let seen = try await read(&updates) { $0 == .output(Data("screen 2".utf8)) }
        let drops = seen.filter {
            if case .dropped = $0 { return true }
            return false
        }
        #expect(drops.count == 2)
        #expect(seen.filter { $0 == .connecting }.count == 3)
        #expect(fake.state.withLock { $0.sessionsIssued } == 1, "the session was still good")
        // What is typed while it is down goes nowhere, and is not kept.
        #expect(fake.state.withLock { $0.streamsOpened } == 3)
    }

    @Test func nothingTypedWhileItIsDownIsSentLater() async throws {
        let fake = try await FakeCompanion()
        let typed = Mutex<[String]>([])
        let gate = AsyncStream<Void>.makeStream()
        fake.onStream { index, _, socket in
            if index == 0 {
                await socket.send(Self.open)
                socket.drop()
                return
            }
            // Held shut until the test has typed into the gap.
            for await _ in gate.stream { break }
            await socket.send(Self.open)
            while let bytes = await socket.typed() {
                typed.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) }
                await socket.send(output: bytes)
            }
        }
        let client = paired(fake)
        let link = client.openTerminal(id: "t1", history: 0)
        defer { link.close() }
        var updates = link.updates.makeAsyncIterator()
        _ = try await read(&updates) {
            if case .dropped = $0 { return true }
            return false
        }
        link.type(Data("lost".utf8))
        _ = try await read(&updates) { $0 == .connecting }
        link.type(Data("also lost".utf8))
        gate.continuation.yield()
        _ = try await read(&updates) { $0 == .message(Self.open) }
        link.type(Data("kept".utf8))
        _ = try await read(&updates) { $0 == .output(Data("kept".utf8)) }
        #expect(typed.withLock { $0 } == ["kept"])
    }

    @Test func aRefusalBeforeTheStreamOpensIsFinalOrTriedAgainByItsStatus() async throws {
        let fake = try await FakeCompanion()
        fake.onStream { _, _, socket in
            await socket.send(Self.open)
            await socket.hold()
        }
        // Busy, then gone for a moment, then there.
        fake.state.withLock { $0.streamRefusals = ["too_busy", "agent_not_running"] }
        let client = paired(fake)
        let link = client.openTerminal(id: "t1", history: 0)
        var updates = link.updates.makeAsyncIterator()
        let seen = try await read(&updates) { $0 == .message(Self.open) }
        #expect(
            seen == [
                .connecting, .refused(status: 503), .connecting, .refused(status: 409),
                .connecting, .message(Self.open),
            ])
        link.close()

        // No such terminal: said once, and never asked again.
        fake.state.withLock { $0.streamRefusals = ["agent_not_found"] }
        let gone = client.openTerminal(id: "nope", history: 0)
        var last: [TerminalUpdate] = []
        for await update in gone.updates { last.append(update) }
        #expect(last == [.connecting, .refused(status: 404)])
        try await Task.sleep(for: .milliseconds(300))
        #expect(
            fake.state.withLock { $0.streamConnections.filter { $0.hasPrefix("nope") } }.count == 1)
    }

    @Test func aRemovedPhoneEndsTheStream() async throws {
        let fake = try await FakeCompanion()
        fake.onStream { _, _, socket in
            await socket.send(Self.open)
            fake.state.withLock { $0.phones.removeAll() }
            fake.endSessions()
            await socket.close(4401)
        }
        let client = paired(fake)
        let link = client.openTerminal(id: "t1", history: 0)
        var seen: [TerminalUpdate] = []
        for await update in link.updates { seen.append(update) }
        guard case .dropped(let error)? = seen.last else {
            Issue.record("expected a final drop, got \(seen)")
            return
        }
        #expect(error.kind == .notPaired)
    }

    @Test func aSilentStreamIsTakenForDeadAndOpenedAgain() async throws {
        let fake = try await FakeCompanion()
        fake.onStream { index, _, socket in
            await socket.send(Self.open)
            await socket.send(output: "screen \(index)")
            // Never a heartbeat.
            await socket.hold()
        }
        let key = SoftwarePhoneKey()
        fake.register(key)
        var configuration = ClientConfiguration.quick()
        configuration.silenceTimeout = 0.3
        let client = CompanionClient(
            fingerprint: fake.fingerprint, endpoints: [fake.endpoint], key: key,
            configuration: configuration)
        let link = client.openTerminal(id: "t1", history: 0)
        defer { link.close() }
        var updates = link.updates.makeAsyncIterator()
        let seen = try await read(&updates) { $0 == .output(Data("screen 1".utf8)) }
        #expect(seen.contains(.dropped(.transport(.timedOut))))
    }

    /// `shellInput` is said only to a session, so the app asks with one.
    @Test func helloSaysHowTheSwitchStandsOnlyToASession() async throws {
        let fake = try await FakeCompanion()
        let client = paired(fake)
        let plain = try await client.fetchHello()
        #expect(plain.shellInput == nil && !TerminalAccess(hello: plain).shellInput)
        #expect(TerminalAccess(hello: plain) == TerminalAccess(stream: true, input: true))
        let off = try await client.fetchHelloWithSession()
        #expect(off.shellInput == false)
        fake.state.withLock { $0.shellInput = true }
        let on = try await client.fetchHelloWithSession()
        #expect(on.shellInput == true && TerminalAccess(hello: on).shellInput)
        #expect(await client.hello == on)
    }

    /// The model on the real client: a screen, typing, the session ending
    /// under it, and the screen again.
    @MainActor @Test func theModelRidesOutASessionEnding() async throws {
        let fake = try await FakeCompanion()
        let typed = Mutex<[String]>([])
        fake.onStream { index, _, socket in
            await socket.send(.screen(columns: 90, rows: 25, reason: .open))
            await socket.send(.input(refused: nil))
            await socket.send(output: "screen \(index)")
            while let bytes = await socket.typed() {
                let text = String(decoding: bytes, as: UTF8.self)
                typed.withLock { $0.append(text) }
                if text == "end" {
                    fake.endSessions()
                    await socket.close(4401)
                    return
                }
                await socket.send(output: bytes)
            }
        }
        let client = paired(fake)
        let model = TerminalStreamModel(
            terminalID: "t1", isAgent: true, access: TerminalAccess(stream: true, input: true)
        ) { client }
        var drawn = ""
        model.onDraw = { draw in
            switch draw {
            case .screen(let size, let fresh):
                drawn += "[\(size.columns)x\(size.rows)\(fresh ? " fresh" : "")]"
            case .output(let bytes): drawn += String(decoding: bytes, as: UTF8.self)
            }
        }
        model.setVisible(true)
        await eventually("live", within: 5) { model.typing == .allowed }
        model.type(Data("a".utf8))
        await eventually("echoed", within: 5) { drawn.hasSuffix("screen 0a") }
        model.type(Data("end".utf8))
        await eventually("again", within: 5) { drawn.hasSuffix("[90x25 fresh]screen 1") }
        await eventually("live again", within: 5) { model.typing == .allowed }
        model.type(Data("b".utf8))
        await eventually("echoed", within: 5) { drawn.hasSuffix("screen 1b") }
        #expect(drawn == "[90x25 fresh]screen 0a[90x25 fresh]screen 1b")
        #expect(typed.withLock { $0 } == ["a", "end", "b"])
        #expect(fake.state.withLock { $0.sessionsIssued } == 2)
        model.setVisible(false)
    }
}
