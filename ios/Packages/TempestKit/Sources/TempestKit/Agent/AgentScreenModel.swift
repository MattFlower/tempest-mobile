import Foundation
import Observation

/// One agent, read and answered from the phone: its screen kept fresh
/// while it is in front of the user, what was typed to it, and when its
/// finished turn counts as seen. No SwiftUI: the view only draws it.
///
/// The rules it keeps are the daemon's (tempest3 `docs/companion-api.md`,
/// "Reading and answering an agent"):
///
/// - **Reading.** The screen is asked for about once a second while the
///   agent is in front, and at once after the phone's own input or an
///   event for the agent. History is asked for, never polled.
/// - **Never twice.** Each thing the user does gets a new request id; the
///   same id is used again only to ask after a request that got no answer.
/// - **Never the wrong prompt.** A key carries the screen the user was
///   looking at. When the daemon says it has changed, the new screen is
///   shown and the user decides: the key is never sent again by itself.
/// - **Seen.** A finished turn is marked seen only from a screen that was
///   read while the agent was in front, with the turn that screen carried.
@MainActor
@Observable
public final class AgentScreenModel {
    /// Timings, the clock and the ids, so tests can fix them.
    public struct Timing: Sendable {
        /// Between two reads of the screen.
        public var poll: Duration = .seconds(1)
        /// After reads that fail, the wait doubles up to this.
        public var slowestPoll: Duration = .seconds(5)
        /// Before the one automatic retry of an input that got no answer.
        public var retryDelay: Duration = .seconds(1)
        /// How long after its first try an unanswered input may still be
        /// retried. The daemon keeps ids for an hour; the doc says to give
        /// up after ten minutes.
        public var retryWindow: TimeInterval = 600
        /// Lines of history to ask for; nil for the daemon's 300.
        public var historyLines: Int?
        public var now: @Sendable () -> Date = { Date() }
        public var makeID: @Sendable () -> String = { UUID().uuidString.lowercased() }

        public init() {}
    }

    /// How current what is shown is.
    public enum Reading: Sendable, Equatable {
        /// Nothing read yet.
        case loading
        /// Read within the last poll.
        case live
        /// The last read failed. What is shown is from `since`; nil when
        /// nothing was ever read.
        case stale(since: Date?, why: String)
        /// It cannot be read at all: removed on the Mac, or not an agent.
        case gone(String)
    }

    public enum HistoryState: Sendable, Equatable {
        case none
        case loading
        /// `complete` is false when there is more above that could not be
        /// read just now; `truncated` when the top was cut off for size.
        case loaded(complete: Bool, truncated: Bool)
        case failed(String)
    }

    /// Something the user did that reached the agent, for the phone to
    /// confirm with a tap to the hand. Only what is worth feeling: a
    /// message, and stopping the agent. Not the keys, and not a refusal,
    /// which is said in words.
    public struct Felt: Sendable, Equatable {
        public enum What: Sendable, Equatable {
            case sent
            case interrupted
        }
        public var what: What
        /// Goes up each time, so that two alike are two.
        public var count: Int
    }

    /// What is being done just now.
    public enum Busy: Sendable, Equatable {
        case sending
        case pressing(Key)
        case interrupting
    }

    /// Which keys can be offered.
    public enum Keyboard: Sendable, Equatable {
        case none
        /// The daemon would refuse input as `shell_input_off`. Only what
        /// can leave an agent's shell mode still goes through: Esc,
        /// Backspace, Ctrl-C and interrupt.
        case leavingShellMode
        case all
    }

    /// An input that was tried, and may be tried again with the same id.
    public struct Pending: Sendable, Equatable {
        public var id: String
        public var action: InputAction
        public var epoch: String
        public var firstTried: Date
        /// Whether a try of it got no answer, so that it may have been done.
        public var wentUnanswered = false
    }

    public let agentID: String
    public var access: AgentAccess {
        didSet { if access != oldValue { accessChanged() } }
    }
    /// The SSH host it runs on, for messages.
    public private(set) var host: String?

    // MARK: What is shown

    /// The last screen read, with the status of the latest read. Its
    /// `screen` is what a key carries; its `turn` what `seen` carries.
    public private(set) var shown: AgentScreen?
    /// The screen's text, fit to draw.
    public private(set) var screenText = ""
    /// How the agent drew that, when it is known.
    public private(set) var screenColors: TextColors?
    /// The history above the screen, fit to draw; empty until asked for.
    public private(set) var above = ""
    public private(set) var aboveColors: TextColors?
    public private(set) var history: HistoryState = .none
    public private(set) var reading: Reading = .loading
    /// The agent's status: from the screen or the event stream, whichever
    /// spoke last.
    public private(set) var status: AgentStatus?
    public private(set) var needs: String?

    // MARK: Answering

    /// The reply box. Kept while the model lives, sent or not.
    public var draft = ""
    public private(set) var busy: Busy?
    public private(set) var notice: InputNotice?
    /// An input that got no answer and can be asked after again.
    public private(set) var unanswered: Pending?
    public private(set) var felt: Felt?
    /// The last turn this phone marked as seen.
    public private(set) var seenTurn: UInt64?

    @ObservationIgnored private let api: @MainActor () -> (any AgentAPI)?
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var viewers: Set<AnyHashable> = []
    @ObservationIgnored private var foreground = true
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var nudged = false
    @ObservationIgnored private var version: String?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var applied = 0
    @ObservationIgnored private var lastRead: Date?
    @ObservationIgnored private var seenInFlight = false
    @ObservationIgnored private var seenFailedAt: Date?
    /// The turn and whether the agent had settled when history was last
    /// asked for.
    @ObservationIgnored private var historyFor: (turn: UInt64, settled: Bool)?
    @ObservationIgnored private var lastAgent: Agent?

    public init(
        agentID: String, access: AgentAccess, timing: Timing = Timing(),
        api: @escaping @MainActor () -> (any AgentAPI)?
    ) {
        self.agentID = agentID
        self.access = access
        self.timing = timing
        self.api = api
    }

    // MARK: In front or not

    /// Whether the agent's screen is really in front of the user: the view
    /// is showing and the app is in the foreground. Only then is it read,
    /// and only then can a turn be marked seen.
    public var isInFront: Bool { !viewers.isEmpty && foreground }

    /// A view of it came on screen, or left it. `viewer` tells them apart:
    /// opened again, the old view may leave after the new one has come.
    public func setVisible(_ visible: Bool, to viewer: AnyHashable = 0) {
        if visible { viewers.insert(viewer) } else { viewers.remove(viewer) }
        frontChanged()
    }

    /// The app became active, or stopped being.
    public func setForeground(_ foreground: Bool) {
        self.foreground = foreground
        frontChanged()
    }

    private func frontChanged() {
        if isInFront, access.read {
            guard poller == nil else { return }
            if case .gone = reading { reading = .loading }
            poller = Task { [weak self] in await self?.poll() }
        } else {
            poller?.cancel()
            poller = nil
            sleeper?.cancel()
        }
    }

    private func accessChanged() {
        if !access.read {
            poller?.cancel()
            poller = nil
        }
        frontChanged()
    }

    /// What the event stream says of the agent now; nil once it is gone
    /// from the Mac. A change is a reason to read the screen at once.
    public func agentChanged(_ agent: Agent?) {
        defer { lastAgent = agent }
        guard agent != lastAgent else { return }
        if let agent {
            host = agent.host
            status = agent.status
            needs = agent.needs
        }
        nudge()
    }

    /// Read the screen now instead of at the next second.
    public func nudge() {
        nudged = true
        sleeper?.cancel()
    }

    // MARK: Reading

    private func poll() async {
        var failures = 0
        while !Task.isCancelled {
            // Another read (the one after history arrives) may have found
            // the agent gone while this one waited.
            if case .gone = reading {
                poller = nil
                return
            }
            let read = await refresh()
            if Task.isCancelled { return }
            if case .gone = reading {
                poller = nil
                return
            }
            if read {
                failures = 0
                if wantsHistory { Task { await self.loadHistory() } }
            } else {
                failures += 1
            }
            let wait =
                read
                ? timing.poll : min(timing.slowestPoll, timing.poll * (1 << min(failures, 6)))
            await pause(wait)
        }
    }

    private func pause(_ duration: Duration) async {
        if nudged {
            nudged = false
            return
        }
        let sleeper = Task { _ = try? await Task.sleep(for: duration) }
        self.sleeper = sleeper
        await withTaskCancellationHandler {
            await sleeper.value
        } onCancel: {
            sleeper.cancel()
        }
        self.sleeper = nil
        nudged = false
    }

    /// Read the screen once and show it. False if it could not be read.
    @discardableResult
    public func refresh() async -> Bool {
        guard access.read else { return false }
        guard let api = api() else {
            reading = .stale(since: lastRead, why: "Not connected to the Mac.")
            return false
        }
        asked += 1
        let ticket = asked
        do {
            let reply = try await api.screen(agent: agentID, since: shown == nil ? nil : version)
            // Two reads may cross (the poll, and the one after an input):
            // the one asked for later wins.
            guard ticket > applied else { return true }
            applied = ticket
            apply(reply)
            return true
        } catch {
            guard ticket > applied else { return false }
            applied = ticket
            failed(CompanionError.from(error))
            return false
        }
    }

    private func apply(_ reply: AgentScreen) {
        if let text = reply.text, !reply.unchanged {
            shown = reply
            version = reply.version
            let drawn = ScreenText.display(text)
            if drawn != screenText { screenText = drawn }
            let colors = ScreenText.colors(reply.colors, of: text)
            if colors != screenColors { screenColors = colors }
        } else if var current = shown, reply.unchanged {
            // The same text; what goes with it may have moved on.
            current.epoch = reply.epoch
            current.screen = reply.screen
            current.status = reply.status
            current.needs = reply.needs
            current.turn = reply.turn
            current.inputRefused = reply.inputRefused
            if current != shown { shown = current }
        } else {
            // Unchanged from something this model no longer has.
            version = nil
            return
        }
        lastRead = timing.now()
        if reading != .live { reading = .live }
        if status != reply.status { status = reply.status }
        if needs != reply.needs { needs = reply.needs }
        markSeen(reply)
    }

    private func failed(_ error: CompanionError) {
        switch error.kind {
        case .agentNotFound, .notAnAgent:
            reading = .gone(error.localizedDescription)
        case .notFound:
            reading = .gone(
                "This Mac's Tempest doesn't show agents to the phone. Update Tempest on the Mac.")
        case .hostUnreachable:
            reading = .stale(
                since: lastRead,
                why: "The Mac can't reach \(host ?? "the machine this agent runs on").")
        default:
            reading = .stale(since: lastRead, why: error.localizedDescription)
        }
    }

    // MARK: History

    private static func settled(_ status: AgentStatus) -> Bool {
        status != .working && status != .needsInput
    }

    /// History is asked for when the agent is opened, when one of its
    /// turns ends while it is open, and when the user asks.
    private var wantsHistory: Bool {
        guard isInFront, let shown, history != .loading else { return false }
        guard let last = historyFor else { return true }
        return shown.turn != last.turn || (!last.settled && Self.settled(shown.status))
    }

    /// Ask for the history above the screen. It replaces what was there.
    public func loadHistory() async {
        guard access.read, history != .loading, let api = api() else { return }
        if shown == nil { await refresh() }
        guard let before = shown else { return }
        history = .loading
        historyFor = (before.turn, Self.settled(before.status))
        do {
            let reply = try await api.history(agent: agentID, lines: timing.historyLines)
            // The screen as it is once the history has arrived, so that
            // the two join where they overlap. Not once the agent is gone:
            // nothing asks after it again.
            if case .gone = reading {
                history = .none
                return
            }
            await refresh()
            let text = ScreenText.above(history: reply.text, screen: shown?.text ?? "")
            let drawn = ScreenText.display(text)
            if drawn != above { above = drawn }
            let colors = ScreenText.colors(reply.colors, of: text, from: reply.text)
            if colors != aboveColors { aboveColors = colors }
            history = .loaded(complete: reply.complete, truncated: reply.truncated)
        } catch {
            history = .failed(CompanionError.from(error).localizedDescription)
        }
    }

    // MARK: Seen

    /// Mark the turn of `reply` as seen, if it is a finished turn nobody
    /// has looked at and the screen that shows it is in front of the user
    /// now. The turn is the one the daemon read just before this screen,
    /// so a turn that ends after this read stays unseen.
    private func markSeen(_ reply: AgentScreen) {
        guard access.seen, isInFront, reply.status == .finishedUnseen, !seenInFlight,
            seenTurn.map({ reply.turn > $0 }) ?? true, let api = api()
        else { return }
        // After a failure, not on every read.
        if let seenFailedAt, timing.now().timeIntervalSince(seenFailedAt) < 5 { return }
        let turn = reply.turn
        seenInFlight = true
        Task {
            defer { seenInFlight = false }
            do {
                let reply = try await api.seen(agent: agentID, turn: turn)
                seenTurn = max(reply.seenTurn, turn)
                seenFailedAt = nil
                nudge()
            } catch {
                seenFailedAt = timing.now()
            }
        }
    }

    // MARK: Answering

    /// Why input would be refused now, as the daemon said with the screen.
    public var refusal: ErrorKind? { shown?.refusal }

    private var canAnswer: Bool {
        access.input && shown != nil && reading == .live && busy == nil
    }

    public var keyboard: Keyboard {
        guard access.input, shown != nil else { return .none }
        switch refusal {
        case nil: return .all
        case .shellInputOff: return .leavingShellMode
        default: return .none
        }
    }

    /// Whether `key` can be pressed just now.
    public func canPress(_ key: Key) -> Bool {
        guard canAnswer else { return false }
        switch keyboard {
        case .all: return true
        case .leavingShellMode: return key == .esc || key == .backspace || key == .ctrlC
        case .none: return false
        }
    }

    public var canInterrupt: Bool { canAnswer && keyboard != .none }

    /// Whether a message can be written at all. At a prompt it can be
    /// written but not sent: the daemon refuses it there.
    public var canWrite: Bool { access.input && refusal == nil }

    public var atPrompt: Bool { status == .needsInput }

    public var canSend: Bool {
        canAnswer && refusal == nil && !atPrompt && !message.isEmpty
    }

    /// The draft as it would be sent: Enter is pressed after it, so the
    /// line ends at its end are left off.
    private var message: String {
        var text = Substring(draft)
        while let last = text.last, last.isNewline { text = text.dropLast() }
        return text.allSatisfy(\.isWhitespace) ? "" : String(text)
    }

    public func send() async {
        guard canSend else { return }
        await begin(.send(message))
    }

    public func press(_ key: Key) async {
        guard canPress(key), let shown else { return }
        await begin(.key(key, screen: shown.screen))
    }

    public func interrupt() async {
        guard canInterrupt else { return }
        await begin(.interrupt)
    }

    /// Ask again after the input that got no answer, with its own id.
    public func retry() async {
        guard let pending = unanswered, busy == nil else { return }
        guard timing.now().timeIntervalSince(pending.firstTried) < timing.retryWindow else {
            unanswered = nil
            notice = .unanswered(pending.action, error: .unreachable, canRetry: false)
            return
        }
        await attempt(pending)
    }

    /// Send the draft with its lines joined into one, after the daemon
    /// said several lines cannot be sent safely.
    public func sendAsOneLine() async {
        draft = draft.split(whereSeparator: \.isNewline).joined(separator: " ")
        await send()
    }

    public func dismissNotice() {
        notice = nil
        unanswered = nil
    }

    /// A new thing the user did: a new request id, and the epoch of the
    /// screen they were looking at.
    private func begin(_ action: InputAction) async {
        guard let shown else { return }
        if case .send(let text) = action {
            let request = SendRequest(
                requestId: String(repeating: "0", count: 64), epoch: shown.epoch, text: text)
            if let size = try? JSONEncoder().encode(request).count, size > 16 * 1024 {
                notice = InputNotice(
                    title: "Too long to send from the phone",
                    detail: "A message can be about 16,000 characters. Nothing was typed.")
                return
            }
        }
        await attempt(
            Pending(
                id: timing.makeID(), action: action, epoch: shown.epoch,
                firstTried: timing.now()))
    }

    private func call(_ api: any AgentAPI, _ pending: Pending) async throws -> InputReply {
        switch pending.action {
        case .send(let text):
            try await api.send(
                agent: agentID,
                SendRequest(requestId: pending.id, epoch: pending.epoch, text: text))
        case .key(let key, let screen):
            try await api.press(
                agent: agentID,
                KeyRequest(requestId: pending.id, epoch: pending.epoch, screen: screen, key: key))
        case .interrupt:
            try await api.interrupt(
                agent: agentID, InterruptRequest(requestId: pending.id, epoch: pending.epoch))
        }
    }

    private func attempt(_ first: Pending) async {
        var pending = first
        switch pending.action {
        case .send: busy = .sending
        case .key(let key, _): busy = .pressing(key)
        case .interrupt: busy = .interrupting
        }
        notice = nil
        unanswered = nil
        defer { busy = nil }
        var triedAgain = false
        var reissued = false
        while true {
            let failure: CompanionError
            do {
                guard let api = api() else { throw CompanionError.unreachable }
                let reply = try await call(api, pending)
                done(pending, reply)
                // The screen the next key answers is the one after this.
                await refresh()
                nudge()
                return
            } catch {
                failure = CompanionError.from(error)
            }
            if failure.isNoAnswer {
                // It may have been carried out. Asking again with the same
                // id is safe; once by itself, then when the user says.
                pending.wentUnanswered = true
                if !triedAgain {
                    triedAgain = true
                    try? await Task.sleep(for: timing.retryDelay)
                    continue
                }
                unanswered = pending
                notice = .unanswered(pending.action, error: failure, canRetry: true)
                await refresh()
                return
            }
            if failure.kind == .epochChanged, !pending.wentUnanswered, !reissued {
                // The daemon restarted before this request reached it, so
                // nothing was typed. A message or an interrupt goes again
                // under the new epoch. A key does not: the screen it
                // answered was the old run's, and the user must see the
                // new one first.
                await refresh()
                if case .key = pending.action {
                } else if let epoch = shown?.epoch, epoch != pending.epoch {
                    reissued = true
                    pending = Pending(
                        id: timing.makeID(), action: pending.action, epoch: epoch,
                        firstTried: timing.now())
                    continue
                }
                notice = .refusal(failure, for: pending.action, host: host)
                return
            }
            notice = .refusal(
                failure, for: pending.action, retried: pending.wentUnanswered, host: host)
            // Whatever was refused, show the screen as it is now. Nothing
            // is sent again from here.
            await refresh()
            return
        }
    }

    private func done(_ pending: Pending, _ reply: InputReply) {
        switch pending.action {
        case .send(let text):
            // Only if it is still what is in the box.
            if message == text { draft = "" }
            feel(.sent)
        case .interrupt:
            feel(.interrupted)
            if reply.stopped == false {
                notice = InputNotice(
                    title: "Still working",
                    detail: "Esc was pressed, but the agent still says it is working.")
            }
        case .key(.ctrlC, _):
            feel(.interrupted)
        case .key:
            break
        }
    }

    private func feel(_ what: Felt.What) {
        felt = Felt(what: what, count: (felt?.count ?? 0) + 1)
    }
}

#if DEBUG
    extension AgentScreenModel {
        /// For screenshots of a refusal (`-TempestDebugSend`): sends the
        /// draft even at a prompt, where the reply box would not, so that
        /// the daemon's own refusal is what is shown.
        public func debugSendAnyway() async {
            guard access.input, shown != nil, busy == nil, !draft.isEmpty else { return }
            await begin(.send(draft))
        }
    }
#endif
