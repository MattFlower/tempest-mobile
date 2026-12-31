import Foundation
import Testing

@testable import TempestKit

/// What a hardware keyboard types. The expected bytes are those of the
/// desktop's own tests for the same keys (tempest3 `tempest-term/src/keys.rs`).
struct HardwareKeyTests {
    static func typed(
        _ code: HardwareKey.Code, _ modifiers: HardwareKey.Modifiers = [],
        in mode: HardwareKey.Mode = HardwareKey.Mode()
    ) -> String? {
        guard case .type(let bytes) = HardwareKey(code, modifiers).meaning(in: mode) else {
            return nil
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @Test func plainTypingIsLeftToTheKeyboard() {
        #expect(HardwareKey(.character("a")).meaning() == .leave)
        #expect(HardwareKey(.character("a"), .shift).meaning() == .leave)
    }

    @Test func controlMakesControlCharacters() {
        #expect(Self.typed(.character("c"), .control) == "\u{03}")
        #expect(Self.typed(.character("C"), [.control, .shift]) == "\u{03}")
        #expect(Self.typed(.character("["), .control) == "\u{1b}")
        #expect(Self.typed(.character(" "), .control) == "\0")
        #expect(Self.typed(.character("/"), .control) == "\u{1f}")
        #expect(Self.typed(.character("x"), [.control, .option]) == "\u{1b}\u{18}")
        #expect(HardwareKey(.character("1"), .control).meaning() == .leave)
        #expect(HardwareKey(.character("é"), .control).meaning() == .leave)
    }

    @Test func optionIsMeta() {
        #expect(Self.typed(.character("b"), .option) == "\u{1b}b")
        #expect(Self.typed(.character("b"), [.option, .shift]) == "\u{1b}B")
        #expect(Self.typed(.character("."), .option) == "\u{1b}.")
        #expect(Self.typed(.backspace, .option) == "\u{1b}\u{7f}")
        #expect(Self.typed(.enter, .option) == "\u{1b}\r")
    }

    @Test func editingKeys() {
        #expect(Self.typed(.enter) == "\r")
        #expect(Self.typed(.backspace) == "\u{7f}")
        #expect(Self.typed(.escape) == "\u{1b}")
        #expect(Self.typed(.tab) == "\t")
        #expect(Self.typed(.tab, .shift) == "\u{1b}[Z")
        #expect(Self.typed(.enter, .shift) == "\r")
        #expect(Self.typed(.backspace, .control) == "\u{08}")
        #expect(Self.typed(.delete) == "\u{1b}[3~")
        #expect(Self.typed(.insert) == "\u{1b}[2~")
        #expect(Self.typed(.pageUp) == "\u{1b}[5~")
        #expect(Self.typed(.pageDown, .control) == "\u{1b}[6;5~")
    }

    @Test func arrowsFollowTheCursorModeAndModifiers() {
        let application = HardwareKey.Mode(applicationCursor: true)
        #expect(Self.typed(.up) == "\u{1b}[A")
        #expect(Self.typed(.up, in: application) == "\u{1b}OA")
        #expect(Self.typed(.right, .control) == "\u{1b}[1;5C")
        #expect(Self.typed(.left, .option, in: application) == "\u{1b}[1;3D")
        #expect(Self.typed(.home) == "\u{1b}[H")
        #expect(Self.typed(.end, in: application) == "\u{1b}OF")
    }

    @Test func functionKeys() {
        #expect(Self.typed(.function(1)) == "\u{1b}OP")
        #expect(Self.typed(.function(4), .shift) == "\u{1b}[1;2S")
        #expect(Self.typed(.function(5)) == "\u{1b}[15~")
        #expect(Self.typed(.function(12)) == "\u{1b}[24~")
        #expect(HardwareKey(.function(13)).meaning() == .leave)
    }

    @Test func disambiguatedAsTheKittyProtocolSpellsThem() {
        let kitty = HardwareKey.Mode(disambiguate: true)
        #expect(Self.typed(.enter, .shift, in: kitty) == "\u{1b}[13;2u")
        #expect(Self.typed(.escape, in: kitty) == "\u{1b}[27u")
        #expect(Self.typed(.tab, .control, in: kitty) == "\u{1b}[9;5u")
        #expect(Self.typed(.backspace, .option, in: kitty) == "\u{1b}[127;3u")
        #expect(Self.typed(.character("c"), .control, in: kitty) == "\u{1b}[99;5u")
        #expect(Self.typed(.character("i"), .control, in: kitty) == "\u{1b}[105;5u")
        #expect(Self.typed(.character("A"), [.control, .shift], in: kitty) == "\u{1b}[97;6u")
        #expect(Self.typed(.character(" "), .control, in: kitty) == "\u{1b}[32;5u")
        // Left as they were.
        #expect(Self.typed(.enter, in: kitty) == "\r")
        #expect(Self.typed(.backspace, in: kitty) == "\u{7f}")
        #expect(HardwareKey(.character("a"), .shift).meaning(in: kitty) == .leave)
        #expect(Self.typed(.tab, in: kitty) == "\t")
        #expect(Self.typed(.up, .control, in: kitty) == "\u{1b}[1;5A")
        #expect(Self.typed(.function(5), in: kitty) == "\u{1b}[15~")
    }

    @Test func commandIsTheAppsButForThePeriodThatIsEscape() {
        #expect(HardwareKey(.character("c"), .command).meaning() == .leave)
        #expect(HardwareKey(.left, .command).meaning() == .leave)
        #expect(Self.typed(.character("."), .command) == "\u{1b}")
        #expect(HardwareKey(.character("."), [.command, .shift]).meaning() == .leave)
        #expect(
            Self.typed(.character("."), .command, in: .init(disambiguate: true)) == "\u{1b}[27u")
    }

    @Test func shiftWithThePagingKeysScrolls() {
        #expect(HardwareKey(.pageUp, .shift).meaning() == .scroll(.pageUp))
        #expect(HardwareKey(.pageDown, .shift).meaning() == .scroll(.pageDown))
        #expect(HardwareKey(.home, .shift).meaning() == .scroll(.top))
        #expect(HardwareKey(.end, .shift).meaning() == .scroll(.bottom))
        #expect(Self.typed(.pageUp, [.shift, .control]) == "\u{1b}[5;6~", "with more, a key")
    }

    @Test func onlyMovingAndDeletingRepeat() {
        for code in [HardwareKey.Code.left, .up, .backspace, .delete, .pageDown] {
            #expect(HardwareKey(code).repeats)
        }
        for key in [
            HardwareKey(.escape), HardwareKey(.enter), HardwareKey(.enter, .shift),
            HardwareKey(.character("c"), .control), HardwareKey(.character("."), .command),
        ] {
            #expect(!key.repeats)
        }
    }
}
