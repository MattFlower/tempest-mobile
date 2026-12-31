import SwiftUI
import TempestKit

@main
struct TempestApp: App {
    @State private var app: AppModel
    @State private var navigator: Navigator

    init() {
        let app = AppModel()
        _app = State(initialValue: app)
        _navigator = State(
            initialValue: Navigator(
                knows: { id in app.connections.contains { $0.id == id } },
                show: { if app.selectedID != $0 { app.selectedID = $0 } }))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(navigator)
                .tint(Palette.blue)
        }
        .commands { AppCommands(app: app, navigator: navigator) }
    }
}
