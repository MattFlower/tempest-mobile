import SwiftUI
import TempestKit

/// The paired Macs, or how to pair the first one.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing = false
    @State private var removing: MacConnection?
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if app.connections.isEmpty {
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
                } else {
                    macList
                }
            }
            .navigationTitle("Tempest")
            .navigationDestination(for: String.self) { id in
                if let connection = app.connections.first(where: { $0.id == id }) {
                    MacView(connection: connection)
                }
            }
            .toolbar {
                if !app.connections.isEmpty {
                    Button("Pair a Mac", systemImage: "plus") { pairing = true }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = app.storeError {
                    Text(error).font(.footnote).foregroundStyle(.red).padding()
                }
            }
        }
        .sheet(isPresented: $pairing) { PairingView() }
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
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: app.becameActive()
            case .background: app.wentToBackground()
            default: break
            }
        }
        .onAppear(perform: openPairingFromLaunchArgument)
    }

    private var macList: some View {
        List {
            ForEach(app.connections) { connection in
                NavigationLink(value: connection.id) {
                    MacRow(connection: connection)
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { removing = connection }
                }
            }
        }
    }

    /// Debug builds only, for the Simulator (which has no camera) and its
    /// screenshots: `-TempestPairingCode '<json>'` or `-TempestOpenPairing YES`
    /// opens pairing straight away; `-TempestOpenMac YES` opens the first Mac.
    private func openPairingFromLaunchArgument() {
        #if DEBUG
            let defaults = UserDefaults.standard
            if launchArgument("TempestPairingCode") != nil
                || defaults.bool(forKey: "TempestOpenPairing")
            {
                pairing = true
            } else if defaults.bool(forKey: "TempestOpenMac"), let first = app.connections.first {
                path = [first.id]
            }
        #endif
    }
}

private struct MacRow: View {
    let connection: MacConnection

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(connection.mac.name).font(.headline)
            LinkLabel(link: connection.link)
            if connection.isConnected {
                Text("^[\(connection.live.agents.count) agent](inflect: true)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
