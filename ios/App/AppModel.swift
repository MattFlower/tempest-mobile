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
    let store: MacStore
    private var bonjour: Task<Void, Never>?
    private var active = false

    init(store: MacStore = MacStore(store: KeychainStore(), keys: .forThisDevice())) {
        self.store = store
        load()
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
            connections[existing].stop()
            connections.remove(at: existing)
        }
        let connection = MacConnection(mac: mac, owner: self)
        connections.append(connection)
        if active { connection.start() }
        updateBonjour()
    }

    /// Forget a Mac and delete its key. The Mac still lists the phone until
    /// it is removed in Settings → Phone there too.
    func remove(_ connection: MacConnection) {
        connection.stop()
        connections.removeAll { $0 === connection }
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

    func becameActive() {
        active = true
        connections.forEach { $0.start() }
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
    private(set) var hello: Hello?
    private var client: CompanionClient?
    private var task: Task<Void, Never>?
    private weak var owner: AppModel?

    init(mac: PairedMac, owner: AppModel) {
        self.id = mac.id
        self.mac = mac
        self.owner = owner
    }

    var isConnected: Bool {
        if case .connected = link { return true }
        return false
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
        if case .refused = link { return }
        link = .idle
    }

    func discovered(_ endpoints: [Endpoint]) {
        guard let client else { return }
        Task { await client.discovered(endpoints) }
    }

    /// Follow the Mac. What it can do comes from `hello`'s features: the
    /// event stream when it offers `events`, otherwise the agent list,
    /// asked for now and then.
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
        if hello?.supports(.events) == true {
            for await update in client.events() {
                switch update {
                case .connecting:
                    if !isConnected { link = .connecting }
                case .connected(let endpoint):
                    link = .connected(endpoint)
                case .event(let event):
                    live.apply(event)
                case .heartbeat:
                    break
                case .disconnected(let error):
                    show(error)
                }
            }
        } else if hello?.supports(.agents) == true {
            while !Task.isCancelled {
                do {
                    live.agents = try await client.agents()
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
        let message = error.localizedDescription
        if error.kind == .notPaired || error == .apiNotServed {
            link = .refused(message)
        } else {
            link = .offline(message)
        }
    }
}
