import Foundation
import Synchronization
import Testing

@testable import TempestKit

/// A Mac that a test scripts: each terminal opened gets a link the test
/// feeds, and what the model types is kept.
final class ScriptedTerminals: TerminalAPI {
    final class Link: TerminalLink {
        let updates: AsyncStream<TerminalUpdate>
        private let feed: AsyncStream<TerminalUpdate>.Continuation
        let typed = Mutex<[Data]>([])
        let closed = Mutex(false)
        /// What to answer each typed frame with, as output: an echo.
        let echoes = Mutex(false)

        init() {
            (updates, feed) = AsyncStream<TerminalUpdate>.makeStream()
        }

        func send(_ update: TerminalUpdate) { feed.yield(update) }
        func send(_ message: StreamMessage) { feed.yield(.message(message)) }
        func finish() { feed.finish() }

        func type(_ bytes: Data) {
            typed.withLock { $0.append(bytes) }
            if echoes.withLock({ $0 }) { feed.yield(.output(bytes)) }
        }

        func close() {
            closed.withLock { $0 = true }
            feed.finish()
        }

        var typedText: [String] {
            typed.withLock { $0.map { String(decoding: $0, as: UTF8.self) } }
        }
    }

    let opened = Mutex<[(id: String, history: Int, link: Link)]>([])

    func openTerminal(id: String, history: Int) -> any TerminalLink {
        let link = Link()
        opened.withLock { $0.append((id, history, link)) }
        return link
    }

    var links: [Link] { opened.withLock { $0.map(\.link) } }
}

/// The terminal screen's model, with no SwiftUI, no emulator and no network.
@MainActor
struct TerminalModelTests {
    static let all = TerminalAccess(stream: true, input: true, shellInput: true)
    static let shellsOff = TerminalAccess(stream: true, input: true, shellInput: false)

    final class Screen {
        var draws: [TerminalStreamModel.Draw] = []
        var text: String {
            draws.map { draw in
                switch draw {
                case .screen(let size, let fresh):
                    "[\(size.columns)x\(size.rows)\(fresh ? " fresh" : "")]"
                case .output(let bytes): String(decoding: bytes, as: UTF8.self)
                }
            }.joined()
        }
    }

    /// A model in front, its link open, drawing into `Screen`.
    func open(
        agent: Bool = false, access: TerminalAccess = all,
        mac: ScriptedTerminals = ScriptedTerminals()
    ) async -> (TerminalStreamModel, ScriptedTerminals.Link, Screen, ScriptedTerminals) {
        var timing = TerminalStreamModel.Timing()
        timing.clientRetry = .milliseconds(10)
        timing.echoTimeout = .milliseconds(200)
        timing.pasteLimit = 1024
        let model = TerminalStreamModel(
            terminalID: "t1", isAgent: agent, access: access, timing: timing
        ) { mac }
        let screen = Screen()
        model.onDraw = { screen.draws.append($0) }
        model.setVisible(true)
        await eventually("opened") { !mac.links.isEmpty }
        return (model, mac.links[0], screen, mac)
    }

    /// The stream's opening: its size, how typing stands, then the repaint.
    func paint(
        _ model: TerminalStreamModel, _ link: ScriptedTerminals.Link, refused: ErrorKind? = nil
    ) async {
        link.send(.connecting)
        link.send(.screen(columns: 100, rows: 30, reason: .open))
        link.send(.input(refused: refused))
        link.send(.output(Data("\u{1b}c$ ".utf8)))
        await eventually("painted") { model.phase == .live && model.typing != .notNow }
    }

    // MARK: Frames

    @Test func textFramesAreMessagesAndUnknownOnesAreIgnored() throws {
        for name in [
            "stream-screen.json", "stream-screen-resized.json", "stream-input.json",
            "stream-input-refused.json", "stream-refused.json", "stream-ended.json",
            "stream-heartbeat.json",
        ] {
            let text = String(decoding: try Contract.data(name), as: UTF8.self)
            #expect(StreamMessage.parse(text) != nil, "\(name)")
        }
        #expect(
            StreamMessage.parse(#"{"type":"screen","columns":100,"rows":30,"reason":"open"}"#)
                == .screen(columns: 100, rows: 30, reason: .open))
        #expect(
            StreamMessage.parse(#"{"type":"input","refused":"shell_input_off"}"#)
                == .input(refused: .shellInputOff))
        #expect(StreamMessage.parse(#"{"type":"input","refused":null}"#) == .input(refused: nil))
        #expect(
            StreamMessage.parse(#"{"type":"ended","reason":"exited","exitCode":3}"#)
                == .ended(reason: .exited, exitCode: 3))
        // A type from a later daemon, a message with no type, and text
        // that is not JSON at all: each is skipped.
        #expect(StreamMessage.parse(#"{"type":"title","title":"vim"}"#) == nil)
        #expect(StreamMessage.parse(#"{"columns":80}"#) == nil)
        #expect(StreamMessage.parse("\u{1b}[2J") == nil)
        #expect(StreamMessage.parse("") == nil)
    }

    @Test func outputIsDrawnAsItCameAndOnlyAfterItsScreen() async {
        let (model, link, screen, _) = await open()
        // Bytes with no screen before them belong to nothing.
        link.send(.connecting)
        link.send(.output(Data("stray".utf8)))
        link.send(.screen(columns: 100, rows: 30, reason: .open))
        // A frame may end anywhere: half an escape sequence, half a character.
        let pieces: [[UInt8]] = [[0x1b, 0x5b], [0x32, 0x4a, 0xe2, 0x9c], [0x94]]
        for piece in pieces { link.send(.output(Data(piece))) }
        await eventually("drawn") { screen.draws.count == 4 }
        #expect(
            screen.draws == [
                .screen(TerminalSize(columns: 100, rows: 30), fresh: true),
                .output(Data(pieces[0])), .output(Data(pieces[1])), .output(Data(pieces[2])),
            ])
        #expect(model.phase == .live && model.hasScreen)
    }

    @Test func drawsWaitForTheEmulator() async {
        let mac = ScriptedTerminals()
        let model = TerminalStreamModel(terminalID: "t1", isAgent: false, access: Self.all) {
            mac
        }
        model.setVisible(true)
        await eventually("opened") { !mac.links.isEmpty }
        mac.links[0].send(.screen(columns: 80, rows: 24, reason: .open))
        mac.links[0].send(.output(Data("one".utf8)))
        await eventually("live") { model.phase == .live }
        try? await Task.sleep(for: .milliseconds(20))
        var draws: [TerminalStreamModel.Draw] = []
        model.onDraw = { draws.append($0) }
        #expect(
            draws == [
                .screen(TerminalSize(columns: 80, rows: 24), fresh: true),
                .output(Data("one".utf8)),
            ])
    }

    // MARK: Size, and screens that replace the screen

    @Test func theSizeIsTheMacsAndFollowsIt() async {
        let (model, link, screen, _) = await open()
        #expect(model.size == nil)
        await paint(model, link)
        #expect(model.size == TerminalSize(columns: 100, rows: 30))
        link.send(.screen(columns: 90, rows: 25, reason: .resized))
        link.send(.output(Data("repaint".utf8)))
        await eventually("resized") { model.size == TerminalSize(columns: 90, rows: 25) }
        await eventually("drawn") { screen.text.hasSuffix("[90x25]repaint") }
        #expect(model.phase == .live && model.flash == nil)
        // A size of nothing keeps the last one.
        link.send(.screen(columns: 0, rows: 0, reason: .resized))
        await eventually("kept") { screen.text.hasSuffix("[90x25]") }
        #expect(model.size == TerminalSize(columns: 90, rows: 25))
    }

    @Test func aResyncReplacesTheScreenAndSaysOutputWasSkipped() async {
        let (model, link, screen, _) = await open()
        await paint(model, link)
        link.send(.output(Data("line 1\r\n".utf8)))
        // The phone fell behind: what was held is gone, and the screen
        // comes again whole, at the same size.
        link.send(.screen(columns: 100, rows: 30, reason: .lagged))
        link.send(.output(Data("\u{1b}cline 900".utf8)))
        await eventually("resynced") { model.flash != nil }
        await eventually("drawn") { screen.text.hasSuffix("line 900") }
        #expect(
            screen.text == "[100x30 fresh]\u{1b}c$ line 1\r\n[100x30]\u{1b}cline 900")
        #expect(model.flash?.text == "Output was skipped to catch up")
        #expect(model.phase == .live)

        // Lost and found again by the daemon: the same, with other words.
        let before = model.flash
        link.send(.screen(columns: 100, rows: 30, reason: .reattached))
        await eventually("reattached") { model.flash != before }
        #expect(model.flash?.text == "The Mac found the terminal again")

        // A reason from a later daemon still resizes and repaints.
        link.send(.screen(columns: 70, rows: 20, reason: .unknown("zoomed")))
        await eventually("resized") { model.size == TerminalSize(columns: 70, rows: 20) }
        #expect(screen.draws.last == .screen(TerminalSize(columns: 70, rows: 20), fresh: false))
    }

    @Test func aNewConnectionStartsFromTheScreenAndIsNotTypedIntoBeforeIt() async {
        let (model, link, screen, _) = await open()
        await paint(model, link)
        model.type(Data("a".utf8))
        // The socket dropped; the client opens it again.
        link.send(.dropped(.transport(.networkConnectionLost)))
        await eventually("interrupted") {
            if case .interrupted = model.phase { return true }
            return false
        }
        #expect(model.typing == .notNow && model.hasScreen)
        model.type(Data("b".utf8))
        link.send(.connecting)
        link.send(.output(Data("stray".utf8)))
        model.type(Data("c".utf8))
        link.send(.screen(columns: 100, rows: 30, reason: .open))
        await eventually("live") { model.phase == .live }
        // Live, but the stream has not said how typing stands.
        model.type(Data("d".utf8))
        link.send(.input(refused: nil))
        // It has, but the screen shown is still the one from before: no
        // key until the repaint has begun to arrive.
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.typing == .notNow)
        model.type(Data("d".utf8))
        link.send(.output(Data("\u{1b}c% ".utf8)))
        await eventually("typing") { model.typing == .allowed }
        model.type(Data("e".utf8))
        #expect(link.typedText == ["a", "e"], "nothing typed blind, nothing sent again")
        #expect(screen.text == "[100x30 fresh]\u{1b}c$ [100x30 fresh]\u{1b}c% ")
    }

    // MARK: The end, and refusals

    @Test func theEndOfTheStreamIsSaidAndFinal() async {
        let (model, link, _, mac) = await open()
        await paint(model, link)
        link.send(.ended(reason: .exited, exitCode: 3))
        link.finish()
        await eventually("ended") { model.phase == .ended(.exited(code: 3)) }
        #expect(model.typing == .notNow && model.hasScreen)
        model.type(Data("x".utf8))
        try? await Task.sleep(for: .milliseconds(40))
        #expect(link.typedText.isEmpty && mac.links.count == 1, "not opened again by itself")

        // The user asks: opened again.
        model.reopen()
        await eventually("reopened") { mac.links.count == 2 }
        #expect(model.phase == .connecting)
        mac.links[1].send(.ended(reason: .unknown("evicted"), exitCode: nil))
        mac.links[1].finish()
        await eventually("ended") { model.phase == .ended(.unavailable) }
    }

    @Test func aRefusedStreamSaysWhyAndOnlySomeAreFinal() async {
        let (model, link, _, mac) = await open()
        link.send(.connecting)
        link.send(.refused(status: 503))
        await eventually("busy") {
            if case .interrupted(let why) = model.phase { return why.contains("just now") }
            return false
        }
        #expect(!model.hasScreen)
        link.send(.refused(status: 409))
        await eventually("ended or replaced") {
            if case .interrupted(let why) = model.phase { return why.contains("ended") }
            return false
        }
        link.send(.refused(status: 404))
        link.finish()
        await eventually("gone") { model.phase == .ended(.gone) }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.links.count == 1)
    }

    @Test func aRemovedPhoneEndsIt() async {
        let (model, link, _, _) = await open()
        await paint(model, link)
        link.send(.dropped(refused("not_paired")))
        link.finish()
        await eventually("ended") {
            if case .ended(.refused(let why)) = model.phase { return why.contains("pair again") }
            return false
        }
    }

    @Test(arguments: [
        ("shell_input_off", false, "Typing into shells is off"),
        ("shell_input_off", true, "Not typed: it could reach a shell"),
        ("multiline_unsafe", true, "Too many lines at once"),
        ("agent_not_running", false, "The program has ended"),
        ("agent_changed", true, "Another terminal took this one's place"),
        ("herdr_core_unavailable", false, "The terminal isn't attached just now"),
        ("host_unreachable", false, "The Mac can't reach this terminal's machine"),
        ("too_busy", false, "The Mac is busy"),
        ("internal", false, "The Mac didn't type that"),
        ("solar_flare", true, "The Mac didn't type that"),
    ])
    func whatTheDaemonRefusesIsSaidPlainly(kind: String, agent: Bool, title: String) async {
        let (model, link, _, _) = await open(agent: agent)
        await paint(model, link)
        link.send(.refused(kind: ErrorKind(rawValue: kind), message: "the daemon's words"))
        await eventually("noticed") { model.notice != nil }
        let notice = model.notice
        #expect(notice?.title == title)
        #expect(notice?.kind == ErrorKind(rawValue: kind).handledAs)
        if kind == "shell_input_off" && !agent {
            #expect(notice?.detail.contains("Settings → Phone") == true)
            #expect(notice?.detail.contains("can't be turned on from the phone") == true)
        }
        if kind == "solar_flare" || (kind == "shell_input_off" && agent) {
            #expect(notice?.detail.contains("the daemon's words") == true)
        }
        // It stays until dismissed, or until typing stands otherwise.
        model.dismissNotice()
        #expect(model.notice == nil)
        link.send(.refused(kind: ErrorKind(rawValue: kind), message: ""))
        await eventually("noticed again") { model.notice != nil }
        link.send(.input(refused: .agentNotRunning))
        await eventually("overtaken") { model.notice == nil }
    }

    // MARK: Gating

    @Test func session7sDaemonOffersNoLiveTerminals() async throws {
        let hello = try JSONDecoder().decode(Hello.self, from: try Session7.data("hello.json"))
        #expect(!hello.supports(.terminalStream) && !hello.supports(.terminalInput))
        #expect(hello.shellInput == nil)
        let terminals = TerminalAccess(hello: hello)
        #expect(terminals == .none)
        let agents = AgentAccess(hello: hello)
        #expect(agents == AgentAccess(read: true, input: true, seen: true))

        // Its lists: shells keep their placeholder, agents session 7's screen.
        var state = LiveState()
        state.agents = try JSONDecoder().decode(
            AgentList.self, from: try Session7.data("agents.json")
        ).agents
        state.terminals = try JSONDecoder().decode(
            TerminalList.self, from: try Session7.data("terminals.json")
        ).terminals
        state.worktrees = try JSONDecoder().decode(
            WorktreeList.self, from: try Session7.data("worktrees.json")
        ).worktrees
        let list = AgentListModel(state, hello: hello)
        #expect(list.allItems.contains { $0.isAgent } && list.allItems.contains { !$0.isAgent })
        for item in list.allItems {
            #expect(
                agents.destination(for: item, terminals: terminals)
                    == (item.isAgent ? .agent : .placeholder))
        }

        // And a model for one of its shells opens nothing and types nothing.
        let mac = ScriptedTerminals()
        let model = TerminalStreamModel(terminalID: "s", isAgent: false, access: terminals) {
            mac
        }
        model.setVisible(true)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.links.isEmpty && model.typing == .notOffered)

        // The same lists from a Mac that has them: shells open live.
        let now = TerminalAccess(
            hello: try JSONDecoder().decode(Hello.self, from: try Contract.data("hello.json")))
        #expect(now == TerminalAccess(stream: true, input: true, shellInput: false))
        for item in list.allItems {
            #expect(
                agents.destination(for: item, terminals: now)
                    == (item.isAgent ? .agent : .terminal))
        }
        // A Mac that streams but cannot be read shows an agent live too.
        let agent = try #require(list.allItems.first { $0.isAgent })
        #expect(AgentAccess.none.destination(for: agent, terminals: now) == .terminal)
        // Once the features are known, the stream opens.
        model.access = now
        await eventually("opened") { mac.links.count == 1 }
    }

    @Test func aFeatureNeedsTheOneItBuildsOn() {
        #expect(TerminalAccess(stream: false, input: true, shellInput: true) == .none)
        #expect(!TerminalAccess(stream: true, input: false, shellInput: true).shellInput)
        var hello = Hello(
            name: "tempest-companion", version: "", apiVersions: ["v1"],
            features: ["terminal-stream"], shellInput: true)
        #expect(TerminalAccess(hello: hello) == TerminalAccess(stream: true, input: false))
        hello.features.append("terminal-input")
        #expect(TerminalAccess(hello: hello).shellInput)
        #expect(TerminalAccess(hello: nil) == .none)
    }

    @Test func aStreamThatOnlyWatchesOffersNoKeyboard() async {
        let (model, link, _, _) = await open(
            access: TerminalAccess(stream: true, input: false, shellInput: true))
        await paint(model, link)
        #expect(model.typing == .notOffered && !model.typing.takesKeys)
        model.type(Data("x".utf8))
        model.press(.esc)
        model.paste("ls", bracketed: false)
        model.toggleCtrl()
        #expect(link.typedText.isEmpty && !model.ctrl && model.pendingPaste == nil)
    }

    @Test func aShellIsWatchOnlyUnlessHelloAndTheStreamBothAllowIt() async {
        // `hello` says off: watch-only from the start, whatever comes.
        let (model, link, _, _) = await open(access: Self.shellsOff)
        #expect(model.typing == .shellsOff)
        await paint(model, link, refused: .shellInputOff)
        #expect(model.typing == .shellsOff && !model.helloIsStale)
        model.type(Data("rm -rf /\r".utf8))
        #expect(link.typedText.isEmpty)

        // Turned on at the Mac: the stream says so first, and `hello` is
        // asked again before a key is offered.
        link.send(.input(refused: nil))
        await eventually("stale") { model.helloIsStale }
        #expect(model.typing == .shellsOff)
        model.type(Data("x".utf8))
        #expect(link.typedText.isEmpty)
        model.access = Self.all
        #expect(model.typing == .allowed && !model.helloIsStale)
        model.type(Data("ls\r".utf8))
        #expect(link.typedText == ["ls\r"])

        // Turned off again: the stream says so within half a second.
        link.send(.input(refused: .shellInputOff))
        await eventually("off") { model.typing == .shellsOff }
        #expect(model.helloIsStale)
        model.type(Data("x".utf8))
        #expect(link.typedText == ["ls\r"])
        model.access = Self.shellsOff
        #expect(!model.helloIsStale)

        // Its program ended: another reason, not the switch.
        link.send(.input(refused: .agentNotRunning))
        await eventually("ended") { model.typing == .shellsOff }
    }

    @Test func anAgentNeedsNoSwitchAndKeepsItsKeysInShellMode() async {
        let (model, link, _, _) = await open(agent: true, access: Self.shellsOff)
        #expect(model.typing == .notNow)
        await paint(model, link)
        #expect(model.typing == .allowed && !model.helloIsStale)
        model.type(Data("hello".utf8))
        // Its prompt went into shell mode: Esc and Backspace still leave it,
        // and the daemon judges each key.
        link.send(.input(refused: .shellInputOff))
        await eventually("shell mode") { model.typing == .leavingShellMode }
        #expect(model.typing.takesKeys)
        model.press(.esc)
        link.send(.input(refused: .unknown("on_fire")))
        await eventually("refused") { model.typing == .refused(.unknown("on_fire")) }
        model.type(Data("x".utf8))
        link.send(.input(refused: .agentNotRunning))
        await eventually("ended") { model.typing == .refused(.agentNotRunning) }
        #expect(link.typedText == ["hello", "\u{1b}"])
    }

    // MARK: Keys

    @Test func ctrlHoldsForOneKey() async {
        let (model, link, _, _) = await open()
        await paint(model, link)
        model.toggleCtrl()
        #expect(model.ctrl)
        model.type(Data("c".utf8))
        #expect(!model.ctrl)
        model.type(Data("c".utf8))
        // Pressed twice, it is let go.
        model.toggleCtrl()
        model.toggleCtrl()
        #expect(!model.ctrl)
        model.type(Data("d".utf8))
        // It applies to a key of the bar, and to a word typed at once not at all.
        model.toggleCtrl()
        model.press(.left)
        model.toggleCtrl()
        model.type(Data("word".utf8))
        #expect(!model.ctrl)
        #expect(
            link.typed.withLock { $0 } == [
                Data([0x03]), Data("c".utf8), Data("d".utf8), Data("\u{1b}[1;5D".utf8),
                Data("word".utf8),
            ])
        // A dropped connection lets go of it: the next one starts clean.
        model.toggleCtrl()
        link.send(.dropped(.transport(.networkConnectionLost)))
        await eventually("interrupted") { model.typing == .notNow }
        #expect(!model.ctrl)
        await paint(model, link)
        model.type(Data("c".utf8))
        #expect(link.typed.withLock { $0.last } == Data("c".utf8))
        // So does another program taking the terminal, and leaving the screen.
        model.toggleCtrl()
        link.send(.screen(columns: 100, rows: 30, reason: .reattached))
        await eventually("reattached") { model.flash != nil }
        #expect(!model.ctrl)
        link.send(.output(Data("$ ".utf8)))
        await eventually("typing") { model.typing == .allowed }
        model.toggleCtrl()
        model.setVisible(false)
        #expect(!model.ctrl)
    }

    @Test func ctrlMakesControlCharacters() {
        func ctrl(_ text: String) -> [UInt8] { [UInt8](TerminalInput.withControl(Data(text.utf8))) }
        #expect(ctrl("c") == [0x03] && ctrl("C") == [0x03])
        #expect(ctrl("a") == [0x01] && ctrl("z") == [0x1a] && ctrl("d") == [0x04])
        #expect(ctrl("[") == [0x1b] && ctrl("\\") == [0x1c] && ctrl("]") == [0x1d])
        #expect(ctrl("@") == [0x00] && ctrl(" ") == [0x00] && ctrl("_") == [0x1f])
        #expect(ctrl("?") == [0x7f] && ctrl("/") == [0x1f])
        #expect(ctrl("1") == [0x31] && ctrl("é") == [UInt8]("é".utf8))
        #expect(ctrl("\u{1b}[A") == [UInt8]("\u{1b}[1;5A".utf8))
        #expect(ctrl("\u{1b}OD") == [UInt8]("\u{1b}[1;5D".utf8))
        #expect(ctrl("\u{1b}[3~") == [UInt8]("\u{1b}[3~".utf8))
        #expect(ctrl("") == [])
    }

    @Test func theBarsKeysAreWhatATerminalSends() {
        func bytes(_ key: TerminalKey, app: Bool = false) -> String {
            String(decoding: key.bytes(applicationCursor: app), as: UTF8.self)
        }
        #expect(bytes(.esc) == "\u{1b}" && bytes(.tab) == "\t")
        #expect(bytes(.delete) == "\u{1b}[3~" && bytes(.delete, app: true) == "\u{1b}[3~")
        #expect(bytes(.up) == "\u{1b}[A" && bytes(.down) == "\u{1b}[B")
        #expect(bytes(.right) == "\u{1b}[C" && bytes(.left) == "\u{1b}[D")
        #expect(bytes(.up, app: true) == "\u{1b}OA" && bytes(.left, app: true) == "\u{1b}OD")
        #expect(bytes(.character("|")) == "|" && bytes(.character("~")) == "~")
    }

    // MARK: Paste

    @Test func oneLineIsPastedAtOnceAndSeveralAsk() async {
        let (model, link, _, _) = await open()
        await paint(model, link)
        model.paste("git status", bracketed: false)
        #expect(model.pendingPaste == nil && link.typedText == ["git status"])

        // Several lines wait for the user's word.
        model.paste("make\nmake test\n", bracketed: false)
        #expect(link.typedText.count == 1)
        #expect(model.pendingPaste?.lines == 2 && model.pendingPaste?.text == "make\nmake test\n")
        model.cancelPaste()
        #expect(model.pendingPaste == nil && link.typedText.count == 1)
        model.paste("make\r\nmake test", bracketed: false)
        #expect(model.pendingPaste?.lines == 2)
        model.confirmPaste()
        #expect(model.pendingPaste == nil)
        #expect(link.typedText == ["git status", "make\rmake test"])
        model.confirmPaste()
        #expect(link.typedText.count == 2, "confirmed once, pasted once")

        // One line that ends in a line break would run: it asks too.
        model.paste("rm -rf build\n", bracketed: false)
        #expect(model.pendingPaste?.lines == 1)
        model.cancelPaste()

        // A program that asked for bracketed paste gets the markers, and
        // what is pasted cannot end the paste early.
        model.paste("a\u{1b}[201~b", bracketed: true)
        #expect(link.typedText.last == "\u{1b}[200~ab\u{1b}[201~")
        // Not even by an end marker hidden inside another.
        model.paste("a\u{1b}[20\u{1b}[201~1~b\u{1b}[2\u{1b}[\u{1b}[201~201~01~c", bracketed: true)
        #expect(link.typedText.last == "\u{1b}[200~abc\u{1b}[201~")
        model.paste("x\ny", bracketed: true)
        model.confirmPaste()
        #expect(link.typedText.last == "\u{1b}[200~x\ry\u{1b}[201~")

        // Ctrl does not apply to a paste, and is let go by it.
        model.toggleCtrl()
        model.paste("c", bracketed: false)
        #expect(link.typedText.last == "c" && !model.ctrl)

        // Too much is refused whole.
        let count = link.typedText.count
        model.paste(String(repeating: "a", count: 2000), bracketed: false)
        #expect(link.typedText.count == count && model.notice?.title == "Too much to paste")

        // A paste left waiting goes with the connection: confirmed after
        // the next one is live, it is not typed into that.
        model.paste("a\nb", bracketed: false)
        link.send(.dropped(.transport(.networkConnectionLost)))
        await eventually("interrupted") { model.typing == .notNow }
        #expect(model.pendingPaste == nil)
        await paint(model, link)
        model.confirmPaste()
        #expect(link.typedText.count == count)
        // Nor into another program that took the terminal's place.
        model.paste("a\nb", bracketed: false)
        #expect(model.pendingPaste != nil)
        link.send(.screen(columns: 100, rows: 30, reason: .reattached))
        await eventually("reattached") { model.flash != nil }
        #expect(model.pendingPaste == nil)
        // A resize or a resync is the same program: the paste still waits.
        link.send(.output(Data("$ ".utf8)))
        await eventually("typing") { model.typing == .allowed }
        model.paste("a\nb", bracketed: false)
        link.send(.screen(columns: 90, rows: 30, reason: .resized))
        await eventually("resized") { model.size?.columns == 90 }
        #expect(model.pendingPaste != nil && model.typing == .allowed)
        model.confirmPaste()
        #expect(link.typedText.count == count + 1)
    }

    @Test func linesAreCountedAsTheUserWouldCountThem() {
        #expect(TerminalInput.lineCount("one") == 1 && !TerminalInput.hasLineBreak("one"))
        #expect(TerminalInput.lineCount("one\n") == 1 && TerminalInput.hasLineBreak("one\n"))
        #expect(TerminalInput.lineCount("one\ntwo") == 2)
        #expect(TerminalInput.lineCount("one\r\ntwo\r\n") == 2)
        #expect(TerminalInput.lineCount("one\rtwo\n\nfour") == 4)
        #expect(TerminalInput.lineCount("") == 1)
    }

    @Test func whatIsTypedGoesInFramesTheDaemonTakes() async {
        #expect(TerminalInput.frames(Data()) == [])
        #expect(TerminalInput.frames(Data("abc".utf8)) == [Data("abc".utf8)])
        // Never more than the limit, never half a character.
        let text = String(repeating: "é✔a", count: 7)
        let frames = TerminalInput.frames(Data(text.utf8), limit: 8)
        #expect(frames.allSatisfy { $0.count <= 8 && String(data: $0, encoding: .utf8) != nil })
        #expect(frames.reduce(Data(), +) == Data(text.utf8))
        #expect(CompanionAPI.maxTypedFrame == 16 * 1024)

        var timing = TerminalStreamModel.Timing()
        timing.clientRetry = .milliseconds(10)
        let mac = ScriptedTerminals()
        let model = TerminalStreamModel(
            terminalID: "t1", isAgent: false, access: Self.all, timing: timing
        ) { mac }
        model.setVisible(true)
        await eventually("opened") { !mac.links.isEmpty }
        await paint(model, mac.links[0])
        model.type(Data(repeating: 0x61, count: 40_000))
        #expect(mac.links[0].typed.withLock { $0.map(\.count) } == [16384, 16384, 7232])
        // A paste is one frame or nothing: the Mac judges each frame by
        // itself, and could refuse the first and type the rest.
        model.paste(String(repeating: "a", count: 16_384 - 12), bracketed: true)
        #expect(mac.links[0].typed.withLock { $0.last?.count } == 16_384)
        model.paste(String(repeating: "a", count: 16_384), bracketed: false)
        #expect(mac.links[0].typed.withLock { $0.last?.count } == 16_384)
        #expect(mac.links[0].typed.withLock { $0.count } == 5 && model.notice == nil)
        model.paste(String(repeating: "a", count: 16_384 - 11), bracketed: true)
        #expect(model.notice?.title == "Too much to paste")
        model.dismissNotice()
        // Measured as it is sent: end markers stay in a plain paste.
        let marked =
            String(repeating: "\u{1b}[201~", count: 3) + String(repeating: "a", count: 16_370)
        model.paste(marked, bracketed: false)
        #expect(mac.links[0].typed.withLock { $0.count } == 5)
        #expect(model.notice?.title == "Too much to paste")
        // The smallest frame still holds any one character.
        #expect(
            TerminalInput.frames(Data("a✔😀b".utf8), limit: 4).map {
                String(decoding: $0, as: UTF8.self)
            } == ["a✔", "😀", "b"])
    }

    // MARK: In front or not

    @Test func theStreamIsOpenOnlyWhileTheTerminalIsInFront() async {
        let (model, link, screen, mac) = await open()
        #expect(mac.opened.withLock { $0.map(\.id) } == ["t1"])
        #expect(mac.opened.withLock { $0.map(\.history) } == [300])
        await paint(model, link)
        model.setForeground(false)
        #expect(link.closed.withLock { $0 } && model.phase == .connecting && model.hasScreen)
        model.type(Data("x".utf8))
        #expect(link.typedText.isEmpty)
        model.setForeground(true)
        await eventually("opened again") { mac.links.count == 2 }
        await paint(model, mac.links[1])
        #expect(screen.text.hasSuffix("[100x30 fresh]\u{1b}c$ "))
        model.setVisible(false)
        #expect(mac.links[1].closed.withLock { $0 })
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.links.count == 2)
    }

    @Test func itWaitsForTheMacsClient() async {
        let mac = ScriptedTerminals()
        let ready = Mutex(false)
        var timing = TerminalStreamModel.Timing()
        timing.clientRetry = .milliseconds(10)
        let model = TerminalStreamModel(
            terminalID: "t1", isAgent: true, access: Self.all, timing: timing
        ) { ready.withLock { $0 } ? mac : nil }
        model.setVisible(true)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(mac.links.isEmpty && model.phase == .connecting)
        ready.withLock { $0 = true }
        await eventually("opened") { mac.links.count == 1 }
        // The client was put away without a word: the current one is asked.
        mac.links[0].finish()
        await eventually("opened again") { mac.links.count == 2 }
    }

    // MARK: Measuring

    @Test func aKeyIsTimedToItsEcho() async {
        let (model, link, _, _) = await open()
        #expect(await model.measureEcho(count: 4, gap: .milliseconds(1)) == nil, "not live yet")
        await paint(model, link)
        link.echoes.withLock { $0 = true }
        let summary = await model.measureEcho(count: 6, gap: .milliseconds(1))
        #expect(summary?.count == 6 && summary?.missed == 0)
        #expect((summary?.median ?? -1) >= 0 && (summary?.p95 ?? 0) >= (summary?.median ?? 1))
        // `x`, then Backspace to take it away: the line is left as it was.
        #expect(
            link.typed.withLock { $0.map { [UInt8]($0) } } == [
                [0x78], [0x7f], [0x78], [0x7f], [0x78], [0x7f],
            ])
        #expect(summary?.description.hasPrefix("key to echo, 6 keys: median ") == true)

        // No echo is counted as missed, not as a time.
        link.echoes.withLock { $0 = false }
        let silent = await model.measureEcho(count: 2, gap: .milliseconds(1))
        #expect(silent?.count == 0 && silent?.missed == 2)
    }

    @Test func percentilesAreNearestRank() {
        typealias Summary = TerminalStreamModel.EchoSummary
        let hundred = Summary(samples: (1...100).map(Double.init).shuffled(), missed: 0)
        #expect(hundred.median == 50 && hundred.p95 == 95 && hundred.slowest == 100)
        let few = Summary(samples: [9, 1, 5], missed: 1)
        #expect(few.median == 5 && few.p95 == 9)
        #expect(few.description.hasSuffix("1 with no echo"))
        #expect(Summary(samples: [], missed: 0).median == 0)
    }
}

/// What a daemon of session 7 answered (tempest3 `16aa217`, Tempest 0.52
/// before live terminals), kept to test the app against a daemon that
/// offers no `terminal-stream`.
enum Session7 {
    static func data(_ name: String) throws -> Data {
        try Data(
            contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "Resources/session7-daemon/\(name)"))
    }
}
