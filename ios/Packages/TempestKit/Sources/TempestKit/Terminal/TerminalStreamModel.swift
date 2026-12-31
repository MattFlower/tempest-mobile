import Foundation
import Observation

/// A terminal's size in cells, as the Mac has it.
public struct TerminalSize: Sendable, Equatable {
    public var columns: Int
    public var rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

/// One live terminal on the phone: an agent's or a shell's. It follows the
/// stream, tells an emulator what to draw, and decides what may be typed.
/// No SwiftUI and no emulator: the view owns SwiftTerm and only draws.
///
/// The rules it keeps are the daemon's (tempest3 `docs/companion-api.md`,
/// "Live terminals"):
///
/// - **The Mac's size.** The emulator is set to the size each `screen`
///   message gives. The phone never asks for another.
/// - **A screen replaces what was shown.** Every `screen` message is
///   followed by a whole repaint, whatever its reason: opening, a resize, a
///   resync after output was skipped, a reattach.
/// - **Nothing is typed blind.** Bytes go out only while the stream is
///   live, and what was typed while it was not is dropped, never sent
///   again by itself.
/// - **Shells.** A shell takes typing only when `hello` and the stream both
///   say the Mac allows it. Otherwise the terminal is watch-only.
@MainActor
@Observable
public final class TerminalStreamModel {
    /// Timings, so tests can make them short.
    public struct Timing: Sendable {
        /// Lines above the screen to ask for when the stream opens.
        public var history = 300
        /// Between tries to get hold of the Mac's client, while there is
        /// none (the app has only just come to the front).
        public var clientRetry: Duration = .milliseconds(300)
        /// How long an echo is waited for when measuring.
        public var echoTimeout: Duration = .seconds(2)
        /// The most text one paste may hold.
        public var pasteLimit = CompanionAPI.maxTypedFrame

        public init() {}
    }

    /// How current what is drawn is.
    public enum Phase: Sendable, Equatable {
        /// Opening; nothing has been drawn on this connection yet.
        case connecting
        /// The screen is the terminal's, and output arrives as it is written.
        case live
        /// The stream dropped or was refused for now, and is being opened
        /// again. What is drawn is from before.
        case interrupted(String)
        /// Over. Nothing more will arrive, and nothing is tried again.
        case ended(End)
    }

    public enum End: Sendable, Equatable {
        /// The terminal's program ended, with this code if known.
        case exited(code: Int32?)
        /// The Mac could not reach the terminal for a minute.
        case unavailable
        /// The Mac has no such terminal any more.
        case gone
        /// The Mac refused, for good: what it said.
        case refused(String)
    }

    /// What the emulator is told to do, in order.
    public enum Draw: Sendable, Equatable {
        /// Be this size, and forget any escape sequence read half-way: a
        /// whole repaint follows. `fresh` says the stream has just opened,
        /// and sends what is above the screen again: drop the scrollback.
        case screen(TerminalSize, fresh: Bool)
        /// The terminal's output, to feed as it is.
        case output(Data)
    }

    /// Whether the keyboard is offered, and why not.
    public enum Typing: Sendable, Equatable {
        /// This Mac's Tempest does not offer typing on the stream.
        case notOffered
        /// A shell, and the Mac does not allow typing into shells. Watch
        /// only; the user is told how to turn it on, on the Mac.
        case shellsOff
        /// An agent's terminal that holds a shell just now, or whose prompt
        /// is in shell mode. The keyboard stays, since Esc, Backspace and
        /// Ctrl-C leave that mode and the daemon passes them.
        case leavingShellMode
        /// The daemon would refuse with this kind (the program has ended).
        case refused(ErrorKind)
        /// Not live, or the stream has not said yet.
        case notNow
        case allowed

        /// Whether keys go out at all.
        public var takesKeys: Bool { self == .allowed || self == .leavingShellMode }
    }

    /// A paste that waits for the user's word, because it holds line breaks.
    public struct PendingPaste: Sendable, Equatable {
        public var text: String
        public var lines: Int
        public var bracketed: Bool
    }

    /// Something that happened behind the phone's back, to say briefly.
    public struct Flash: Sendable, Equatable {
        public var id: Int
        public var text: String
    }

    /// A key's round trip, measured: milliseconds from a byte handed to the
    /// socket to the next output arriving.
    public struct EchoSummary: Sendable, Equatable, CustomStringConvertible {
        public var samples: [Double]
        public var missed: Int

        public var count: Int { samples.count }
        public var median: Double { Self.percentile(samples, 0.5) }
        public var p95: Double { Self.percentile(samples, 0.95) }
        public var slowest: Double { samples.max() ?? 0 }

        /// The nearest-rank percentile of `samples`.
        static func percentile(_ samples: [Double], _ rank: Double) -> Double {
            guard !samples.isEmpty else { return 0 }
            let sorted = samples.sorted()
            let index = Int((rank * Double(sorted.count)).rounded(.up)) - 1
            return sorted[min(max(index, 0), sorted.count - 1)]
        }

        public var description: String {
            func ms(_ value: Double) -> String { String(format: "%.1f ms", value) }
            return
                "key to echo, \(count) keys: median \(ms(median)), 95th \(ms(p95)), slowest \(ms(slowest))"
                + (missed > 0 ? ", \(missed) with no echo" : "")
        }
    }

    public let terminalID: String
    /// Whether the list calls it an agent. A shell is anything else.
    public let isAgent: Bool
    public var access: TerminalAccess {
        didSet { if access != oldValue { update() } }
    }

    // MARK: What is shown

    public private(set) var phase: Phase = .connecting
    /// The terminal's size, from the last `screen` message.
    public private(set) var size: TerminalSize?
    /// Whether a screen has ever been drawn. Once it has, it stays on
    /// display, greyed, when the stream is interrupted or over.
    public private(set) var hasScreen = false
    public private(set) var flash: Flash?
    /// What the daemon refused last, until dismissed or overtaken.
    public private(set) var notice: TerminalNotice?

    // MARK: Typing

    /// Ctrl is held for the next key.
    public private(set) var ctrl = false
    public private(set) var pendingPaste: PendingPaste?
    /// What the stream last said of typing: nil until it has.
    private var hint: Hint?
    private enum Hint: Equatable {
        case taken
        case refused(ErrorKind)
    }

    /// Where the emulator takes its orders. Until it is set, they are kept.
    @ObservationIgnored public var onDraw: ((Draw) -> Void)? {
        didSet { flushDraws() }
    }
    @ObservationIgnored private var undrawn: [Draw] = []

    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let api: @MainActor () -> (any TerminalAPI)?
    @ObservationIgnored private var link: (any TerminalLink)?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored public private(set) var visible = false
    @ObservationIgnored private var foreground = true
    /// Whether this connection has sent its `screen`. Output before it
    /// belongs to no screen and is not drawn.
    @ObservationIgnored private var painted = false
    /// Whether the repaint that follows a new connection's screen has
    /// begun to arrive. Until it has, what is shown is the screen from
    /// before, and nothing is typed at it.
    private var repainted = false
    /// The echo being waited for, and which wait it is.
    @ObservationIgnored private var echo: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var echoes = 0
    @ObservationIgnored private var flashes = 0

    public init(
        terminalID: String, isAgent: Bool, access: TerminalAccess, timing: Timing = Timing(),
        api: @escaping @MainActor () -> (any TerminalAPI)?
    ) {
        self.terminalID = terminalID
        self.isAgent = isAgent
        self.access = access
        self.timing = timing
        self.api = api
    }

    // MARK: In front or not

    /// The screen appeared or went away. The stream is open only while the
    /// terminal is in front: a phone may hold four, and nothing is watched
    /// that nobody is looking at.
    public func setVisible(_ visible: Bool) {
        self.visible = visible
        update()
    }

    /// The app came to the front or left it.
    public func setForeground(_ foreground: Bool) {
        self.foreground = foreground
        update()
    }

    private func update() {
        let wanted = visible && foreground && access.stream
        if wanted, following == nil {
            if case .ended = phase { return }
            following = Task { [weak self] in await self?.follow() }
        } else if !wanted, following != nil {
            close()
            if case .ended = phase { return }
            phase = .connecting
        }
    }

    private func close() {
        following?.cancel()
        following = nil
        link?.close()
        link = nil
        lostConnection()
        echo?.resume(returning: false)
        echo = nil
    }

    /// Open the terminal again after it ended: the user asked.
    public func reopen() {
        close()
        phase = .connecting
        notice = nil
        update()
    }

    private func follow() async {
        while !Task.isCancelled {
            guard let api = api() else {
                // The Mac's client is made when the app comes to the front,
                // which may be a moment after this screen hears of it.
                try? await Task.sleep(for: timing.clientRetry)
                continue
            }
            let link = api.openTerminal(id: terminalID, history: timing.history)
            self.link = link
            for await update in link.updates {
                if Task.isCancelled { break }
                apply(update)
            }
            if self.link === link { self.link = nil }
            if Task.isCancelled { return }
            if case .ended = phase { break }
            // The updates ended without a word: the client was put away.
            // Ask for the current one.
            phase = .interrupted("The connection to the Mac was closed.")
            try? await Task.sleep(for: timing.clientRetry)
        }
        following = nil
    }

    // MARK: The stream

    /// One update from the stream. Internal for tests, which feed it
    /// without a socket.
    func apply(_ update: TerminalUpdate) {
        switch update {
        case .connecting:
            lostConnection()
            if phase == .live { phase = .interrupted("The connection to the Mac dropped.") }
        case .message(let message):
            apply(message)
        case .output(let bytes):
            guard painted else { return }
            emit(.output(bytes))
            repainted = true
            echo?.resume(returning: true)
            echo = nil
        case .dropped(let error):
            lostConnection()
            let why = error.localizedDescription
            if error.kind == .notPaired || error == .apiNotServed {
                phase = .ended(.refused(why))
            } else {
                phase = .interrupted(why)
            }
        case .refused(let status):
            lostConnection()
            switch status {
            case 404:
                phase = .ended(.gone)
            case 400, 403:
                phase = .ended(.refused("The Mac refused to show this terminal (HTTP \(status))."))
            case 409:
                phase = .interrupted(
                    "Its program has ended, or another terminal has just taken its place.")
            case 503:
                phase = .interrupted(
                    "The Mac can't show it just now: Tempest's terminals aren't running, its machine can't be reached, or too many terminals are being watched."
                )
            default:
                phase = .interrupted("The Mac refused to show this terminal (HTTP \(status)).")
            }
        }
    }

    private func apply(_ message: StreamMessage) {
        switch message {
        case .screen(let columns, let rows, let reason):
            // A size of nothing cannot be drawn; keep the last, or a
            // terminal's usual one.
            let size =
                columns > 0 && rows > 0
                ? TerminalSize(columns: Int(columns), rows: Int(rows))
                : (self.size ?? TerminalSize(columns: 80, rows: 24))
            self.size = size
            painted = true
            hasScreen = true
            phase = .live
            if reason == .open || reason == .reattached {
                // Another connection, or another program in the terminal:
                // its repaint comes next, and what was held for the one
                // before is not for this one.
                repainted = false
                ctrl = false
                pendingPaste = nil
            }
            emit(.screen(size, fresh: reason == .open))
            switch reason {
            case .lagged: say("Output was skipped to catch up")
            case .reattached: say("The Mac found the terminal again")
            default: break
            }
        case .input(let refused):
            let hint: Hint = refused.map(Hint.refused) ?? .taken
            if hint != self.hint {
                self.hint = hint
                // What was refused may be taken now, and the other way round.
                notice = nil
            }
        case .refused(let kind, let message):
            notice = TerminalNotice.refusal(kind, message: message, isAgent: isAgent)
        case .ended(let reason, let exitCode):
            lostConnection()
            phase = .ended(reason.handledAs == .exited ? .exited(code: exitCode) : .unavailable)
        case .heartbeat, .unknown:
            break
        }
    }

    /// The stream is not open, or no longer the one it was: nothing held
    /// for it (Ctrl, a paste waiting to be confirmed) outlives it.
    private func lostConnection() {
        painted = false
        repainted = false
        hint = nil
        ctrl = false
        pendingPaste = nil
    }

    private func say(_ text: String) {
        flashes += 1
        flash = Flash(id: flashes, text: text)
    }

    private func emit(_ draw: Draw) {
        if let onDraw {
            onDraw(draw)
        } else {
            // A fresh screen replaces everything kept before it.
            if case .screen(_, fresh: true) = draw { undrawn.removeAll() }
            undrawn.append(draw)
        }
    }

    private func flushDraws() {
        guard let onDraw, !undrawn.isEmpty else { return }
        let kept = undrawn
        undrawn = []
        kept.forEach(onDraw)
    }

    public func dismissNotice() { notice = nil }

    // MARK: Typing

    public var typing: Typing {
        guard access.input else { return .notOffered }
        // A shell needs the Mac's switch, as `hello` has it and as the
        // stream has it. Either saying no is no.
        let shellRefused = !isAgent && !access.shellInput
        guard phase == .live, repainted, let hint else {
            return shellRefused ? .shellsOff : .notNow
        }
        switch hint {
        case .taken:
            return shellRefused ? .shellsOff : .allowed
        case .refused(.shellInputOff):
            return isAgent ? .leavingShellMode : .shellsOff
        case .refused(let kind):
            return .refused(kind)
        }
    }

    /// Whether `hello` and the stream disagree about typing into this
    /// shell: the switch was changed on the Mac since `hello` was asked.
    /// The app asks `hello` again while this is true.
    public var helloIsStale: Bool {
        guard !isAgent, access.input, phase == .live, repainted, let hint else { return false }
        switch hint {
        case .taken: return !access.shellInput
        case .refused(.shellInputOff): return access.shellInput
        case .refused: return false
        }
    }

    public func toggleCtrl() {
        guard typing.takesKeys else { return }
        ctrl.toggle()
    }

    /// Bytes from the keyboard, as the emulator made them. Ctrl, when
    /// held, applies to them and is let go.
    public func type(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        var bytes = bytes
        if ctrl {
            ctrl = false
            bytes = TerminalInput.withControl(bytes)
        }
        send(bytes)
    }

    /// A key of the bar.
    public func press(_ key: TerminalKey, applicationCursor: Bool = false) {
        type(key.bytes(applicationCursor: applicationCursor))
    }

    /// Paste `text`. One line with no line break goes at once; anything
    /// with a line break waits in `pendingPaste` for `confirmPaste()`.
    /// `bracketed` is whether the program asked for bracketed paste.
    public func paste(_ text: String, bracketed: Bool) {
        guard typing.takesKeys, !text.isEmpty else { return }
        ctrl = false
        // A paste goes in one frame, which the Mac types or refuses
        // whole: in several, it could refuse the first and type the rest.
        // Measured as it will be sent.
        guard TerminalInput.pasted(text, bracketed: bracketed).count <= timing.pasteLimit else {
            notice = TerminalNotice(
                title: "Too much to paste",
                detail:
                    "The clipboard holds more than \(timing.pasteLimit / 1024) KB. Nothing was typed."
            )
            return
        }
        if TerminalInput.hasLineBreak(text) {
            pendingPaste = PendingPaste(
                text: text, lines: TerminalInput.lineCount(text), bracketed: bracketed)
        } else {
            send(TerminalInput.pasted(text, bracketed: bracketed))
        }
    }

    public func confirmPaste() {
        guard let paste = pendingPaste else { return }
        pendingPaste = nil
        send(TerminalInput.pasted(paste.text, bracketed: paste.bracketed))
    }

    public func cancelPaste() { pendingPaste = nil }

    private func send(_ bytes: Data) {
        guard typing.takesKeys, let link else { return }
        for frame in TerminalInput.frames(bytes) { link.type(frame) }
    }

    // MARK: Measuring

    /// Type `count` keys into a shell at its prompt, one at a time, and
    /// time each to its echo: `x`, then Backspace to take it away again.
    /// The time runs from the byte being handed to the socket until the
    /// next output reaches this model. Nil when nothing can be typed.
    public func measureEcho(count: Int = 100, gap: Duration = .milliseconds(30)) async
        -> EchoSummary?
    {
        guard typing == .allowed, echo == nil else { return nil }
        let clock = ContinuousClock()
        var samples: [Double] = []
        var missed = 0
        for index in 0..<count {
            try? await Task.sleep(for: gap)
            guard typing == .allowed, let link, echo == nil else { break }
            let timeout = timing.echoTimeout
            let start = clock.now
            echoes += 1
            let wait = echoes
            let echoed = await withCheckedContinuation { continuation in
                echo = continuation
                link.type(Data([index.isMultiple(of: 2) ? 0x78 : 0x7f]))
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.echoTimedOut(wait)
                }
            }
            if echoed {
                let taken = (clock.now - start).components
                samples.append(
                    Double(taken.seconds) * 1000 + Double(taken.attoseconds) / 1e15)
            } else {
                missed += 1
            }
        }
        return EchoSummary(samples: samples, missed: missed)
    }

    private func echoTimedOut(_ wait: Int) {
        // Only the wait this timer was started for: a later one has its own.
        guard let echo, echoes == wait else { return }
        self.echo = nil
        echo.resume(returning: false)
    }
}
