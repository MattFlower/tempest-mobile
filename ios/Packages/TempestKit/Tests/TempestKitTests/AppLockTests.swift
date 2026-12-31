import Testing

@testable import TempestKit

/// The lock's timing and states, with a clock and an answer the test sets.
@MainActor
struct AppLockTests {
    @MainActor
    final class Phone {
        var now = ContinuousClock.now
        var answer: AppLock.Answer = .passed
        var asked: [String] = []
        var saved: [Bool] = []
        /// Runs while the question is up.
        var during: (() -> Void)?

        func lock(on: Bool) -> AppLock {
            AppLock(
                isOn: on, now: { self.now }, save: { self.saved.append($0) },
                ask: { reason in
                    self.asked.append(reason)
                    self.during?()
                    return self.answer
                })
        }
    }

    /// Let the question `becameActive` asks by itself be answered.
    static func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    static func opened(_ phone: Phone) async -> AppLock {
        let lock = phone.lock(on: true)
        lock.becameActive()
        await settle()
        return lock
    }

    @Test func offItNeverAsksNorCovers() async {
        let phone = Phone()
        let lock = phone.lock(on: false)
        #expect(!lock.isCovered)
        lock.becameActive()
        lock.becameInactive()
        #expect(!lock.isCovered, "the app switcher shows the app as it is")
        lock.enteredBackground()
        phone.now += .seconds(9999)
        lock.becameActive()
        await Self.settle()
        #expect(lock.state == .open && phone.asked.isEmpty)
    }

    @Test func aFreshStartIsCoveredAndAsksOnce() async {
        let phone = Phone()
        let lock = phone.lock(on: true)
        #expect(lock.isLocked && lock.isCovered, "covered before the first frame")
        lock.becameActive()
        await Self.settle()
        #expect(phone.asked.count == 1)
        #expect(lock.state == .open && !lock.isCovered)
    }

    @Test func aShortTimeAwayDoesNotAsk() async {
        let phone = Phone()
        let lock = await Self.opened(phone)
        lock.becameInactive()
        #expect(lock.isCovered && !lock.isLocked, "covered in the app switcher")
        lock.enteredBackground()
        phone.now += .seconds(59)
        #expect(lock.isCovered)
        lock.becameActive()
        await Self.settle()
        #expect(!lock.isCovered && phone.asked.count == 1)
    }

    @Test func aMinuteAwayAsks() async {
        let phone = Phone()
        let lock = await Self.opened(phone)
        phone.answer = .cancelled
        lock.becameInactive()
        lock.enteredBackground()
        phone.now += .seconds(60)
        lock.becameActive()
        #expect(lock.isCovered, "never a glimpse before the question")
        await Self.settle()
        #expect(phone.asked.count == 2)
        #expect(lock.state == .locked(nil) && lock.isCovered)
    }

    @Test func timeOutOfFrontButOnScreenIsNotTimeAway() async {
        let phone = Phone()
        let lock = await Self.opened(phone)
        lock.becameInactive()  // Notification Centre, or a call's banner.
        phone.now += .seconds(600)
        lock.becameActive()
        await Self.settle()
        #expect(!lock.isCovered && phone.asked.count == 1)
    }

    @Test func eachTimeAwayIsCountedByItself() async {
        let phone = Phone()
        let lock = await Self.opened(phone)
        for _ in 0..<3 {
            lock.enteredBackground()
            phone.now += .seconds(40)
            lock.becameActive()
        }
        await Self.settle()
        #expect(!lock.isLocked && phone.asked.count == 1)
    }

    @Test func aQuestionCalledOffIsNotAskedAgainByItself() async {
        let phone = Phone()
        phone.answer = .cancelled
        let lock = phone.lock(on: true)
        // The question takes the app out of front and back again.
        phone.during = { lock.becameInactive() }
        lock.becameActive()
        await Self.settle()
        lock.becameActive()
        await Self.settle()
        #expect(phone.asked.count == 1, "or it would come up for ever")
        #expect(lock.state == .locked(nil) && lock.isCovered)
        // The button asks again.
        phone.answer = .passed
        await lock.unlock()
        #expect(phone.asked.count == 2 && lock.state == .open)
        #expect(lock.isCovered, "until the question has left the screen")
        lock.becameActive()
        #expect(!lock.isCovered)
    }

    @Test func comingBackAfterLeavingItLockedAsksAgain() async {
        let phone = Phone()
        phone.answer = .cancelled
        let lock = phone.lock(on: true)
        lock.becameActive()
        await Self.settle()
        lock.enteredBackground()
        lock.becameActive()
        await Self.settle()
        #expect(phone.asked.count == 2)
    }

    @Test func aFailureSaysWhyAndStaysLocked() async {
        let phone = Phone()
        phone.answer = .failed("Face ID did not match.")
        let lock = phone.lock(on: true)
        lock.becameActive()
        await Self.settle()
        #expect(lock.state == .locked("Face ID did not match."))
    }

    @Test func anAnswerThatCameAfterTheAppLeftOpensNothing() async {
        let phone = Phone()
        let lock = phone.lock(on: true)
        phone.during = { lock.enteredBackground() }
        lock.becameActive()
        await Self.settle()
        #expect(lock.state == .locked(nil), "passed, but for a question that was over")
        phone.during = nil
        lock.becameActive()
        await Self.settle()
        #expect(phone.asked.count == 2 && lock.state == .open)
    }

    @Test func turningItOnAndOffBothAsk() async {
        let phone = Phone()
        let lock = phone.lock(on: false)
        lock.becameActive()
        phone.answer = .cancelled
        await lock.turn(on: true)
        #expect(!lock.isOn && phone.saved.isEmpty)
        phone.answer = .passed
        await lock.turn(on: true)
        #expect(lock.isOn && !lock.isCovered && phone.saved == [true], "on, and still open")
        phone.answer = .failed("No match.")
        await lock.turn(on: false)
        #expect(lock.isOn && lock.settingNote == "No match.")
        phone.answer = .passed
        await lock.turn(on: false)
        #expect(!lock.isOn && phone.saved == [true, false] && lock.settingNote == nil)
        #expect(phone.asked.count == 4)
    }

    @Test func withNoPasscodeItCannotBeTurnedOnNorLockTheOwnerOut() async {
        let phone = Phone()
        phone.answer = .noPasscode
        let off = phone.lock(on: false)
        await off.turn(on: true)
        #expect(!off.isOn && off.settingNote != nil)
        let on = phone.lock(on: true)
        on.becameActive()
        await Self.settle()
        #expect(!on.isOn && !on.isCovered && phone.saved == [false])
        #expect(on.settingNote != nil, "the setting says why it is off")
    }
}
