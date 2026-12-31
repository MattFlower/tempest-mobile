import SwiftUI
import TempestKit

@main
struct TempestApp: App {
    @State private var app: AppModel
    @State private var navigator: Navigator
    @State private var lock: AppLock
    private let cover: LockCover

    init() {
        let app = AppModel()
        let lock = AppLock(
            isOn: UserDefaults.standard.bool(forKey: "AppLock"),
            save: { UserDefaults.standard.set($0, forKey: "AppLock") },
            ask: { await LockAsking.ask($0) })
        _app = State(initialValue: app)
        _navigator = State(
            initialValue: Navigator(
                knows: { id in app.connections.contains { $0.id == id } },
                show: { if app.selectedID != $0 { app.selectedID = $0 } }))
        _lock = State(initialValue: lock)
        cover = LockCover(lock: lock)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .background(LockCoverAnchor(cover: cover))
                .environment(app)
                .environment(navigator)
                .environment(lock)
                .tint(Palette.blue)
        }
        .commands { AppCommands(app: app, navigator: navigator, lock: lock) }
    }
}
