import SwiftUI
import TempestKit

/// The chosen Mac's list with what is open beside it, or over it where the
/// screen is narrow; or how to pair the first Mac. With more than one Mac,
/// the title is a menu that switches between them.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    @Environment(AppLock.self) private var lock
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var openedFromLaunch = false

    var body: some View {
        @Bindable var navigator = navigator
        // Folding the phone, or narrowing the window, puts one column over
        // the other. What is open is the navigator's, and stays.
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: compactColumn) {
            sidebar
                // Large text needs more of the width to stay in words.
                .navigationSplitViewColumnWidth(
                    min: 280, ideal: typeSize.isAccessibilitySize ? 400 : 320, max: 440)
        } detail: {
            NavigationStack(path: $navigator.above) {
                detail
                    .navigationDestination(for: ItemRoute.self) { route in
                        ItemView(connection: connection(of: route), route: route)
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.isInFront, scenePhase == .active && !lock.isCovered)
        .sheet(item: $navigator.sheet) { sheet in
            switch sheet {
            case .pairing: PairingView()
            case .macs: MacsView()
            case .settings: SettingsView(lock: lock)
            case .start: StartView(mac: app.selected?.id)
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: app.becameActive()
            case .background: app.wentToBackground()
            default: break
            }
        }
        .onChange(of: app.selected?.id, initial: true) { _, mac in navigator.shows(mac: mac) }
        .onChange(of: app.selected?.isConnected, initial: true) { openAgentFromLaunchArgument() }
        .onChange(of: app.selected?.list.allItems.count) { openAgentFromLaunchArgument() }
        .onAppear(perform: openFromLaunchArgument)
    }

    /// On a narrow screen: the list, unless something is open.
    private var compactColumn: Binding<NavigationSplitViewColumn> {
        Binding(
            get: { navigator.opened == nil ? .sidebar : .detail },
            // SwiftUI says "the list" for any step back, from a live
            // terminal too.
            set: { if $0 == .sidebar { navigator.back() } })
    }

    private func connection(of route: ItemRoute) -> MacConnection? {
        app.connections.first { $0.id == route.mac }
    }

    /// The list, with the way to start something at its trailing end.
    private var sidebar: some View {
        Group {
            if let connection = app.selected {
                MacView(connection: connection)
                    .toolbarTitleMenu { macMenu }
            } else {
                EmptyState {
                    Label("No Macs paired", systemImage: "desktopcomputer")
                } message: {
                    Text(
                        "In Tempest on your Mac, open Settings → Phone, turn it on, and show the pairing QR code."
                    )
                } actions: {
                    Button {
                        navigator.sheet = .pairing
                    } label: {
                        Text("Pair a Mac").foregroundStyle(Palette.onBlue)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .navigationTitle("Tempest")
            }
        }
        .background(Palette.ground.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu("Macs and settings", systemImage: "desktopcomputer") { macMenu }
            }
            if let mac = app.selected?.id {
                ToolbarItem(placement: StartButton.placement) { StartButton(mac: mac) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let mac = app.selected?.id { StartCards(mac: mac) }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = app.storeError {
                Text(error).font(.footnote).foregroundStyle(Palette.red).padding()
            }
        }
    }

    /// What is open, or what to do on a wide screen with nothing open.
    @ViewBuilder private var detail: some View {
        if let route = navigator.opened {
            ItemView(connection: connection(of: route), route: route)
                .id(route)
                .safeAreaInset(edge: .top, spacing: 0) { StartEndings(mac: route.mac) }
        } else {
            EmptyState(
                app.selected == nil ? "Tempest" : "Nothing open",
                systemImage: "rectangle.split.2x1",
                message: app.selected == nil
                    ? "Pair a Mac to see its agents here."
                    : "Choose an agent or a terminal in the list."
            )
            .background(Palette.base.ignoresSafeArea())
        }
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
            Button("Pair a Mac…", systemImage: "plus") { navigator.sheet = .pairing }
            if !app.connections.isEmpty {
                Button("Paired Macs…", systemImage: "list.bullet") { navigator.sheet = .macs }
            }
        }
        Section {
            Button("Settings…", systemImage: "gear") { navigator.sheet = .settings }
        }
    }

    /// Debug builds only, for screenshots: `-TempestOpenAgent <label or id>`
    /// opens that agent once the list has it.
    private func openAgentFromLaunchArgument() {
        #if DEBUG
            guard !openedFromLaunch,
                let wanted = UserDefaults.standard.string(forKey: "TempestOpenAgent"),
                let connection = app.selected, connection.isConnected,
                let item = connection.list.allItems.first(where: {
                    $0.id == wanted || $0.label == wanted
                })
            else { return }
            openedFromLaunch = true
            navigator.choose(ItemRoute(mac: connection.id, item: item))
            // `-TempestOpenLive YES`: an agent's live terminal, not its screen.
            if UserDefaults.standard.bool(forKey: "TempestOpenLive") { navigator.toggleLive() }
        #endif
    }

    /// Debug builds only, for the Simulator (which has no camera) and its
    /// screenshots: `-TempestPairingCode '<json>'` or `-TempestOpenPairing YES`
    /// opens pairing straight away; `-TempestOpenMac YES` shows the first
    /// Mac; `-TempestOpenAgentID <id>` opens that agent as code outside the
    /// list does, before the Mac has answered.
    private func openFromLaunchArgument() {
        #if DEBUG
            let defaults = UserDefaults.standard
            if launchArgument("TempestPairingCode") != nil
                || defaults.bool(forKey: "TempestOpenPairing")
            {
                navigator.sheet = .pairing
            } else if defaults.bool(forKey: "TempestOpenMac"), let first = app.connections.first {
                app.selectedID = first.id
            }
            if let id = defaults.string(forKey: "TempestOpenAgentID"), let mac = app.selected {
                navigator.open(agent: id, on: mac.id)
            }
        #endif
    }
}

/// The paired Macs, to see how each is connected and to remove one.
private struct MacsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Navigator.self) private var navigator
    @Environment(\.dismiss) private var dismiss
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
                    .tint(Palette.text)
                    .listRowBackground(Palette.card)
                    .swipeActions {
                        Button("Remove", role: .destructive) { removing = connection }
                    }
                }
            }
            .onGround()
            .navigationTitle("Paired Macs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    // One sheet in place of the other.
                    Button("Pair a Mac", systemImage: "plus") { navigator.sheet = .pairing }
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
                        .accessibilityLabel("Shown")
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
            Text(text).font(.subheadline).foregroundStyle(Palette.subtext)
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
        case .connected: Palette.green
        case .connecting: Palette.yellow
        case .idle, .offline: Palette.grey
        case .refused: Palette.red
        }
    }
}
