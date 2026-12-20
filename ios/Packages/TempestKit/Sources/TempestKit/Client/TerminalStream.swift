import Foundation
import Synchronization

/// What a terminal's stream reports, in order.
public enum TerminalUpdate: Sendable, Equatable {
    /// Opening, or opening again. Nothing typed is sent until the next
    /// `screen` message.
    case connecting
    /// A text message of a type this build knows.
    case message(StreamMessage)
    /// The terminal's output, exactly as its program wrote it. A piece may
    /// end anywhere, part-way through a character or an escape sequence.
    case output(Data)
    /// The connection failed or dropped. It is opened again, unless the
    /// error is final (the phone was removed, or the app is too old) and
    /// the updates end here.
    case dropped(CompanionError)
    /// The daemon refused to open the stream, with this HTTP status.
    /// `URLSessionWebSocketTask` does not give the reply's body, so the
    /// error kind is not known. 400, 403 and 404 are final and the updates
    /// end here; anything else is tried again.
    case refused(status: Int)
}

/// One open terminal: what it says, and a way to type into it.
public protocol TerminalLink: AnyObject, Sendable {
    /// Ends after `.message(.ended)`, after a final refusal or drop, and
    /// when `close()` is called.
    var updates: AsyncStream<TerminalUpdate> { get }
    /// Bytes to type, exactly as a terminal would send them, at most
    /// `CompanionAPI.maxTypedFrame` at a time. They go in the order given.
    /// Bytes given while the stream is not open are dropped, never kept
    /// for the next connection: a phone that lost its connection does not
    /// type again by itself.
    func type(_ bytes: Data)
    func close()
}

/// Opening a terminal's stream: what the terminal screen needs of a Mac.
/// `CompanionClient` is the real one; tests script another.
public protocol TerminalAPI: Sendable {
    /// `GET /v1/terminals/{id}/stream`, kept open until closed: after a
    /// drop or the end of its session it opens again, with backoff, and
    /// starts from the screen. `history` is how many lines above the
    /// screen to send first (at most 1,000).
    func openTerminal(id: String, history: Int) -> any TerminalLink
}

extension CompanionAPI {
    /// The most bytes one typed frame may hold.
    public static let maxTypedFrame = 16 * 1024
}

extension StreamMessage {
    /// A text frame as a message; nil for one that is not JSON, has no
    /// `type`, or has a type this build does not know. Such frames are
    /// ignored.
    public static func parse(_ text: String) -> StreamMessage? {
        guard let message = try? JSONDecoder().decode(StreamMessage.self, from: Data(text.utf8))
        else { return nil }
        if case .unknown = message { return nil }
        return message
    }
}

/// The socket a stream is open on now, if any. Typed bytes go to the one
/// that was open when they were typed, or nowhere.
private final class OpenSocket: Sendable {
    private struct State {
        var socket: URLSessionWebSocketTask?
        var generation = 0
    }
    private let state = Mutex(State())

    func open(_ socket: URLSessionWebSocketTask) {
        state.withLock {
            $0.socket = socket
            $0.generation += 1
        }
    }

    func close(_ socket: URLSessionWebSocketTask) {
        state.withLock {
            if $0.socket === socket {
                $0.socket = nil
                $0.generation += 1
            }
        }
    }

    var generation: Int? { state.withLock { $0.socket == nil ? nil : $0.generation } }

    func socket(for generation: Int) -> URLSessionWebSocketTask? {
        state.withLock { $0.generation == generation ? $0.socket : nil }
    }
}

private final class ClientTerminalLink: TerminalLink {
    let updates: AsyncStream<TerminalUpdate>
    private let open: OpenSocket
    private let typed: AsyncStream<(Data, Int)>.Continuation
    private let tasks: [Task<Void, Never>]

    init(
        updates: AsyncStream<TerminalUpdate>, open: OpenSocket,
        typed: AsyncStream<(Data, Int)>.Continuation, tasks: [Task<Void, Never>]
    ) {
        self.updates = updates
        self.open = open
        self.typed = typed
        self.tasks = tasks
    }

    func type(_ bytes: Data) {
        guard !bytes.isEmpty, let generation = open.generation else { return }
        typed.yield((bytes, generation))
    }

    func close() {
        typed.finish()
        tasks.forEach { $0.cancel() }
    }
}

extension CompanionClient: TerminalAPI {
    public nonisolated func openTerminal(id: String, history: Int) -> any TerminalLink {
        let (updates, out) = AsyncStream<TerminalUpdate>.makeStream()
        let (typed, typing) = AsyncStream<(Data, Int)>.makeStream()
        let open = OpenSocket()
        let watching = Task { await self.runTerminal(id: id, history: history, out, open) }
        // One at a time, so that what is typed arrives in order.
        let sending = Task {
            for await (bytes, generation) in typed {
                guard let socket = open.socket(for: generation) else { continue }
                do {
                    try await socket.send(.data(bytes))
                } catch {
                    // Not typed, and nothing after it would be in order.
                    // Close the socket: the reader reports the drop, the
                    // screen says the terminal is not live, and typing
                    // waits for the next connection.
                    socket.cancel(with: .abnormalClosure, reason: nil)
                }
            }
        }
        out.onTermination = { _ in
            watching.cancel()
            sending.cancel()
        }
        return ClientTerminalLink(
            updates: updates, open: open, typed: typing, tasks: [watching, sending])
    }

    private func runTerminal(
        id: String, history: Int, _ out: AsyncStream<TerminalUpdate>.Continuation,
        _ open: OpenSocket
    ) async {
        var failures = 0
        while !Task.isCancelled {
            out.yield(.connecting)
            var token: String?
            do {
                token = try await sessionToken()
                guard let token else { break }
                let at = try await connect()
                try await watch(
                    id: id, history: history, at: at, token: token, failures: &failures, out, open)
                // It ended, and said so.
                break
            } catch Drop.sessionEnded {
                if let token { invalidateSession(token) }
                // Straight back, unless sessions keep ending at once.
                if failures > 0 { await pause(failures) }
                failures += 1
            } catch Drop.refused(let status) {
                out.yield(.refused(status: status))
                if [400, 403, 404].contains(status) { break }
                await pause(failures)
                failures += 1
            } catch {
                if Task.isCancelled { break }
                let failure = Self.streamError(error)
                out.yield(.dropped(failure))
                if case .api(let api, _) = failure, api.kind == .notPaired { break }
                if failure == .apiNotServed { break }
                forgetEndpoint(after: failure)
                await pause(failures)
                failures += 1
            }
        }
        out.finish()
    }

    /// One connection: read until the stream ends (returning) or drops
    /// (throwing).
    private func watch(
        id: String, history: Int, at endpoint: Endpoint, token: String, failures: inout Int,
        _ out: AsyncStream<TerminalUpdate>.Continuation, _ open: OpenSocket
    ) async throws {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        let segment = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
        var path = "/v1/terminals/\(segment)/stream"
        if history > 0 { path += "?history=\(min(history, 1000))" }
        var request = URLRequest(url: Self.url(endpoint, path, scheme: "wss"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = urlSession.webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        socket.resume()
        defer {
            open.close(socket)
            socket.cancel(with: .goingAway, reason: nil)
        }

        var first = true
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await receive(socket)
            } catch {
                if case Drop.silent = error { throw error }
                if socket.closeCode.rawValue == 4401 { throw Drop.sessionEnded }
                if first, let status = (socket.response as? HTTPURLResponse)?.statusCode,
                    status != 101
                {
                    throw status == 401 ? Drop.sessionEnded : Drop.refused(status)
                }
                throw error
            }
            if first {
                first = false
                failures = 0
                open.open(socket)
            }
            switch message {
            case .data(let bytes):
                out.yield(.output(bytes))
            case .string(let text):
                guard let message = StreamMessage.parse(text) else { continue }
                out.yield(.message(message))
                if case .ended = message { return }
            @unknown default:
                continue
            }
        }
    }
}
