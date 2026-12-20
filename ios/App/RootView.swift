import SwiftUI
import TempestKit

/// The chosen Mac's list, or how to pair the first one. With more than one
/// Mac, the title is a menu that switches between them.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing = false
    @State private var managing = false
    @State private var path: [ItemRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let connection = app.selected {
                    MacView(connection: connection)
                        .toolbarTitleMenu { macMenu }
                        .toolbar {
                            Menu("Macs", systemImage: "desktopcomputer") { macMenu }
                        }
                } else {
                    ContentUnavailableView {
                        Label("No Macs paired", systemImage: "desktopcomputer")
                    } description: {
                        Text(
                            "In Tempest on your Mac, open Settings → Phone, turn it on, and show the pairing QR code."
                        )
                    } actions: {
                        Button("Pair a Mac") { pairing = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .navigationTitle("Tempest")
                }
            }
            .navigationDestination(for: ItemRoute.self) { route in
                ItemView(connection: app.connections.first { $0.id == route.mac }, route: route)
            }
            .safeAreaInset(edge: .bottom) {
                if let error = app.storeError {
                    Text(error).font(.footnote).foregroundStyle(.red).padding()
                }
            }
        }
        .sheet(isPresented: $pairing) { PairingView() }
        .sheet(isPresented: $managing) { MacsView(pairing: $pairing) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: app.becameActive()
            case .background: app.wentToBackground()
            default: break
            }
        }
        .onChange(of: app.selected?.id) { path = [] }
        .onChange(of: app.selected?.isConnected, initial: true) { openAgentFromLaunchArgument() }
        .onChange(of: app.selected?.list.allItems.count) { openAgentFromLaunchArgument() }
        .onAppear(perform: openFromLaunchArgument)
    }

    /// Every Mac, to switch to, with whether it is connected.
    @ViewBuilder private var macMenu: some View {
        Section {
            ForEach(app.connections) { connection in
                Button {
                    app.selectedID = connection.id
                } label: {
                    Label {
                        Text(connection.mac.name)
                        Text(connection.isConnected ? "Connected" : "Not connected")
                    } icon: {
                        Image(
                            systemName: connection.id == app.selected?.id
                                ? "checkmark" : "desktopcomputer")
                    }
                }
            }
        }
        Section {
            Button("Pair a Mac…", systemImage: "plus") { pairing = true }
            Button("Paired Macs…", systemImage: "list.bullet") { managing = true }
        }
    }

    /// Debug builds only, for screenshots: `-TempestOpenAgent <label or id>`
    /// opens that agent once the list has it.
    private func openAgentFromLaunchArgument() {
        #if DEBUG
            guard path.isEmpty,
                let wanted = UserDefaults.standard.string(forKey: "TempestOpenAgent"),
                let connection = app.selected, connection.isConnected,
                let item = connection.list.allItems.first(where: {
                    $0.id == wanted || $0.label == wanted
                })
            else { return }
            // `-TempestOpenLive YES`: an agent's live terminal, not its screen.
            path =
                item.isAgent && UserDefaults.standard.bool(forKey: "TempestOpenLive")
                ? [ItemRoute(mac: connection.id, liveAgent: item.id)]
                : [ItemRoute(mac: connection.id, item: item)]
        #endif
    }

    /// Debug builds only, for the Simulator (which has no camera) and its
    /// screenshots: `-TempestPairingCode '<json>'` or `-TempestOpenPairing YES`
    /// opens pairing straight away; `-TempestOpenMac YES` shows the first
    /// Mac.
    private func openFromLaunchArgument() {
        #if DEBUG
            let defaults = UserDefaults.standard
            if launchArgument("TempestPairingCode") != nil
                || defaults.bool(forKey: "TempestOpenPairing")
            {
                pairing = true
            } else if defaults.bool(forKey: "TempestOpenMac"), let first = app.connections.first {
                app.selectedID = first.id
            }
        #endif
    }
}

/// The paired Macs, to see how each is connected and to remove one.
private struct MacsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Binding var pairing: Bool
    @State private var removing: MacConnection?

    var body: some View {
        NavigationStack {
            List {
                ForEach(app.connections) { connection in
                    Button {
                        app.selectedID = connection.id
                        dismiss()
                    } label: {
                        MacRow(
                            connection: connection, selected: connection.id == app.selected?.id)
                    }
                    .tint(.primary)
                    .swipeActions {
                        Button("Remove", role: .destructive) { removing = connection }
                    }
                }
            }
            .navigationTitle("Paired Macs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Pair a Mac", systemImage: "plus") {
                        dismiss()
                        pairing = true
                    }
                }
            }
            .confirmationDialog(
                "Remove \(removing?.mac.name ?? "this Mac")?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    if let removing { app.remove(removing) }
                }
            } message: {
                Text(
                    "This phone forgets the Mac and deletes its key. To finish, remove this phone in Settings → Phone on the Mac too."
                )
            }
        }
    }
}

private struct MacRow: View {
    let connection: MacConnection
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(connection.mac.name).font(.headline)
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            LinkLabel(link: connection.link)
            if !connection.isConnected {
                LastSeenText(date: connection.lastSeen)
            }
        }
    }
}

/// Connected or not, in words and a dot.
struct LinkLabel: View {
    let link: MacConnection.Link

    var body: some View {
        Label {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "circle.fill").foregroundStyle(color).imageScale(.small)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        switch link {
        case .idle: "Not connected"
        case .connecting: "Connecting…"
        case .connected(let endpoint): "Connected at \(endpoint)"
        case .offline(let why): "Not connected: \(why)"
        case .refused(let why): why
        }
    }

    private var color: Color {
        switch link {
        case .connected: .green
        case .connecting: .yellow
        case .idle, .offline: .gray
        case .refused: .red
        }
    }
}

#Preview {
    RootView().environment(
        AppModel(
            store: MacStore(
                store: MemoryStore(), keys: KeyVault(store: MemoryStore(), kind: .software))))
}
