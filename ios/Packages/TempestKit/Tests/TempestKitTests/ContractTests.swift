import CryptoKit
import Foundation
import Testing

@testable import TempestKit

/// Level 1 (CLAUDE.md rule 6): the vendored contract, with no network.
enum Contract {
    static let folder = URL(filePath: #filePath)
        .deletingLastPathComponent()  // TempestKitTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // TempestKit
        .appending(path: "Contract")

    static var fixtures: [URL] {
        let names =
            (try? FileManager.default.contentsOfDirectory(
                at: folder.appending(path: "fixtures"), includingPropertiesForKeys: nil)) ?? []
        return names.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appending(path: "fixtures").appending(path: name))
    }
}

/// `vector-pair.json` and `vector-auth.json`.
struct Vector: Decodable {
    var fingerprint: String
    var code: String?
    var publicKey: String
    var phoneId: String
    var checkDigits: String?
    var challenge: String?
    var message: String
    var signature: String
}

struct ContractTests {
    /// Decodes `data` as the type its file name says, checking that what
    /// it holds is known to this build (no `unknown` cases): these are the
    /// daemon's own recordings.
    static func decode(_ name: String, _ data: Data) throws {
        let decoder = JSONDecoder()
        switch name {
        case "agents.json":
            let list = try decoder.decode(AgentList.self, from: data)
            #expect(!list.agents.isEmpty)
            for agent in list.agents { expectKnown(agent) }
        case "worktrees.json":
            let list = try decoder.decode(WorktreeList.self, from: data)
            list.worktrees.forEach(expectKnown)
        case "terminals.json":
            let list = try decoder.decode(TerminalList.self, from: data)
            #expect(!list.terminals.isEmpty)
            list.terminals.forEach(expectKnown)
        case "hello.json":
            let hello = try decoder.decode(Hello.self, from: data)
            #expect(hello.servesThisAPI)
            #expect(hello.supports(.events))
            #expect(hello.supports(.terminals))
            #expect(hello.supports(.read) && hello.supports(.input) && hello.supports(.seen))
            #expect(hello.supports(.terminalStream) && hello.supports(.terminalInput))
            #expect(hello.supports(.launch) && hello.supports(.createWorktree))
            #expect(hello.shellInput == false, "recorded with a session, and the switch off")
        case "pair-request.json": _ = try decoder.decode(PairRequest.self, from: data)
        case "pair-reply.json": _ = try decoder.decode(PairReply.self, from: data)
        case "auth-challenge.json": _ = try decoder.decode(ChallengeReply.self, from: data)
        case "auth-session.json": _ = try decoder.decode(SessionReply.self, from: data)
        case "auth-session-request.json": _ = try decoder.decode(SessionRequest.self, from: data)
        case "pairing-code.json":
            _ = try decoder.decode(PairingCode.self, from: data)
            #expect(PairingCode(scanned: String(decoding: data, as: UTF8.self)) != nil)
        case _ where name.hasPrefix("agent-screen"):
            let screen = try decoder.decode(AgentScreen.self, from: data)
            #expect(isKnown(screen.status), "\(screen.status)")
            #expect(screen.unchanged == (screen.text == nil))
            #expect(screen.refusal == nil)
            expectKnown(screen.colors, of: screen.text)
        case "agent-history.json":
            let history = try decoder.decode(AgentHistory.self, from: data)
            #expect(!history.text.isEmpty)
            expectKnown(history.colors, of: history.text)
        case "launch-options.json":
            let options = try decoder.decode(LaunchOptions.self, from: data)
            #expect(!options.repositories.isEmpty)
            #expect(options.agents.map(\.refused) == [nil, .bypassRefused])
            #expect(options.agents.first?.models.isEmpty == false)
        case "launch-request.json": _ = try decoder.decode(LaunchRequest.self, from: data)
        case "create-worktree-request.json":
            _ = try decoder.decode(CreateWorktreeRequest.self, from: data)
        case _ where name.hasPrefix("start-reply"):
            let reply = try decoder.decode(StartReply.self, from: data)
            if case .unknown(let raw) = reply.state { Issue.record("\(name): state \(raw)") }
            if case .unknown(let raw) = reply.agentError?.kind {
                Issue.record("\(name): kind \(raw)")
            }
            reply.worktree.map(expectKnown)
            reply.agent.map(expectKnown)
        case "send-request.json": _ = try decoder.decode(SendRequest.self, from: data)
        case "keys-request.json":
            let request = try decoder.decode(KeyRequest.self, from: data)
            #expect(Key.all.contains(request.key))
        case "interrupt-request.json": _ = try decoder.decode(InterruptRequest.self, from: data)
        case "seen-request.json": _ = try decoder.decode(SeenRequest.self, from: data)
        case "seen-reply.json": _ = try decoder.decode(SeenReply.self, from: data)
        case _ where name.hasPrefix("input-reply"):
            _ = try decoder.decode(InputReply.self, from: data)
        case _ where name.hasPrefix("stream-"):
            switch try decoder.decode(StreamMessage.self, from: data) {
            case .unknown(let type): Issue.record("\(name): unknown stream message \(type)")
            case .screen(let columns, let rows, let reason):
                #expect(columns > 0 && rows > 0)
                if case .unknown(let raw) = reason { Issue.record("\(name): reason \(raw)") }
            case .input(let refused):
                if case .unknown(let raw) = refused { Issue.record("\(name): kind \(raw)") }
                #expect((refused == nil) == (name == "stream-input.json"))
            case .refused(let kind, let message):
                if case .unknown(let raw) = kind { Issue.record("\(name): kind \(raw)") }
                #expect(!message.isEmpty)
            case .ended(let reason, _):
                if case .unknown(let raw) = reason { Issue.record("\(name): reason \(raw)") }
            case .heartbeat: break
            }
        case _ where name.hasPrefix("vector-"):
            _ = try decoder.decode(Vector.self, from: data)
        case _ where name.hasPrefix("error-"):
            let reply = try decoder.decode(ErrorReply.self, from: data)
            if case .unknown(let raw) = reply.error.kind {
                Issue.record("\(name): unknown error kind \(raw)")
            }
        case _ where name.hasPrefix("event-"):
            let event = try decoder.decode(Event.self, from: data)
            switch event {
            case .unknown(let type, _): Issue.record("\(name): unknown event type \(type)")
            case .agent(_, let agent): expectKnown(agent)
            case .terminal(_, let terminal): expectKnown(terminal)
            case .snapshot(_, _, let worktrees, let agents, let terminals):
                agents.forEach(expectKnown)
                worktrees.forEach(expectKnown)
                terminals.forEach(expectKnown)
            case .worktrees(_, let worktrees):
                worktrees.forEach(expectKnown)
            case .agentRemoved, .terminalRemoved, .heartbeat: break
            }
        default:
            Issue.record("\(name): no type for this fixture. Add it to ContractTests.decode.")
        }
    }

    static func isKnown(_ status: AgentStatus?) -> Bool {
        if case .unknown = status { return false }
        return true
    }

    static func isKnown(_ placement: Placement?) -> Bool {
        if case .unknown = placement { return false }
        return true
    }

    /// A 0.37 daemon's agent: known values, and the 0.37 fields present.
    static func expectKnown(_ agent: Agent) {
        #expect(isKnown(agent.status), "\(agent.status)")
        if case .unknown(let kind) = agent.kind { Issue.record("unknown agent kind \(kind)") }
        #expect(isKnown(agent.placement), "\(String(describing: agent.placement))")
        #expect(agent.reportsStatus != nil, "reportsStatus is sent from 0.37")
        #expect(agent.turn != nil, "turn is sent from 0.45")
    }

    static func expectKnown(_ terminal: Terminal) {
        #expect(isKnown(terminal.status), "\(terminal.status)")
        #expect(isKnown(terminal.placement), "\(String(describing: terminal.placement))")
    }

    static func expectKnown(_ worktree: Worktree) {
        #expect(isKnown(worktree.status) && isKnown(worktree.dot))
        #expect(worktree.hasDot, "dot is sent from 0.37")
        #expect(worktree.dot != .exited, "dot is never exited")
    }

    /// Colours that go with their text, all of a kind this build knows.
    static func expectKnown(_ colors: TextColors?, of text: String?) {
        guard let text else {
            #expect(colors == nil)
            return
        }
        guard let colors else {
            Issue.record("colors are sent from 0.63")
            return
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(colors.lines.count == lines.count)
        for style in colors.styles {
            #expect(style.foreground != .unknown && style.background != .unknown)
            #expect(style != TextStyle(), "a style that changes nothing")
        }
        for (line, runs) in zip(lines, colors.lines) {
            for run in runs {
                #expect(colors.styles.indices.contains(run.style))
                #expect(run.length > 0 && run.start + run.length <= line.utf16.count)
            }
        }
    }

    @Test func thereAreFixtures() {
        #expect(Contract.fixtures.count >= 66)
    }

    @Test(arguments: Contract.fixtures)
    func everyFixtureDecodes(_ file: URL) throws {
        try Self.decode(file.lastPathComponent, try Data(contentsOf: file))
    }

    /// Every type the schema defines has a Swift type here. A new
    /// definition after an update fails this until it gets one.
    @Test func everySchemaDefinitionHasAType() throws {
        let schema = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: Contract.folder.appending(path: "v1.json")))
        let defs = ((schema as? [String: Any])?["$defs"] as? [String: Any]) ?? [:]
        let modelled: Set<String> = [
            "Hello", "WorktreeList", "Worktree", "AgentStatus", "AgentList", "Agent",
            "AgentKind", "Event", "ErrorReply", "ApiError", "PairingCode", "PairRequest",
            "PairReply", "ChallengeReply", "SessionRequest", "SessionReply", "Placement",
            "TerminalList", "Terminal", "AgentScreen", "AgentHistory", "SendRequest",
            "KeyRequest", "Key", "InterruptRequest", "InputReply", "SeenRequest", "SeenReply",
            "StreamMessage", "ScreenReason", "EndReason", "TextColors", "StyleRun", "TextStyle",
            "TextColor", "LaunchOptions", "Repository", "AgentOption", "ModelOption", "AgentStart",
            "StartMode", "LaunchRequest", "BranchChoice", "CreateWorktreeRequest", "StartReply",
            "StartState",
        ]
        #expect(Set(defs.keys) == modelled)
    }

    /// The keys the app can press are exactly the schema's.
    @Test func theKeysAreTheSchemas() throws {
        let schema = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: Contract.folder.appending(path: "v1.json")))
        let defs = ((schema as? [String: Any])?["$defs"] as? [String: Any]) ?? [:]
        let keys = ((defs["Key"] as? [String: Any])?["enum"] as? [String]) ?? []
        #expect(Key.all.map(\.rawValue) == keys)
        let kinds = ((defs["AgentKind"] as? [String: Any])?["enum"] as? [String]) ?? []
        for kind in kinds {
            if case .unknown = AgentKind(rawValue: kind) { Issue.record("unknown kind \(kind)") }
        }
    }

    /// The requests the app makes are the ones the daemon recorded.
    @Test func requestsEncodeAsRecorded() throws {
        func same(_ value: some Encodable, _ name: String) throws {
            let ours = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(value))
            let theirs = try JSONSerialization.jsonObject(with: try Contract.data(name))
            #expect(
                ours as? NSDictionary == withoutNulls(theirs) as? NSDictionary, "\(name)")
        }
        /// The app leaves out what the daemon records as null.
        func withoutNulls(_ value: Any) -> Any {
            guard let object = value as? [String: Any] else { return value }
            return object.filter { !($0.value is NSNull) }.mapValues(withoutNulls)
        }
        let id = "6f9619ff-8b86-4d01-b42d-00cf4fc964ff"
        let epoch = "5e1f0c9a3b7d"
        let screen = try JSONDecoder().decode(
            AgentScreen.self, from: try Contract.data("agent-screen-prompt.json"))
        try same(SendRequest(requestId: id, epoch: epoch, text: "hello there"), "send-request.json")
        try same(
            KeyRequest(requestId: id, epoch: epoch, screen: screen.screen, key: .esc),
            "keys-request.json")
        try same(InterruptRequest(requestId: id, epoch: epoch), "interrupt-request.json")
        try same(SeenRequest(turn: 1), "seen-request.json")
        try same(
            LaunchRequest(
                requestId: "request-0", epoch: epoch, worktreeId: "repo-1",
                agent: AgentStart(
                    kind: .claude, mode: .plan, model: "opus", effort: "high",
                    prompt:
                        "Look at the login\n--dangerously-skip-permissions 'quoted' $(touch pwned)")
            ),
            "launch-request.json")
        try same(
            CreateWorktreeRequest(
                requestId: "request-1", epoch: epoch, repoId: "repo-1", name: "fix-login",
                title: "Fix the login", branch: BranchChoice(name: "sam/fix-login"),
                agent: AgentStart(kind: .claude, prompt: "hello")),
            "create-worktree-request.json")
    }

    /// Colours no build could draw leave the text as it is.
    @Test func colorsThatMakeNoSenseAreNone() throws {
        func screen(_ colors: String) throws -> AgentScreen {
            var object = try #require(
                try JSONSerialization.jsonObject(with: Contract.data("agent-screen.json"))
                    as? [String: Any])
            object["colors"] = try JSONSerialization.jsonObject(
                with: Data(colors.utf8), options: .fragmentsAllowed)
            return try JSONDecoder().decode(
                AgentScreen.self, from: JSONSerialization.data(withJSONObject: object))
        }
        #expect(try screen("null").colors == nil)
        let none = TextColors(styles: [], lines: [])
        for nonsense in [
            "7", "[]", "{}", #"{"styles": [], "lines": [[[0, 1]]]}"#,
            #"{"styles": [{"bold": "very"}], "lines": [[[0, 1, 0]]]}"#,
            #"{"styles": [], "lines": [[[-1, 1, 0]]]}"#,
        ] {
            let screen = try screen(nonsense)
            #expect(screen.text == "ready" && screen.colors == none, "\(nonsense)")
        }
        // What is new is passed over, and the rest is kept.
        let later = try screen(
            #"{"styles": [{"foreground": {"hsl": 4}, "blink": true, "dim": true}], "lines": [[[0, 2, 0]]], "more": 1}"#
        )
        #expect(
            later.colors
                == TextColors(
                    styles: [TextStyle(foreground: .unknown, dim: true)],
                    lines: [[StyleRun(start: 0, length: 2, style: 0)]]))
    }

    @Test func colorsAreTheSameOnceSent() throws {
        for name in ["agent-screen-colors.json", "agent-screen-prompt.json"] {
            let screen = try JSONDecoder().decode(AgentScreen.self, from: try Contract.data(name))
            #expect(screen.colors?.styles.isEmpty == false)
            let again = try JSONDecoder().decode(
                AgentScreen.self, from: try JSONEncoder().encode(screen))
            #expect(again == screen)
        }
    }

    @Test func pairingVector() throws {
        let vector = try JSONDecoder().decode(
            Vector.self, from: try Contract.data("vector-pair.json"))
        let code = try #require(vector.code)
        let message = Signing.pairMessage(
            fingerprint: vector.fingerprint, code: code, publicKey: vector.publicKey)
        #expect(message == Data(vector.message.utf8))
        let point = try #require(Data(base64Encoded: vector.publicKey))
        #expect(point.count == 65)
        #expect(Signing.phoneId(publicKeyX963: point) == vector.phoneId)
        #expect(Signing.checkDigits(publicKeyBase64: vector.publicKey) == vector.checkDigits)
        #expect(
            Signing.verify(
                signature: vector.signature, message: message, publicKey: vector.publicKey))
        // The recorded request carries the same signature over the same message.
        let request = try JSONDecoder().decode(
            PairRequest.self, from: try Contract.data("pair-request.json"))
        #expect(request.signature == vector.signature)
        #expect(request.publicKey == vector.publicKey)
        // And a tampered message does not verify.
        var other = message
        other.append(0x20)
        #expect(
            !Signing.verify(
                signature: vector.signature, message: other, publicKey: vector.publicKey))
    }

    @Test func authVector() throws {
        let vector = try JSONDecoder().decode(
            Vector.self, from: try Contract.data("vector-auth.json"))
        let challenge = try #require(vector.challenge)
        let message = Signing.authMessage(
            fingerprint: vector.fingerprint, phoneId: vector.phoneId, challenge: challenge)
        #expect(message == Data(vector.message.utf8))
        let point = try #require(Data(base64Encoded: vector.publicKey))
        #expect(Signing.phoneId(publicKeyX963: point) == vector.phoneId)
        #expect(
            Signing.verify(
                signature: vector.signature, message: message, publicKey: vector.publicKey))
        // A pairing signature is never a session signature.
        let pair = try JSONDecoder().decode(
            Vector.self, from: try Contract.data("vector-pair.json"))
        #expect(
            !Signing.verify(
                signature: pair.signature, message: message, publicKey: vector.publicKey))
    }

    /// A key of ours signs in the form the daemon checks: DER, verifiable
    /// over the exact message, with a 65-byte X9.63 point.
    @Test func ourSignaturesHaveTheDaemonsForm() throws {
        let key = SoftwarePhoneKey()
        #expect(key.publicKeyX963.count == 65 && key.publicKeyX963.first == 4)
        #expect(key.phoneId.count == 32)
        #expect(key.checkDigits.count == 6 && key.checkDigits.allSatisfy(\.isNumber))
        let message = Signing.authMessage(
            fingerprint: String(repeating: "ab", count: 32), phoneId: key.phoneId, challenge: "x")
        let signature = try key.signature(for: message)
        #expect(signature.first == 0x30, "ASN.1 DER sequence")
        #expect(
            Signing.verify(
                signature: signature.base64EncodedString(), message: message,
                publicKey: key.publicKeyBase64))
    }

    @Test func checkDigitsKeepLeadingZeros() {
        // Search a few keys for one whose number is below 100 000.
        let padded = (0..<2000).lazy.map { "key\($0)" }
            .map { Signing.checkDigits(publicKeyBase64: $0) }
            .first { $0.hasPrefix("0") }
        #expect(padded?.count == 6)
    }
}

/// Unknown fields, values and event types never fail decoding.
struct ToleranceTests {
    @Test func unknownFieldsAndValuesDecode() throws {
        let json = """
            { "id": "a", "kind": "jules", "label": "L", "status": "compacting",
              "worktreePath": "/w", "colour": "teal", "needs": "telepathy" }
            """
        let agent = try JSONDecoder().decode(Agent.self, from: Data(json.utf8))
        #expect(agent.kind == .unknown("jules"))
        #expect(agent.status == .unknown("compacting"))
        #expect(agent.needs == "telepathy")
        #expect(agent.placement == nil && agent.reportsStatus == nil && agent.exitCode == nil)
    }

    @Test func unknownPlacementIsHandledAsNoTab() throws {
        let json = """
            { "id": "t", "kind": "repl", "label": "R", "status": "idle", "reportsStatus": false,
              "worktreePath": "/w", "placement": "floating" }
            """
        let terminal = try JSONDecoder().decode(Terminal.self, from: Data(json.utf8))
        #expect(terminal.placement == .unknown("floating"))
        #expect(terminal.placement?.handledAs == .noTab)
        #expect(!terminal.isShell)
    }

    /// A worktree from a daemon before 0.37 has no `dot`, and the phone can
    /// tell that from a `dot` of null.
    @Test func aMissingDotIsToldFromANullOne() throws {
        let old =
            #"{ "id": "w", "name": "n", "path": "/w", "repoId": "r", "repoName": "R", "status": "working" }"#
        let new =
            #"{ "id": "w", "name": "n", "path": "/w", "repoId": "r", "repoName": "R", "status": "exited", "dot": null }"#
        let before = try JSONDecoder().decode(Worktree.self, from: Data(old.utf8))
        let after = try JSONDecoder().decode(Worktree.self, from: Data(new.utf8))
        #expect(!before.hasDot && before.dot == nil && !before.hidden && before.host == nil)
        #expect(after.hasDot && after.dot == nil)
        // And it travels back the same way.
        let again = try JSONDecoder().decode(
            Worktree.self, from: try JSONEncoder().encode(before))
        #expect(again == before)
    }

    /// A snapshot from a daemon before 0.37 has no `terminals`.
    @Test func aSnapshotWithoutTerminalsDecodes() throws {
        let json = #"{ "type": "snapshot", "seq": 1, "epoch": "e", "worktrees": [], "agents": [] }"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event == .snapshot(seq: 1, epoch: "e", worktrees: [], agents: [], terminals: []))
    }

    @Test func unknownEventTypeDecodesAsUnknown() throws {
        let json = #"{ "type": "terminalOutput", "seq": 3, "bytes": "AAA=" }"#
        let event = try JSONDecoder().decode(Event.self, from: Data(json.utf8))
        #expect(event == .unknown(type: "terminalOutput", seq: 3))
        #expect(!event.isChange)
        let unsequenced = try JSONDecoder().decode(
            Event.self, from: Data(#"{ "type": "daemonState", "seq": "x" }"#.utf8))
        #expect(unsequenced == .unknown(type: "daemonState", seq: nil))
    }

    @Test func unknownErrorKindIsHandledAsInternal() throws {
        let json = #"{ "error": { "kind": "solar_flare", "message": "?" } }"#
        let reply = try JSONDecoder().decode(ErrorReply.self, from: Data(json.utf8))
        #expect(reply.error.kind == .unknown("solar_flare"))
        #expect(reply.error.kind.handledAs == .internal)
    }

    /// A stream message of a type this build does not know is skipped, and a
    /// reason or kind it does not know still says what the message is.
    @Test func unknownStreamMessagesAndReasonsDecode() throws {
        func decode(_ json: String) throws -> StreamMessage {
            try JSONDecoder().decode(StreamMessage.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{ "type": "bell", "times": 2 }"#) == .unknown(type: "bell"))
        #expect(
            try decode(#"{ "type": "screen", "columns": 80, "rows": 24, "reason": "zoomed" }"#)
                == .screen(columns: 80, rows: 24, reason: .unknown("zoomed")))
        #expect(try decode(#"{ "type": "input" }"#) == .input(refused: nil))
        #expect(
            try decode(#"{ "type": "input", "refused": "on_fire" }"#)
                == .input(refused: .unknown("on_fire")))
        let ended = try decode(#"{ "type": "ended", "reason": "evicted", "extra": 1 }"#)
        #expect(ended == .ended(reason: .unknown("evicted"), exitCode: nil))
        #expect(EndReason.unknown("evicted").handledAs == .unavailable)
        // Each travels back as it came.
        for message: StreamMessage in [
            .screen(columns: 100, rows: 30, reason: .open), .input(refused: .shellInputOff),
            .refused(kind: .multilineUnsafe, message: "m"), .ended(reason: .exited, exitCode: 3),
            .heartbeat,
        ] {
            let again = try JSONDecoder().decode(
                StreamMessage.self, from: try JSONEncoder().encode(message))
            #expect(again == message)
        }
    }

    /// `shellInput` is absent without a session and from older daemons.
    @Test func aHelloWithoutShellInputMeansOff() throws {
        let json =
            #"{ "name": "tempest-companion", "version": "", "apiVersions": ["v1"], "features": [] }"#
        let hello = try JSONDecoder().decode(Hello.self, from: Data(json.utf8))
        #expect(hello.shellInput == nil)
    }

    @Test func helloGatesOnFeaturesNotVersions() throws {
        let json =
            #"{ "name": "tempest-companion", "version": "", "apiVersions": ["v1", "v2"], "features": ["agents", "teleport"], "extra": 1 }"#
        let hello = try JSONDecoder().decode(Hello.self, from: Data(json.utf8))
        #expect(hello.servesThisAPI)
        #expect(hello.supports(.agents))
        #expect(!hello.supports(.events))
        #expect(hello.supports(Feature(rawValue: "teleport")))
        let old = Hello(
            name: "tempest-companion", version: "9.0.0", apiVersions: ["v2"], features: [])
        #expect(!old.servesThisAPI)
    }

    @Test(arguments: [
        #"{"tempest":2,"name":"M","addresses":[],"port":7419,"fingerprint":"\#(String(repeating: "a", count: 64))","code":"\#(String(repeating: "b", count: 32))"}"#,
        #"{"tempest":1,"name":"M","addresses":[],"port":7419,"fingerprint":"short","code":"\#(String(repeating: "b", count: 32))"}"#,
        #"{"tempest":1,"name":"M","addresses":[],"port":7419,"fingerprint":"\#(String(repeating: "A", count: 64))","code":"\#(String(repeating: "b", count: 32))"}"#,
        "https://example.com/pair",
        "tempest://pair?code=1",
        "{}",
    ])
    func onlyTempestPairingCodesAreAccepted(_ text: String) {
        #expect(PairingCode(scanned: text) == nil)
    }

    @Test func liveStateAppliesEventsInOrder() {
        var state = LiveState()
        let agent = Agent(id: "a", kind: .claude, label: "A", status: .idle, worktreePath: "/w")
        state.apply(.snapshot(seq: 1, epoch: "e", worktrees: [], agents: [agent]))
        var working = agent
        working.status = .working
        state.apply(.agent(seq: 2, agent: working))
        let other = Agent(
            id: "b", kind: .unknown("x"), label: "B", status: .exited, worktreePath: "/w")
        state.apply(.agent(seq: 3, agent: other))
        #expect(state.agents.map(\.status) == [.working, .exited])
        state.apply(.agentRemoved(seq: 4, id: "a"))
        #expect(state.agents.map(\.id) == ["b"])
        #expect((state.epoch, state.seq) == ("e", 4))
        let shell = Terminal(id: "s", label: "Shell", status: .idle, worktreePath: "/w")
        state.apply(.terminal(seq: 5, terminal: shell))
        #expect(state.terminals == [shell])
        // An unknown change moves `seq` on only when it is the next one.
        state.apply(.unknown(type: "future", seq: 6))
        state.apply(.unknown(type: "future", seq: 9))
        #expect(state.seq == 6)
        state.apply(.terminalRemoved(seq: 7, id: "s"))
        #expect(state.terminals.isEmpty && state.seq == 7)
        state.apply(.snapshot(seq: 9, epoch: "f", worktrees: [], agents: [], terminals: [shell]))
        #expect(state.agents.isEmpty && state.seq == 9 && state.terminals == [shell])
    }

    @Test func macStoreKeepsMacsAndRemoveDeletesTheKey() throws {
        let secrets = MemoryStore()
        let vault = KeyVault(store: secrets, kind: .software)
        let macs = MacStore(store: secrets, keys: vault)
        let (reference, key) = try vault.make()
        let mac = PairedMac(
            name: "Studio", fingerprint: String(repeating: "c", count: 64), addresses: ["10.0.0.2"],
            port: 7420, phoneId: key.phoneId, keyReference: reference, pairedAt: 1)
        try macs.save(mac)
        #expect(try macs.all() == [mac])
        #expect(try vault.load(reference).publicKeyX963 == key.publicKeyX963)

        // Pairing the same Mac again replaces it and drops the old key.
        let (second, _) = try vault.make()
        var again = mac
        again.keyReference = second
        try macs.save(again)
        #expect(try macs.all() == [again])
        #expect(throws: KeyError.notFound) { try vault.load(reference) }

        try macs.remove(again)
        #expect(try macs.all().isEmpty)
        #expect(throws: KeyError.notFound) { try vault.load(second) }
    }
}
