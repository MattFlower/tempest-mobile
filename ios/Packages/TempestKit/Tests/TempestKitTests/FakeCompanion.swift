import CryptoKit
import Foundation
import Network
import Security
import Synchronization

@testable import TempestKit

/// A small in-process stand-in for `tempest-companion` (CLAUDE.md rule 6,
/// level 2): real TLS 1.3 on loopback with a throwaway certificate, the
/// pairing and session exchange checked as the daemon checks them, and an
/// events WebSocket that each test scripts.
///
/// HTTP/1.1 and WebSocket framing are written by hand here: enough for
/// one request per connection and server-to-client text and close frames.
final class FakeCompanion: Sendable {
    struct State {
        /// Phones this "Mac" knows, by id: their base64 public keys.
        var phones: [String: String] = [:]
        var challenges: Set<String> = []
        var tokens: Set<String> = []
        var sessionLifetime: UInt64 = 900
        var challengesIssued = 0
        var sessionsIssued = 0
        /// Answer 401 to every authorized request, whatever the token.
        var alwaysUnauthorized = false
        /// What `POST /v1/pair` answers once its signature checks out.
        var pairing: PairOutcome = .allow
        var requests: [String] = []
        var eventConnections: [String] = []
        var agents: [Agent] = []
        var worktrees: [Worktree] = []
        var terminals: [Terminal] = []
        /// What `hello` offers.
        var features = [
            "worktrees", "agents", "events", "pairing", "terminals", "read", "input", "seen",
            "terminal-stream", "terminal-input",
        ]
        /// "Allow typing into shells", as `hello` says it to a session.
        var shellInput = false
        /// Each terminal stream asked for, refused or not: "<id> history=<n>".
        var streamConnections: [String] = []
        /// Error kinds to refuse the next stream handshakes with, in order.
        var streamRefusals: [String] = []
        /// This run of the "daemon", which input must name.
        var epoch = "fake-epoch"
        /// What each agent's screen shows, by agent id.
        var screens: [String: AgentScreen] = [:]
        var histories: [String: AgentHistory] = [:]
        /// The `since` and `lines` each read came with.
        var reads: [String] = []
        /// Every input request that arrived, carried out or not.
        var inputs: [Input] = []
        /// What was carried out, once for each request id: "send a1 hello".
        var typed: [String] = []
        /// The outcome of each request id, kept for ever (well, for the test).
        var outcomes: [String: Outcome] = [:]
        /// Error kinds to refuse the next new input requests with, in order.
        var refusals: [String] = []
        /// Carry out the next input requests, then drop the connection
        /// without answering, as a network failure would.
        var dropInputs = 0
        /// The turns marked seen, by agent id.
        var seen: [String: UInt64] = [:]
        var streamsOpened = 0
        /// Starting agents and making worktrees: `FakeStarts.swift`.
        var starts = FakeStarts()
    }

    /// What an input request came to: what it asked (the daemon keeps a
    /// hash of the agent, the verb and the text or the screen and key, not
    /// of the bytes), and the answer as JSON.
    struct Outcome {
        var asked: [String]
        var status: Int
        var reply: Data
    }

    /// One input request as it arrived.
    struct Input: Equatable {
        var agent: String
        var verb: String
        var requestId: String
        var epoch: String
        var screen: String?
        var key: String?
        var text: String?
    }

    enum PairOutcome { case allow, deny }

    let state = Mutex(State())
    let fingerprint: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-companion")
    /// Scripts each events connection; called with its index from 0 and
    /// its query items.
    private let events: Mutex<(@Sendable (Int, [String: String], EventSocket) async -> Void)?> =
        Mutex(nil)
    /// Scripts each terminal stream that opens; called with its index from
    /// 0 among those that opened, and the terminal's id.
    private let streams: Mutex<(@Sendable (Int, String, EventSocket) async -> Void)?> = Mutex(nil)

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var endpoint: Endpoint { Endpoint(host: "127.0.0.1", port: port) }

    init() async throws {
        let (identity, certificate) = try Self.identity()
        fingerprint = Hex.string(SHA256.hash(data: SecCertificateCopyData(certificate) as Data))
        let tls = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(identity) else { throw FakeError.identity }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.continuation.finish() }
            if case .failed = state { ready.continuation.finish() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            Task { await self.serve(connection) }
        }
        listener.start(queue: queue)
        for await _ in ready.stream {}
    }

    deinit {
        listener.cancel()
    }

    func stop() {
        listener.cancel()
    }

    func onEvents(_ script: @escaping @Sendable (Int, [String: String], EventSocket) async -> Void)
    {
        events.withLock { $0 = script }
    }

    func onStream(_ script: @escaping @Sendable (Int, String, EventSocket) async -> Void) {
        streams.withLock { $0 = script }
    }

    func register(_ key: any PhoneKey) {
        state.withLock { $0.phones[key.phoneId] = key.publicKeyBase64 }
    }

    /// Ends every session, as a daemon restart or expiry would.
    func endSessions() {
        state.withLock { $0.tokens.removeAll() }
    }

    // MARK: TLS identity

    enum FakeError: Error { case identity }

    static func identity() throws -> (SecIdentity, SecCertificate) {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "Resources/fake-companion.p12")
        let options: [CFString: Any] = [
            kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: kCFBooleanTrue as Any,
        ]
        var items: CFArray?
        let status = SecPKCS12Import(
            try Data(contentsOf: file) as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
            let first = (items as? [[CFString: Any]])?.first,
            let found = first[kSecImportItemIdentity]
        else { throw FakeError.identity }
        // A CF type: `as?` cannot fail, and the import gives an identity here.
        // swift-format-ignore: NeverForceUnwrap
        let identity = found as! SecIdentity
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        guard let certificate else { throw FakeError.identity }
        return (identity, certificate)
    }

    // MARK: HTTP

    struct Request {
        var method: String
        var path: String
        /// The path as it travelled, still percent-encoded.
        var rawPath: String
        var query: [String: String]
        var headers: [String: String]
        var body: Data
    }

    private func serve(_ connection: NWConnection) async {
        guard let request = await Self.read(connection) else {
            connection.cancel()
            return
        }
        state.withLock { $0.requests.append("\(request.method) \(request.path)") }
        if request.headers["upgrade"]?.lowercased() == "websocket" {
            await upgrade(connection, request)
            return
        }
        let (status, body) = route(request)
        // Status 0: the connection drops with no answer.
        if status != 0 { await Self.write(connection, Self.response(status, body)) }
        connection.cancel()
    }

    private func route(_ request: Request) -> (Int, Any) {
        switch (request.method, request.path) {
        case ("GET", "/v1/hello"):
            var hello: [String: Any] = [
                "name": "tempest-companion", "version": "", "apiVersions": ["v1"],
                "features": state.withLock { $0.features },
            ]
            // Only a caller with a session is told how the switch stands.
            if authorized(request) { hello["shellInput"] = state.withLock { $0.shellInput } }
            return (200, hello)
        case ("POST", "/v1/auth/challenge"):
            let challenge = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
                .base64EncodedString()
            state.withLock {
                $0.challenges.insert(challenge)
                $0.challengesIssued += 1
            }
            return (200, ["challenge": challenge, "expiresIn": 60])
        case ("POST", "/v1/auth/session"):
            return openSession(request.body)
        case ("POST", "/v1/pair"):
            return pair(request.body)
        default:
            guard authorized(request) else {
                return Self.error(401, "unauthorized")
            }
            let (agents, worktrees, terminals, features) = state.withLock {
                ($0.agents, $0.worktrees, $0.terminals, $0.features)
            }
            if let answer = startingWork(request, features: features) { return answer }
            switch (request.method, request.path) {
            case ("GET", "/v1/agents"):
                return Self.json(AgentList(agents: agents))
            case ("GET", "/v1/worktrees"):
                return Self.json(WorktreeList(worktrees: worktrees))
            case ("GET", "/v1/terminals") where features.contains("terminals"):
                return Self.json(TerminalList(terminals: terminals))
            case (_, let path) where path.hasPrefix("/v1/agents/"):
                return agent(request, features: features)
            default:
                return Self.error(404, "not_found")
            }
        }
    }

    // MARK: Reading and answering an agent

    /// The statuses the daemon gives its error kinds.
    static let statuses: [String: Int] = [
        "agent_not_found": 404, "not_an_agent": 403, "agent_not_running": 409,
        "agent_changed": 409, "agent_needs_input": 409, "shell_input_off": 403,
        "screen_changed": 409, "epoch_changed": 409, "request_id_reused": 409,
        "delivery_unknown": 409, "multiline_unsafe": 409, "host_unreachable": 503,
        "too_busy": 503, "herdr_core_unavailable": 503, "internal": 500, "bad_request": 400,
    ].merging(FakeStarts.statuses) { first, _ in first }

    static func refusal(_ kind: String) -> (Int, Any) {
        error(statuses[kind] ?? 500, kind)
    }

    private func agent(_ request: Request, features: [String]) -> (Int, Any) {
        // "/v1/agents/<id>/<verb>", the id percent-encoded.
        let parts = request.rawPath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, let id = String(parts[3]).removingPercentEncoding else {
            return Self.error(404, "not_found")
        }
        let verb = String(parts[4])
        switch (request.method, verb) {
        case ("GET", "screen") where features.contains("read"):
            return state.withLock { state in
                state.reads.append("screen \(id) since=\(request.query["since"] ?? "-")")
                guard var screen = state.screens[id] else {
                    return Self.refusal("agent_not_found")
                }
                screen.epoch = state.epoch
                if request.query["since"] == screen.version {
                    screen.unchanged = true
                    screen.text = nil
                }
                return Self.json(screen)
            }
        case ("GET", "history") where features.contains("read"):
            return state.withLock { state in
                state.reads.append("history \(id) lines=\(request.query["lines"] ?? "-")")
                guard let history = state.histories[id] else {
                    return Self.refusal("agent_not_found")
                }
                return Self.json(history)
            }
        case ("POST", "send"), ("POST", "keys"), ("POST", "interrupt"):
            guard features.contains("input") else { return Self.error(404, "not_found") }
            return input(id, verb, request.body)
        case ("POST", "seen") where features.contains("seen"):
            guard let seen = try? JSONDecoder().decode(SeenRequest.self, from: request.body)
            else { return Self.error(400, "bad_request") }
            return state.withLock { state in
                guard let screen = state.screens[id] else {
                    return Self.refusal("agent_not_found")
                }
                guard seen.turn <= screen.turn else { return Self.error(400, "bad_request") }
                let turn = max(seen.turn, state.seen[id] ?? 0)
                state.seen[id] = turn
                return Self.json(SeenReply(agentId: id, seenTurn: turn))
            }
        default:
            return Self.error(404, "not_found")
        }
    }

    /// `send`, `keys` and `interrupt`, with the daemon's "never twice": one
    /// request id, one outcome.
    private func input(_ id: String, _ verb: String, _ body: Data) -> (Int, Any) {
        guard let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let requestId = fields["requestId"] as? String, let epoch = fields["epoch"] as? String
        else { return Self.error(400, "bad_request") }
        return state.withLock { state in
            state.inputs.append(
                Input(
                    agent: id, verb: verb, requestId: requestId, epoch: epoch,
                    screen: fields["screen"] as? String, key: fields["key"] as? String,
                    text: fields["text"] as? String))
            let drop = state.dropInputs > 0
            if drop { state.dropInputs -= 1 }
            let asked = [id, verb] + ["text", "screen", "key"].map { fields[$0] as? String ?? "" }
            if let before = state.outcomes[requestId] {
                guard before.asked == asked else { return Self.refusal("request_id_reused") }
                var reply =
                    ((try? JSONSerialization.jsonObject(with: before.reply)) as? [String: Any])
                    ?? [:]
                if before.status == 200 { reply["repeated"] = true }
                return drop ? (0, [:]) : (before.status, reply)
            }
            let outcome: (Int, Any)
            if !state.refusals.isEmpty {
                outcome = Self.refusal(state.refusals.removeFirst())
            } else if epoch != state.epoch {
                outcome = Self.refusal("epoch_changed")
            } else if let screen = state.screens[id] {
                if verb == "keys", fields["screen"] as? String != screen.screen {
                    outcome = Self.refusal("screen_changed")
                } else {
                    let what = (fields["text"] ?? fields["key"]) as? String
                    state.typed.append(
                        ([verb, id] + [what].compactMap { $0 }).joined(separator: " "))
                    var reply: [String: Any] = ["requestId": requestId, "repeated": false]
                    if verb == "interrupt" { reply["stopped"] = true }
                    outcome = (200, reply)
                }
            } else {
                outcome = Self.refusal("agent_not_found")
            }
            state.outcomes[requestId] = Outcome(
                asked: asked, status: outcome.0,
                reply: (try? JSONSerialization.data(withJSONObject: outcome.1)) ?? Data())
            return drop ? (0, [:]) : outcome
        }
    }

    private func authorized(_ request: Request) -> Bool {
        let header = request.headers["authorization"] ?? ""
        guard header.hasPrefix("Bearer ") else { return false }
        let token = String(header.dropFirst("Bearer ".count))
        return state.withLock { !$0.alwaysUnauthorized && $0.tokens.contains(token) }
    }

    private func openSession(_ body: Data) -> (Int, Any) {
        guard let request = try? JSONDecoder().decode(SessionRequest.self, from: body) else {
            return Self.error(400, "bad_request")
        }
        return state.withLock { state in
            guard state.challenges.remove(request.challenge) != nil else {
                return Self.error(401, "unauthorized")
            }
            guard let publicKey = state.phones[request.phoneId] else {
                return Self.error(401, "not_paired")
            }
            let message = Signing.authMessage(
                fingerprint: fingerprint, phoneId: request.phoneId, challenge: request.challenge)
            guard
                Signing.verify(signature: request.signature, message: message, publicKey: publicKey)
            else { return Self.error(401, "unauthorized") }
            let token = UUID().uuidString
            state.tokens.insert(token)
            state.sessionsIssued += 1
            return (200, ["token": token, "expiresIn": state.sessionLifetime])
        }
    }

    private func pair(_ body: Data) -> (Int, Any) {
        guard let request = try? JSONDecoder().decode(PairRequest.self, from: body),
            let point = Data(base64Encoded: request.publicKey)
        else { return Self.error(400, "bad_request") }
        let message = Signing.pairMessage(
            fingerprint: fingerprint, code: request.code, publicKey: request.publicKey)
        guard
            Signing.verify(
                signature: request.signature, message: message, publicKey: request.publicKey)
        else { return Self.error(400, "bad_request") }
        guard request.code == Self.code else { return Self.error(403, "pairing_closed") }
        let phoneId = Signing.phoneId(publicKeyX963: point)
        return state.withLock { state in
            switch state.pairing {
            case .deny: return Self.error(403, "approval_denied")
            case .allow:
                state.phones[phoneId] = request.publicKey
                return (200, ["phoneId": phoneId, "pairedAt": 1_796_000_000_000])
            }
        }
    }

    static let code = String(repeating: "5a", count: 16)

    static func json(_ value: some Encodable) -> (Int, Any) {
        let encoded = (try? JSONEncoder().encode(value)) ?? Data()
        return (200, (try? JSONSerialization.jsonObject(with: encoded)) ?? [:])
    }

    static func error(_ status: Int, _ kind: String) -> (Int, Any) {
        (status, ["error": ["kind": kind, "message": "fake: \(kind)"]])
    }

    static func response(_ status: Int, _ body: Any) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        var head = "HTTP/1.1 \(status) Fake\r\nContent-Type: application/json\r\n"
        head += "Content-Length: \(json.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + json
    }

    static func read(_ connection: NWConnection) async -> Request? {
        var buffer = Data()
        while true {
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                var lines = head.components(separatedBy: "\r\n")
                let first = lines.removeFirst().split(separator: " ")
                guard first.count >= 2 else { return nil }
                var headers: [String: String] = [:]
                for line in lines {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    headers[line[..<colon].lowercased()] =
                        line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                let length = Int(headers["content-length"] ?? "0") ?? 0
                var body = Data(buffer[end.upperBound...])
                while body.count < length {
                    guard let more = await receive(connection) else { return nil }
                    body += more
                }
                let target = URLComponents(string: String(first[1]))
                var query: [String: String] = [:]
                for item in target?.queryItems ?? [] { query[item.name] = item.value ?? "" }
                return Request(
                    method: String(first[0]), path: target?.path ?? "",
                    rawPath: target?.percentEncodedPath ?? "", query: query,
                    headers: headers, body: body)
            }
            guard let more = await receive(connection) else { return nil }
            buffer += more
        }
    }

    static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
                data, _, done, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    _ = (done, error)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static func write(_ connection: NWConnection, _ data: Data) async {
        await withCheckedContinuation { continuation in
            connection.send(
                content: data, completion: .contentProcessed { _ in continuation.resume() })
        }
    }

    // MARK: WebSocket

    /// "/v1/terminals/<id>/stream", the id percent-encoded.
    private static func streamID(_ request: Request) -> String? {
        let parts = request.rawPath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[1] == "v1", parts[2] == "terminals", parts[4] == "stream"
        else { return nil }
        return String(parts[3]).removingPercentEncoding
    }

    private func accept(_ connection: NWConnection, _ request: Request) async {
        let key = request.headers["sec-websocket-key"] ?? ""
        let accept = Data(
            Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        ).base64EncodedString()
        let head =
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        await Self.write(connection, Data(head.utf8))
    }

    private func stream(_ connection: NWConnection, _ request: Request, id: String) async {
        let (refusal, index): (String?, Int) = state.withLock { state in
            state.streamConnections.append("\(id) history=\(request.query["history"] ?? "-")")
            if !state.features.contains("terminal-stream") { return ("not_found", 0) }
            if !state.streamRefusals.isEmpty { return (state.streamRefusals.removeFirst(), 0) }
            state.streamsOpened += 1
            return (nil, state.streamsOpened - 1)
        }
        if let refusal {
            let (status, body) =
                refusal == "not_found" ? Self.error(404, refusal) : Self.refusal(refusal)
            await Self.write(connection, Self.response(status, body))
            connection.cancel()
            return
        }
        await accept(connection, request)
        if let script = streams.withLock({ $0 }) {
            await script(index, id, EventSocket(connection: connection))
        }
    }

    private func upgrade(_ connection: NWConnection, _ request: Request) async {
        guard authorized(request) else {
            let (status, body) = Self.error(401, "unauthorized")
            await Self.write(connection, Self.response(status, body))
            connection.cancel()
            return
        }
        if let id = Self.streamID(request) {
            await stream(connection, request, id: id)
            return
        }
        guard request.path == "/v1/events" else {
            let (status, body) = Self.error(404, "not_found")
            await Self.write(connection, Self.response(status, body))
            connection.cancel()
            return
        }
        let index = state.withLock { state in
            state.eventConnections.append(
                request.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                    .joined(separator: "&"))
            return state.eventConnections.count - 1
        }
        if request.query["epoch"] == "refuse" {
            let (status, body) = Self.error(400, "bad_request")
            await Self.write(connection, Self.response(status, body))
            connection.cancel()
            return
        }
        await accept(connection, request)
        let socket = EventSocket(connection: connection)
        if let script = events.withLock({ $0 }) {
            await script(index, request.query, socket)
        }
    }
}

/// The server side of one events WebSocket.
struct EventSocket: Sendable {
    let connection: NWConnection

    func send(_ json: String) async {
        await FakeCompanion.write(connection, Self.frame(opcode: 0x1, Data(json.utf8)))
    }

    func send(_ event: Event) async {
        let data = (try? JSONEncoder().encode(event)) ?? Data()
        await send(String(decoding: data, as: UTF8.self))
    }

    /// A close frame with `code`, then the connection ends.
    func close(_ code: UInt16) async {
        await FakeCompanion.write(
            connection, Self.frame(opcode: 0x8, Data([UInt8(code >> 8), UInt8(code & 0xff)])))
        try? await Task.sleep(for: .milliseconds(100))
        connection.cancel()
    }

    /// Drop the connection with no close frame, as a network failure would.
    func drop() {
        connection.cancel()
    }

    func send(_ message: StreamMessage) async {
        let data = (try? JSONEncoder().encode(message)) ?? Data()
        await send(String(decoding: data, as: UTF8.self))
    }

    /// A binary frame: a terminal's output.
    func send(output: Data) async {
        await FakeCompanion.write(connection, Self.frame(opcode: 0x2, output))
    }

    func send(output text: String) async {
        await send(output: Data(text.utf8))
    }

    /// The next binary frame the client typed; nil once it has gone away
    /// or closed. Other frames from it are skipped.
    func typed() async -> Data? {
        while true {
            guard let head = await read(2) else { return nil }
            let opcode = head[0] & 0x0f
            let masked = head[1] & 0x80 != 0
            var length = Int(head[1] & 0x7f)
            if length == 126 {
                guard let more = await read(2) else { return nil }
                length = Int(more[0]) << 8 | Int(more[1])
            } else if length == 127 {
                guard let more = await read(8) else { return nil }
                length = more.reduce(0) { $0 << 8 | Int($1) }
            }
            var mask: [UInt8] = [0, 0, 0, 0]
            if masked {
                guard let key = await read(4) else { return nil }
                mask = key
            }
            guard var payload = await read(length) else { return nil }
            for index in payload.indices { payload[index] ^= mask[index % 4] }
            switch opcode {
            case 0x2: return Data(payload)
            case 0x8: return nil
            default: continue
            }
        }
    }

    private func read(_ count: Int) async -> [UInt8]? {
        guard count > 0 else { return [] }
        return await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) {
                data, _, _, _ in
                if let data, data.count == count {
                    continuation.resume(returning: [UInt8](data))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Hold the connection open until the client goes away.
    func hold() async {
        while await FakeCompanion.receive(connection) != nil {}
    }

    static func frame(opcode: UInt8, _ payload: Data) -> Data {
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 65536 {
            frame.append(126)
            frame.append(UInt8(payload.count >> 8))
            frame.append(UInt8(payload.count & 0xff))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(payload.count) >> UInt64(shift)) & 0xff))
            }
        }
        return frame + payload
    }
}
