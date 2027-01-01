import Foundation
import Observation
import TempestKit
import UIKit

/// The paired Macs and their live connections.
@MainActor
@Observable
final class AppModel {
    private(set) var connections: [MacConnection] = []
    private(set) var storeError: String?
    /// The Mac whose list is shown, kept across launches.
    var selectedID: String? {
        didSet { UserDefaults.standard.set(selectedID, forKey: "SelectedMac") }
    }
    let store: MacStore
    private var bonjour: Task<Void, Never>?
    private var active = false

    init(store: MacStore = MacStore(store: KeychainStore(), keys: .forThisDevice())) {
        self.store = store
        load()
        selectedID = UserDefaults.standard.string(forKey: "SelectedMac")
    }

    /// The Mac to show: the one chosen, else the first.
    var selected: MacConnection? {
        connections.first { $0.id == selectedID } ?? connections.first
    }

    var vault: KeyVault { store.keys }

    /// What the phone calls itself when it pairs. iOS gives apps only the
    /// model name ("iPhone").
    var phoneName: String { UIDevice.current.name }

    private func load() {
        do {
            connections = try store.all().map { MacConnection(mac: $0, owner: self) }
        } catch {
            storeError = "Couldn't read the paired Macs from the Keychain: \(error)"
        }
    }

    /// Keep a newly paired Mac (replacing the same Mac paired before) and
    /// connect to it.
    func add(_ mac: PairedMac) {
        do {
            try store.save(mac)
        } catch {
            storeError = "Couldn't keep this Mac in the Keychain: \(error)"
            return
        }
        if let existing = connections.firstIndex(where: { $0.id == mac.id }) {
            // Out of the list first: stopping saves a listed Mac's last-seen
            // time, and saving the old record over the new one would delete
            // the key just made.
            let old = connections.remove(at: existing)
            old.stop()
        }
        let connection = MacConnection(mac: mac, owner: self)
        connections.append(connection)
        selectedID = connection.id
        if active { connection.start() }
        updateBonjour()
    }

    /// Forget a Mac and delete its key. The Mac still lists the phone until
    /// it is removed in Settings → Phone there too.
    func remove(_ connection: MacConnection) {
        // Out of the list first, so that stopping does not save it again.
        connections.removeAll { $0 === connection }
        connection.stop()
        do {
            try store.remove(connection.mac)
        } catch {
            storeError = "Couldn't delete this Mac's key: \(error)"
        }
        updateBonjour()
    }

    /// The Mac answered at a new address: remember it for next time.
    func remember(_ endpoint: Endpoint, for connection: MacConnection) {
        connection.mac.lastEndpoint = endpoint
        try? store.save(connection.mac)
    }

    /// Keep when the Mac was last heard from, for the next launch.
    func rememberLastSeen(of connection: MacConnection) {
        guard let seen = connection.lastSeen, connection.mac.lastSeen != seen,
            connections.contains(where: { $0 === connection })
        else { return }
        connection.mac.lastSeen = seen
        try? store.save(connection.mac)
    }

    func becameActive() {
        active = true
        for connection in connections {
            // One already running is asked how the Mac's switches stand
            // now; one that was stopped asks as it starts.
            if connection.isRunning {
                Task { await connection.refreshHello() }
            } else {
                connection.start()
            }
        }
        updateBonjour()
    }

    func wentToBackground() {
        active = false
        connections.forEach { $0.stop() }
        updateBonjour()
    }

    /// Browse for `_tempest._tcp` while there are Macs to find and the app
    /// is in front. What it finds is offered to every Mac's client; each
    /// keeps only an address that shows its own certificate.
    private func updateBonjour() {
        let wanted = active && !connections.isEmpty
        if wanted, bonjour == nil {
            bonjour = Task { [weak self] in
                for await endpoints in Bonjour.browse() {
                    guard let self else { return }
                    for connection in self.connections { connection.discovered(endpoints) }
                }
            }
        } else if !wanted {
            bonjour?.cancel()
            bonjour = nil
        }
    }
}

/// One paired Mac: its connection state and what its event stream says.
@MainActor
@Observable
final class MacConnection: Identifiable {
    enum Link: Equatable {
        case idle
        case connecting
        case connected(Endpoint)
        case offline(String)
        /// Final: the Mac no longer knows this phone, or the app is too old.
        case refused(String)
    }

    nonisolated let id: String
    var mac: PairedMac
    private(set) var link: Link = .idle
    private(set) var live = LiveState()
    private(set) var hello: Hello? {
        didSet { screens.values.forEach { $0.access = access } }
    }
    /// The agents that have been opened, by id: each keeps its screen, its
    /// draft and an input still unanswered while the user is elsewhere.
    @ObservationIgnored private var screens: [String: AgentScreenModel] = [:]
    /// When the Mac was last heard from: any message on a connection, or
    /// a list fetched. From the Keychain until the first connection.
    private(set) var lastSeen: Date?
    private var client: CompanionClient?
    private var task: Task<Void, Never>?
    private weak var owner: AppModel?

    init(mac: PairedMac, owner: AppModel) {
        self.id = mac.id
        self.mac = mac
        self.lastSeen = mac.lastSeen
        self.owner = owner
    }

    var isConnected: Bool {
        if case .connected = link { return true }
        return false
    }

    /// What the phone may do with this Mac's agents, from `hello`'s features.
    var access: AgentAccess { AgentAccess(hello: hello) }

    /// What it may do with live terminals: `hello`'s features, and whether
    /// the Mac allows typing into shells.
    var terminalAccess: TerminalAccess { TerminalAccess(hello: hello) }

    /// Where a terminal's stream is opened: whichever client is current.
    var terminalAPI: (any TerminalAPI)? { client }

    /// Where agents and worktrees are started.
    var startAPI: (any StartAPI)? { client }

    var isRunning: Bool { task != nil }

    /// Ask `hello` again, with a session: the Mac's "Allow typing into
    /// shells" is read when it is asked, and said only to a paired phone.
    func refreshHello() async {
        guard let client, let asked = try? await client.fetchHelloWithSession(),
            client === self.client
        else { return }
        hello = asked
    }

    /// The model behind one agent's screen, made when it is first opened.
    /// It talks through whichever client is current, so it outlives a
    /// reconnection.
    func screen(for agentID: String) -> AgentScreenModel {
        if let model = screens[agentID] { return model }
        let model = AgentScreenModel(agentID: agentID, access: access) { [weak self] in
            self?.client
        }
        model.agentChanged(live.agents.first { $0.id == agentID })
        screens[agentID] = model
        return model
    }

    /// Tell the opened agents what the Mac says of them now: a change is
    /// their cue to read the screen at once.
    private func tellScreens() {
        for (id, model) in screens {
            model.agentChanged(live.agents.first { $0.id == id })
        }
    }

    /// The list to draw, from what the Mac has said. Only drawn while
    /// connected: anything older is not shown as if it were live.
    var list: AgentListModel {
        AgentListModel(live, hello: hello)
    }

    func start() {
        guard task == nil, let owner else { return }
        let key: any PhoneKey
        do {
            key = try owner.vault.load(mac.keyReference)
        } catch {
            link = .refused(
                "This Mac's key is missing from this phone. Remove the Mac and pair again.")
            return
        }
        let client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints, key: key,
            remembered: mac.lastEndpoint)
        self.client = client
        // A new client starts from a snapshot; nothing from before is kept.
        live = LiveState()
        link = .connecting
        let remember: @Sendable (Endpoint) -> Void = { [weak self] endpoint in
            Task { @MainActor in
                guard let self else { return }
                self.owner?.remember(endpoint, for: self)
            }
        }
        task = Task { [weak self] in
            await client.onEndpointChange(remember)
            await self?.run(client)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        client = nil
        owner?.rememberLastSeen(of: self)
        if case .refused = link { return }
        link = .idle
    }

    func discovered(_ endpoints: [Endpoint]) {
        guard let client else { return }
        Task { await client.discovered(endpoints) }
    }

    /// Follow the Mac. What it can do comes from `hello`'s features: the
    /// event stream when it offers `events`, otherwise the lists, asked
    /// for now and then.
    private func run(_ client: CompanionClient) async {
        var hello: Hello?
        while !Task.isCancelled && hello == nil {
            do {
                hello = try await client.fetchHello()
            } catch {
                show(CompanionError.from(error))
                if case .refused = link { return }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        self.hello = hello
        guard let hello else { return }
        // How the shell switch stands is said only to a session.
        if hello.supports(.terminalInput) { await refreshHello() }
        if hello.supports(.events) {
            for await update in client.events() {
                switch update {
                case .connecting:
                    if !isConnected { link = .connecting }
                case .connected(let endpoint):
                    link = .connected(endpoint)
                    lastSeen = Date()
                case .event(let event):
                    live.apply(event)
                    lastSeen = Date()
                    switch event {
                    case .agent, .agentRemoved, .snapshot: tellScreens()
                    default: break
                    }
                case .heartbeat:
                    lastSeen = Date()
                case .disconnected(let error):
                    show(error)
                }
            }
        } else if hello.supports(.agents) {
            while !Task.isCancelled {
                do {
                    var polled = LiveState()
                    polled.agents = try await client.agents()
                    if hello.supports(.worktrees) {
                        polled.worktrees = try await client.worktrees()
                    }
                    if hello.supports(.terminals) {
                        polled.terminals = try await client.terminals()
                    }
                    live = polled
                    lastSeen = Date()
                    tellScreens()
                    if let endpoint = await client.endpoint { link = .connected(endpoint) }
                } catch {
                    show(CompanionError.from(error))
                    if case .refused = link { return }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func show(_ error: CompanionError) {
        if isConnected { owner?.rememberLastSeen(of: self) }
        let message = error.localizedDescription
        if error.kind == .notPaired || error == .apiNotServed {
            link = .refused(message)
        } else {
            link = .offline(message)
        }
    }
}
