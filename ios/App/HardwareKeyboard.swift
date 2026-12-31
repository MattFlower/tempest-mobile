import GameController
import Observation
import TempestKit
import UIKit

/// Whether a hardware keyboard is attached. UIKit does not say; the
/// GameController framework does, for every keyboard.
@MainActor
@Observable
final class HardwareKeyboard {
    static let shared = HardwareKeyboard()

    private(set) var isAttached = GCKeyboard.coalesced != nil
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private init() {
        #if DEBUG
            // For screenshots: the Simulator always has the Mac's keyboard.
            if let forced = launchArgument("TempestHardwareKeyboard") {
                isAttached = forced == "YES"
                return
            }
        #endif
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.isAttached = GCKeyboard.coalesced != nil }
                })
        }
    }
}

extension HardwareKey {
    /// A key as UIKit reports it; nil for one that types nothing here
    /// (a modifier by itself, volume).
    @MainActor
    init?(_ key: UIKey) {
        var modifiers: Modifiers = []
        if key.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if key.modifierFlags.contains(.alternate) { modifiers.insert(.option) }
        if key.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if key.modifierFlags.contains(.command) { modifiers.insert(.command) }
        let code: Code
        switch key.keyCode {
        // The system makes ⌘. into Esc: with the period's own code, no
        // modifiers, and Esc for its characters.
        case _ where key.charactersIgnoringModifiers == UIKeyCommand.inputEscape: code = .escape
        case .keyboardReturnOrEnter, .keypadEnter: code = .enter
        case .keyboardTab: code = .tab
        case .keyboardDeleteOrBackspace: code = .backspace
        case .keyboardEscape: code = .escape
        case .keyboardUpArrow: code = .up
        case .keyboardDownArrow: code = .down
        case .keyboardLeftArrow: code = .left
        case .keyboardRightArrow: code = .right
        case .keyboardHome: code = .home
        case .keyboardEnd: code = .end
        case .keyboardInsert: code = .insert
        case .keyboardDeleteForward: code = .delete
        case .keyboardPageUp: code = .pageUp
        case .keyboardPageDown: code = .pageDown
        case .keyboardF1: code = .function(1)
        case .keyboardF2: code = .function(2)
        case .keyboardF3: code = .function(3)
        case .keyboardF4: code = .function(4)
        case .keyboardF5: code = .function(5)
        case .keyboardF6: code = .function(6)
        case .keyboardF7: code = .function(7)
        case .keyboardF8: code = .function(8)
        case .keyboardF9: code = .function(9)
        case .keyboardF10: code = .function(10)
        case .keyboardF11: code = .function(11)
        case .keyboardF12: code = .function(12)
        default:
            guard key.charactersIgnoringModifiers.count == 1,
                let character = key.charactersIgnoringModifiers.first
            else { return nil }
            code = .character(character)
        }
        self.init(code, modifiers)
    }
}
