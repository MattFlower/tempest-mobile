import SwiftUI
import TempestKit

/// The ⌘ shortcuts for moving about, with the desktop's keys where it has
/// them. Holding ⌘ lists them, and on an iPad they are in the menu bar.
/// Sending a message (⌘⏎) is the send button's own.
struct AppCommands: Commands {
    let app: AppModel
    let navigator: Navigator
    let lock: AppLock
    let starts: Starts

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Agent or Worktree…", systemImage: "plus") {
                if let mac = app.selected?.id { starts.open(on: mac) }
            }
            .keyboardShortcut("n")
            .disabled(
                lock.isCovered || navigator.sheet != nil
                    || app.selected.flatMap { starts.model(for: $0.id) }?.access.any != true)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gear") { navigator.sheet = .settings }
                .keyboardShortcut(",")
                .disabled(lock.isCovered)
        }
        CommandMenu("Go") {
            Button("Next That Needs You", systemImage: "bell.badge") {
                inList { navigator.nextNeedingYou(in: $0, on: $1) }
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(cannotMove)
            Button("Next in the List", systemImage: "chevron.down") {
                inList { navigator.step(.next, in: $0, on: $1) }
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(cannotMove)
            Button("Previous in the List", systemImage: "chevron.up") {
                inList { navigator.step(.previous, in: $0, on: $1) }
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(cannotMove)
            Divider()
            Button("Live Terminal or Text", systemImage: "terminal") { navigator.toggleLive() }
                .keyboardShortcut("l")
                .disabled(
                    cannotMove || !navigator.canToggleLive
                        || !(app.selected?.terminalAccess.stream ?? false))
        }
    }

    /// Nothing moves under the lock, under a sheet, or while there is no
    /// list to move in.
    private var cannotMove: Bool {
        lock.isCovered || navigator.sheet != nil || !(app.selected?.isConnected ?? false)
    }

    private func inList(_ move: (AgentListModel, String) -> Void) {
        guard let connection = app.selected, connection.isConnected else { return }
        move(connection.list, connection.id)
    }
}
