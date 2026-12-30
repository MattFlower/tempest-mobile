import Foundation

/// Timings and the clock, so tests can make them short.
public struct ClientConfiguration: Sendable {
    /// How long one address gets to answer `hello` when looking for the Mac.
    public var probeTimeout: TimeInterval = 4
    /// An ordinary request.
    public var requestTimeout: TimeInterval = 20
    /// `POST /v1/pair` waits up to two minutes for the Mac's user.
    public var pairTimeout: TimeInterval = 130
    /// A message waits up to a minute for text being typed on the Mac to
    /// be sent or cleared, so the daemon asks the phone to allow 100 s.
    public var sendTimeout: TimeInterval = 100
    /// A key waits up to 30 s for somebody typing on the Mac; an interrupt
    /// presses Esc and watches for a few seconds.
    public var keyTimeout: TimeInterval = 45
    /// History of an agent that draws full-screen is read by scrolling it,
    /// which takes a few seconds.
    public var historyTimeout: TimeInterval = 30
    /// A session is replaced this long before it ends.
    public var sessionMargin: TimeInterval = 60
    /// With no message at all for this long (heartbeats come every 15 s),
    /// the event stream is taken for dead and reopened.
    public var silenceTimeout: TimeInterval = 45
    /// Reconnecting waits `firstRetry`, doubling up to `maxRetry`.
    public var firstRetry: TimeInterval = 0.5
    public var maxRetry: TimeInterval = 30
    public var now: @Sendable () -> Date = { Date() }

    public init() {}
}

/// Talks to one Mac's `tempest-companion`: pinned TLS, the signed
/// challenge for each session, requests, and the event stream.
///
/// One client per paired Mac. It finds the Mac by trying the QR code's
/// addresses and any Bonjour found, and keeps to the first that answers
/// with the pinned certificate.
public actor CompanionClient {
    public nonisolated let fingerprint: String
    public nonisolated let phoneId: String
    private let key: any PhoneKey
    let configuration: ClientConfiguration
    let urlSession: URLSession
    private let pinning: PinningDelegate

    private var paired: [Endpoint]
    private var discovered: [Endpoint] = []
    /// The address that answered last. Kept until it stops answering.
    public private(set) var endpoint: Endpoint?
    private var endpointChanged: (@Sendable (Endpoint) -> Void)?
    /// What the daemon said it can do, from the last `hello`.
    public private(set) var hello: Hello?

    private struct Session {
        var token: String
        var expires: Date
    }
    private var session: Session?
    private var opening: Task<Session, any Error>?

    /// Counts sessions opened, for tests and logs.
    public private(set) var sessionsOpened = 0

    public init(
        fingerprint: String, endpoints: [Endpoint], key: any PhoneKey,
        remembered: Endpoint? = nil, configuration: ClientConfiguration = ClientConfiguration()
    ) {
        self.fingerprint = fingerprint
        self.phoneId = key.phoneId
        self.key = key
        self.configuration = configuration
        self.paired = endpoints
        self.endpoint = remembered
        (urlSession, pinning) = URLSession.pinned(to: fingerprint)
    }

    deinit {
        urlSession.invalidateAndCancel()
    }

    /// Called with each address that newly answered, to remember it.
    public func onEndpointChange(_ action: @escaping @Sendable (Endpoint) -> Void) {
        endpointChanged = action
    }

    /// Addresses Bonjour found just now. They are tried with the others;
    /// only the pinned certificate decides whether they are this Mac.
    public func discovered(_ endpoints: [Endpoint]) {
        discovered = endpoints
    }

    // MARK: Finding the Mac

    /// Every address worth trying, the last good one first.
    private var candidates: [Endpoint] {
        var seen = Set<Endpoint>()
        return ([endpoint].compactMap { $0 } + discovered + paired).filter {
            seen.insert($0).inserted
        }
    }

    /// The address to use: the last one that answered, or the first of
    /// all candidates to answer `hello` with the pinned certificate.
    @discardableResult
    public func connect() async throws -> Endpoint {
        if let endpoint { return endpoint }
        return try await probe()
    }

    private func probe() async throws -> Endpoint {
        let candidates = self.candidates
        guard !candidates.isEmpty else { throw CompanionError.unreachable }
        let refusalsBefore = pinning.refusals
        let found: (Endpoint, Hello)? = await withTaskGroup(
            of: (Endpoint, Hello)?.self
        ) { group in
            for candidate in candidates {
                group.addTask { [self] () -> (Endpoint, Hello)? in
                    guard let hello = try? await self.fetchHello(at: candidate) else { return nil }
                    return (candidate, hello)
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
        guard let (found, hello) = found else {
            throw pinning.refusals > refusalsBefore
                ? CompanionError.wrongCertificate : CompanionError.unreachable
        }
        self.hello = hello
        use(found)
        guard hello.servesThisAPI else { throw CompanionError.apiNotServed }
        return found
    }

    private func use(_ found: Endpoint) {
        if found != endpoint {
            endpoint = found
            endpointChanged?(found)
        }
    }

    private nonisolated func fetchHello(at endpoint: Endpoint) async throws -> Hello {
        var request = URLRequest(url: Self.url(endpoint, "/v1/hello"))
        request.timeoutInterval = configuration.probeTimeout
        let (data, response) = try await urlSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CompanionError.unreachable
        }
        let hello = try JSONDecoder().decode(Hello.self, from: data)
        guard hello.name == "tempest-companion" else { throw CompanionError.unreachable }
        return hello
    }

    static func url(_ endpoint: Endpoint, _ path: String, scheme: String = "https") -> URL {
        // The path is ours and the host an address: this always parses.
        URL(string: "\(scheme)://\(endpoint)\(path)") ?? URL(filePath: "/")
    }

    // MARK: Requests

    /// `GET /v1/hello`, from the Mac in use, refreshing `hello`. If that
    /// address fails, the Mac is looked for again, once.
    public func fetchHello() async throws -> Hello {
        let found = try await connect()
        do {
            let hello = try await fetchHello(at: found)
            self.hello = hello
            return hello
        } catch  where !Task.isCancelled {
            // The address stopped answering, or something else answers
            // there now: look for the Mac again at every address.
            if endpoint == found { endpoint = nil }
            let next = try await probe()
            let hello = try await fetchHello(at: next)
            self.hello = hello
            return hello
        }
    }

    /// `GET /v1/hello` asked with a session, refreshing `hello`. Only then
    /// does the daemon say `shellInput`, how "Allow typing into shells"
    /// stands on the Mac. It is read when asked: ask again when the app
    /// comes to the front.
    public func fetchHelloWithSession() async throws -> Hello {
        let hello = try await authorized(Hello.self, "GET", "/v1/hello")
        guard hello.name == "tempest-companion" else { throw CompanionError.unreachable }
        self.hello = hello
        return hello
    }

    public func agents() async throws -> [Agent] {
        try await authorized(AgentList.self, "GET", "/v1/agents").agents
    }

    public func worktrees() async throws -> [Worktree] {
        try await authorized(WorktreeList.self, "GET", "/v1/worktrees").worktrees
    }

    /// `GET /v1/terminals`, for a daemon that offers `terminals`.
    public func terminals() async throws -> [Terminal] {
        try await authorized(TerminalList.self, "GET", "/v1/terminals").terminals
    }

    /// One request with a session: opened first if need be, and opened
    /// again once if the daemon says it has ended.
    func authorized<Reply: Decodable>(
        _ reply: Reply.Type, _ method: String, _ path: String, body: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Reply {
        var token = try await sessionToken()
        do {
            return try await send(
                reply, method, path, body: body, token: token, timeout: timeout)
        } catch CompanionError.api(let error, _) where error.kind == .unauthorized {
            invalidateSession(token)
            token = try await sessionToken()
            return try await send(
                reply, method, path, body: body, token: token, timeout: timeout)
        }
    }

    /// One request to the address in use. A network failure forgets that
    /// address and looks for the Mac again, once.
    func send<Reply: Decodable>(
        _ reply: Reply.Type, _ method: String, _ path: String, body: Data? = nil,
        token: String? = nil, timeout: TimeInterval? = nil, retry: Bool = true
    ) async throws -> Reply {
        let current = try await connect()
        do {
            return try await send(
                reply, method, path, body: body, token: token, timeout: timeout, at: current)
        } catch is URLError where retry && !Task.isCancelled {
            if endpoint == current { endpoint = nil }
            let next = try await probe()
            return try await send(
                reply, method, path, body: body, token: token, timeout: timeout, at: next)
        }
    }

    private func send<Reply: Decodable>(
        _ reply: Reply.Type, _ method: String, _ path: String, body: Data?, token: String?,
        timeout: TimeInterval?, at endpoint: Endpoint
    ) async throws -> Reply {
        var request = URLRequest(url: Self.url(endpoint, path))
        request.httpMethod = method
        request.timeoutInterval = timeout ?? configuration.requestTimeout
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await urlSession.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let error =
                (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error
                ?? APIError(kind: .unknown("http_\(status)"), message: "HTTP \(status)")
            throw CompanionError.api(error, status: status)
        }
        do {
            return try JSONDecoder().decode(Reply.self, from: data)
        } catch {
            throw CompanionError.badReply("\(Reply.self): \(error)")
        }
    }

    // MARK: Pairing

    /// `POST /v1/pair` with the QR code's one-time code. Waits up to
    /// `pairTimeout` for the Mac's user to press Allow.
    public func pair(code: String, phoneName: String) async throws -> PairReply {
        let message = Signing.pairMessage(
            fingerprint: fingerprint, code: code, publicKey: key.publicKeyBase64)
        let request = PairRequest(
            code: code, publicKey: key.publicKeyBase64, name: phoneName,
            signature: try key.signature(for: message).base64EncodedString())
        return try await send(
            PairReply.self, "POST", "/v1/pair", body: try JSONEncoder().encode(request),
            timeout: configuration.pairTimeout, retry: false)
    }

    // MARK: Sessions

    /// A token good for at least `sessionMargin` more: the current one, or
    /// a new one from a signed challenge. Concurrent callers share one.
    func sessionToken() async throws -> String {
        if let session,
            session.expires.timeIntervalSince(configuration.now())
                > configuration.sessionMargin
        {
            return session.token
        }
        if let opening { return try await opening.value.token }
        let task = Task { try await self.openSession() }
        opening = task
        defer { opening = nil }
        let opened = try await task.value
        session = opened
        return opened.token
    }

    /// Forget `token`, if it is still the current one.
    func invalidateSession(_ token: String) {
        if session?.token == token { session = nil }
    }

    private func openSession() async throws -> Session {
        let challenge = try await send(ChallengeReply.self, "POST", "/v1/auth/challenge")
        let message = Signing.authMessage(
            fingerprint: fingerprint, phoneId: phoneId, challenge: challenge.challenge)
        let request = SessionRequest(
            phoneId: phoneId, challenge: challenge.challenge,
            signature: try key.signature(for: message).base64EncodedString())
        let reply = try await send(
            SessionReply.self, "POST", "/v1/auth/session",
            body: try JSONEncoder().encode(request))
        sessionsOpened += 1
        return Session(
            token: reply.token,
            expires: configuration.now().addingTimeInterval(TimeInterval(reply.expiresIn)))
    }

    // MARK: The event stream

    /// What the event stream reports.
    public enum StreamUpdate: Sendable, Equatable {
        /// Opening, or opening again.
        case connecting
        /// The first message arrived on a new connection.
        case connected(Endpoint)
        /// An event to apply, in order. Unknown kinds and repeats are
        /// already left out.
        case event(Event)
        /// A heartbeat: the Mac is still there, with nothing new.
        case heartbeat
        /// The connection failed or dropped; it is tried again unless the
        /// error is final (the phone was removed, or the app is too old).
        case disconnected(CompanionError)
    }

    /// `GET /v1/events` for as long as the stream is read: a snapshot,
    /// then changes. After a drop it reconnects with backoff and resumes
    /// from the last change applied; after a 4401 close it opens a new
    /// session first. When the daemon cannot resume it sends a snapshot,
    /// and a gap in `seq` asks for one.
    public nonisolated func events() -> AsyncStream<StreamUpdate> {
        AsyncStream { continuation in
            let task = Task { await self.runEvents(continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    enum Drop: Error {
        /// The session ended (close code 4401, or 401 at the handshake).
        case sessionEnded
        /// The daemon refused to resume (400 at the handshake), or the
        /// stream had a gap: start again from a snapshot.
        case resumeRefused
        /// No message for `silenceTimeout`.
        case silent
        /// A terminal's stream was refused before it opened, with this
        /// HTTP status.
        case refused(Int)
    }

    private func runEvents(_ out: AsyncStream<StreamUpdate>.Continuation) async {
        var resume: (epoch: String, since: UInt64)?
        var failures = 0
        while !Task.isCancelled {
            out.yield(.connecting)
            var token: String?
            do {
                token = try await sessionToken()
                guard let token else { break }
                let at = try await connect()
                try await follow(at: at, token: token, resume: &resume, failures: &failures, out)
            } catch Drop.sessionEnded {
                if let token { invalidateSession(token) }
                // Straight back, unless sessions keep ending at once.
                if failures > 0 { await pause(failures) }
                failures += 1
                continue
            } catch Drop.resumeRefused {
                resume = nil
                continue
            } catch {
                if Task.isCancelled { break }
                let failure = Self.streamError(error)
                out.yield(.disconnected(failure))
                if case .api(let api, _) = failure, api.kind == .notPaired { break }
                if failure == .apiNotServed { break }
                forgetEndpoint(after: failure)
                await pause(failures)
                failures += 1
            }
        }
        out.finish()
    }

    /// After a failure that says the address may be wrong, look for the Mac
    /// again next time.
    func forgetEndpoint(after failure: CompanionError) {
        if case .transport = failure { endpoint = nil }
        if failure == .unreachable || failure == .wrongCertificate { endpoint = nil }
    }

    static func streamError(_ error: any Error) -> CompanionError {
        if case Drop.silent = error { return .transport(.timedOut) }
        return CompanionError.from(error)
    }

    func pause(_ failures: Int) async {
        let delay = min(
            configuration.maxRetry, configuration.firstRetry * pow(2, Double(min(failures, 16))))
        let jittered = delay * Double.random(in: 0.8...1.2)
        try? await Task.sleep(for: .seconds(jittered))
    }

    /// One connection: read until it ends, applying `resume` rules.
    private func follow(
        at endpoint: Endpoint, token: String, resume: inout (epoch: String, since: UInt64)?,
        failures: inout Int, _ out: AsyncStream<StreamUpdate>.Continuation
    ) async throws {
        var path = "/v1/events"
        if let resume {
            var query = URLComponents()
            query.queryItems = [
                URLQueryItem(name: "epoch", value: resume.epoch),
                URLQueryItem(name: "since", value: String(resume.since)),
            ]
            path += "?" + (query.percentEncodedQuery ?? "")
        }
        var request = URLRequest(url: Self.url(endpoint, path, scheme: "wss"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = urlSession.webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }

        var first = true
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await receive(socket)
            } catch {
                if case Drop.silent = error { throw error }
                if socket.closeCode.rawValue == 4401 { throw Drop.sessionEnded }
                let status = (socket.response as? HTTPURLResponse)?.statusCode
                if first, status == 401 { throw Drop.sessionEnded }
                if first, status == 400, resume != nil { throw Drop.resumeRefused }
                throw error
            }
            if first {
                first = false
                failures = 0
                out.yield(.connected(endpoint))
            }
            let data: Data
            switch message {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            guard let event = try? JSONDecoder().decode(Event.self, from: data) else {
                // A known event that does not decode, or not JSON at all:
                // something may have been missed, so start from a snapshot.
                throw Drop.resumeRefused
            }
            switch event {
            case .unknown(_, nil):
                continue
            case .unknown(_, let seq?):
                // A kind this build does not know. If it is the next change,
                // step over it so that it leaves no gap; anything else is a
                // repeat, or a heartbeat-like message, and is left alone.
                if let current = resume, seq == current.since + 1 {
                    resume = (current.epoch, seq)
                }
            case .snapshot(let seq, let epoch, _, _, _):
                resume = (epoch, seq)
                out.yield(.event(event))
            case .heartbeat(let seq):
                // A heartbeat ahead of what was applied means a change
                // was missed.
                if let since = resume?.since, seq > since { throw Drop.resumeRefused }
                out.yield(.heartbeat)
            case .agent(let seq, _), .agentRemoved(let seq, _), .worktrees(let seq, _),
                .terminal(let seq, _), .terminalRemoved(let seq, _):
                guard let current = resume else { throw Drop.resumeRefused }
                if seq <= current.since { continue }
                guard seq == current.since + 1 else { throw Drop.resumeRefused }
                resume = (current.epoch, seq)
                out.yield(.event(event))
            }
        }
    }

    /// The next message, or `Drop.silent` after `silenceTimeout`.
    nonisolated func receive(
        _ socket: URLSessionWebSocketTask
    ) async throws -> URLSessionWebSocketTask.Message {
        let timeout = configuration.silenceTimeout
        return try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message?.self) { group in
            group.addTask { try await socket.receive() }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let message = first else {
                socket.cancel(with: .goingAway, reason: nil)
                throw Drop.silent
            }
            return message
        }
    }
}
