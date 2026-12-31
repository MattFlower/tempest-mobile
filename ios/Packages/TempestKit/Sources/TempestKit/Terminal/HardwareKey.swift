import Foundation

/// A key pressed on a hardware keyboard, and what it types into a terminal.
///
/// The bytes are the desktop's for the same key (tempest3
/// `crates/tempest-term/src/keys.rs`), so that a program hears the same
/// thing from an iPad's keyboard as from the Mac's. Plain typing is not
/// here: it arrives as text, which is also how composed characters do.
public struct HardwareKey: Sendable, Hashable {
    public enum Code: Sendable, Hashable {
        /// A key that types something, by what it types with no modifier.
        case character(Character)
        case enter
        case tab
        case backspace
        case escape
        case up
        case down
        case left
        case right
        case home
        case end
        case insert
        case delete
        case pageUp
        case pageDown
        /// F1 to F12.
        case function(Int)
    }

    public struct Modifiers: OptionSet, Sendable, Hashable {
        public var rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let shift = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let control = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// What the terminal's program has asked of the keyboard.
    public struct Mode: Sendable, Hashable {
        /// DECCKM: the arrows, Home and End send `ESC O` rather than `ESC [`.
        public var applicationCursor: Bool
        /// The kitty protocol's "disambiguate escape codes", which tells
        /// Shift-Enter from Enter and Ctrl-I from Tab. The desktop knows
        /// none of the protocol's other modes, and nor does this.
        public var disambiguate: Bool

        public init(applicationCursor: Bool = false, disambiguate: Bool = false) {
            self.applicationCursor = applicationCursor
            self.disambiguate = disambiguate
        }
    }

    public enum Scroll: Sendable, Hashable {
        case pageUp
        case pageDown
        case top
        case bottom
    }

    public enum Meaning: Sendable, Hashable {
        /// Type these bytes.
        case type(Data)
        /// Scroll through what is above the screen; the program is told
        /// nothing.
        case scroll(Scroll)
        /// Not the terminal's: text for the keyboard to compose, or one of
        /// the app's ⌘ shortcuts.
        case leave
    }

    public var code: Code
    public var modifiers: Modifiers

    public init(_ code: Code, _ modifiers: Modifiers = []) {
        self.code = code
        self.modifiers = modifiers
    }

    /// Whether holding the key down presses it again and again: those that
    /// move or delete. Never Esc, Enter or a control character, which can
    /// stop an agent or run something.
    public var repeats: Bool {
        switch code {
        case .up, .down, .left, .right, .backspace, .delete, .pageUp, .pageDown: true
        default: false
        }
    }

    public func meaning(in mode: Mode = Mode()) -> Meaning {
        if modifiers.contains(.command) {
            // ⌘. is Esc on every iPad keyboard, and the only one on those
            // with no Esc key. (iPadOS turns it into Esc before it gets
            // here; this is for a system that doesn't.)
            guard code == .character("."), modifiers == .command else { return .leave }
            return HardwareKey(.escape).meaning(in: mode)
        }
        // Shift with the paging keys reads what is above the screen.
        if modifiers == .shift {
            switch code {
            case .pageUp: return .scroll(.pageUp)
            case .pageDown: return .scroll(.pageDown)
            case .home: return .scroll(.top)
            case .end: return .scroll(.bottom)
            default: break
            }
        }
        let bytes = (mode.disambiguate ? disambiguated : nil) ?? legacy(mode.applicationCursor)
        return bytes.map { .type(Data($0)) } ?? .leave
    }

    /// The xterm modifier parameter: 1 + shift (1) + option (2) + control (4).
    private var parameter: Int { 1 + modifiers.intersection([.shift, .option, .control]).rawValue }

    private func letter(_ letter: Character, application: Bool) -> [UInt8] {
        let bytes =
            parameter > 1
            ? "\u{1b}[1;\(parameter)\(letter)" : "\u{1b}\(application ? "O" : "[")\(letter)"
        return Array(bytes.utf8)
    }

    private func tilde(_ number: Int) -> [UInt8] {
        Array((parameter > 1 ? "\u{1b}[\(number);\(parameter)~" : "\u{1b}[\(number)~").utf8)
    }

    /// As the kitty protocol's first mode spells it; nil for a key that
    /// mode leaves alone.
    private var disambiguated: [UInt8]? {
        let number: UInt32
        switch code {
        case .escape: number = 27
        case .enter where !modifiers.isEmpty: number = 13
        case .tab where !modifiers.isEmpty: number = 9
        case .backspace where !modifiers.isEmpty: number = 127
        case .character(let character):
            guard !modifiers.isDisjoint(with: [.control, .option]),
                let scalar = character.lowercased().unicodeScalars.first
            else { return nil }
            number = scalar.value
        default: return nil
        }
        return Array((parameter > 1 ? "\u{1b}[\(number);\(parameter)u" : "\u{1b}[\(number)u").utf8)
    }

    private func legacy(_ application: Bool) -> [UInt8]? {
        /// Option is Meta: Esc, then the key.
        func meta(_ bytes: [UInt8]) -> [UInt8] {
            modifiers.contains(.option) ? [0x1b] + bytes : bytes
        }
        switch code {
        case .enter: return meta([0x0d])
        case .tab: return modifiers.contains(.shift) ? Array("\u{1b}[Z".utf8) : meta([0x09])
        case .backspace: return meta([modifiers.contains(.control) ? 0x08 : 0x7f])
        case .escape: return meta([0x1b])
        case .up: return letter("A", application: application)
        case .down: return letter("B", application: application)
        case .right: return letter("C", application: application)
        case .left: return letter("D", application: application)
        case .home: return letter("H", application: application)
        case .end: return letter("F", application: application)
        case .insert: return tilde(2)
        case .delete: return tilde(3)
        case .pageUp: return tilde(5)
        case .pageDown: return tilde(6)
        case .function(let number):
            switch number {
            case 1...4:
                return letter(["P", "Q", "R", "S"][number - 1], application: true)
            case 5...12:
                return tilde([15, 17, 18, 19, 20, 21, 23, 24][number - 5])
            default: return nil
            }
        case .character(let character):
            if modifiers.contains(.control) {
                return Self.control(character).map { meta([$0]) }
            }
            guard modifiers.contains(.option) else { return nil }
            let key = modifiers.contains(.shift) ? character.uppercased() : String(character)
            return meta(Array(key.utf8))
        }
    }

    /// The control character a key makes with Ctrl; nil if it makes none.
    private static func control(_ character: Character) -> UInt8? {
        switch character {
        case " ", "@", "2": return 0x00
        case "[", "3": return 0x1b
        case "\\", "4": return 0x1c
        case "]", "5": return 0x1d
        case "^", "6": return 0x1e
        case "_", "-", "7", "/": return 0x1f
        case "8", "?": return 0x7f
        default:
            guard let ascii = Character(character.lowercased()).asciiValue,
                (0x61...0x7a).contains(ascii)
            else { return nil }
            return ascii - 0x60
        }
    }
}
