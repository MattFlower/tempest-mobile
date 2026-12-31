import Observation

/// The optional lock on opening the app: when it asks for Face ID, Touch ID
/// or the passcode, and when the app's screens are covered.
///
/// It is about who may look at the app's screens, and nothing else. The
/// keys that prove this phone to a Mac are not tied to it (they work
/// whenever the phone is unlocked), and it encrypts nothing.
///
/// No LocalAuthentication here: asking is handed in, so that the timing and
/// the states are tested without a face.
@MainActor
@Observable
public final class AppLock {
    /// How a question to the system ended.
    public enum Answer: Sendable, Equatable {
        case passed
        /// The user, or the system (the app went away), called it off.
        case cancelled
        case failed(String)
        /// The phone has no passcode, so there is nothing to ask for.
        case noPasscode
    }

    public enum State: Sendable, Equatable {
        case open
        /// Waiting for the user, who may ask again. With a reason when the
        /// last question failed.
        case locked(String?)
        case asking
    }

    /// How long the app may be away before it asks again: a minute. Long
    /// enough to copy something from another app and come back without being
    /// asked; short enough that a phone put down unlocked does not leave the
    /// app open to the next person for long.
    public static let grace: Duration = .seconds(60)

    /// Whether the user has turned the lock on.
    public private(set) var isOn: Bool
    public private(set) var state: State
    /// Why the setting could not be changed, or was turned off.
    public private(set) var settingNote: String?
    /// The setting is being changed: a question is up.
    public private(set) var isChanging = false
    /// Whether the app is in front. While it is not, the system may be
    /// taking the picture the app switcher shows.
    private var isActive = false

    @ObservationIgnored private var awaySince: ContinuousClock.Instant?
    /// Ask by itself once each time the app is opened, never again after
    /// the user has called a question off: the question itself takes the
    /// app out of front and back, and would come up for ever.
    @ObservationIgnored private var asksItself = true
    /// The question being waited for. One that was overtaken (the app left
    /// while it was up) opens nothing.
    @ObservationIgnored private var question = 0

    @ObservationIgnored private let grace: Duration
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private let ask: @MainActor (String) async -> Answer
    @ObservationIgnored private let save: @MainActor (Bool) -> Void

    /// `isOn` is the kept setting and `save` keeps it. The clock runs while
    /// the phone sleeps, and setting the time of day does not move it.
    public init(
        isOn: Bool, grace: Duration = AppLock.grace,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
        save: @escaping @MainActor (Bool) -> Void,
        ask: @escaping @MainActor (String) async -> Answer
    ) {
        self.isOn = isOn
        self.grace = grace
        self.now = now
        self.save = save
        self.ask = ask
        // Opened afresh, it always asks.
        state = isOn ? .locked(nil) : .open
    }

    public var isLocked: Bool { state != .open }

    /// Whether the app's screens are covered: locked, or out of front, where
    /// the app switcher would show them.
    public var isCovered: Bool { isOn && (isLocked || !isActive) }

    // MARK: The app comes and goes

    /// The app is in front, or back in front after a system dialog.
    public func becameActive() {
        if isOn, state == .open, let awaySince, now() - awaySince >= grace {
            state = .locked(nil)
        }
        awaySince = nil
        isActive = true
        if case .locked = state, asksItself {
            asksItself = false
            Task { await unlock() }
        }
    }

    /// The app is out of front: the app switcher, a call, Notification
    /// Centre, or the question itself.
    public func becameInactive() { isActive = false }

    /// The app has left the screen. The time away starts here.
    public func enteredBackground() {
        isActive = false
        guard isOn else { return }
        asksItself = true
        if state == .open {
            if awaySince == nil { awaySince = now() }
        } else {
            question += 1
            state = .locked(nil)
        }
    }

    // MARK: Asking

    /// Ask, and open if the answer is right.
    public func unlock() async {
        guard case .locked = state else { return }
        state = .asking
        question += 1
        let asked = question
        let answer = await ask("Unlock Tempest")
        guard asked == question, state == .asking else { return }
        switch answer {
        case .passed: state = .open
        case .cancelled: state = .locked(nil)
        case .failed(let why): state = .locked(why)
        case .noPasscode:
            // Taking the passcode off needed the passcode, so whoever did
            // could have answered this. Staying locked would lock the owner
            // out for good.
            state = .open
            set(false)
            settingNote =
                "The app lock was turned off, because this device no longer has a passcode."
        }
    }

    /// Turn the lock on or off. Either way the system asks first: on, so
    /// that it is known to work; off, so that somebody handed the open app
    /// cannot take it off.
    public func turn(on: Bool) async {
        guard on != isOn, !isChanging else { return }
        isChanging = true
        settingNote = nil
        defer { isChanging = false }
        switch await ask(on ? "Turn on the app lock" : "Turn off the app lock") {
        case .passed: set(on)
        case .cancelled: break
        case .failed(let why): settingNote = why
        case .noPasscode:
            if on {
                settingNote = "Set a passcode for this device first, in the Settings app."
            } else {
                set(false)
            }
        }
    }

    private func set(_ on: Bool) {
        isOn = on
        awaySince = nil
        save(on)
    }
}
