import Foundation
import Network
import Synchronization

/// Browses `_tempest._tcp` on the local network and resolves each service
/// to an IPv4 address and port (the daemon never listens on IPv6).
///
/// What it finds is only a hint. The advertisement says nothing about
/// which Mac it is (its TXT record is `v=1`); a client tries each address
/// and only the pinned certificate decides whether it is the Mac it
/// paired with.
public enum Bonjour {
    public static let serviceType = "_tempest._tcp"

    /// The addresses found so far, again each time they change. Browsing
    /// stops when the stream is no longer read.
    public static func browse() -> AsyncStream<[Endpoint]> {
        AsyncStream { continuation in
            let browser = Browser(continuation)
            continuation.onTermination = { _ in browser.stop() }
            browser.start()
        }
    }

    private final class Browser: Sendable {
        private let queue = DispatchQueue(label: "net.gotempest.Mobile.bonjour")
        private let browser = NWBrowser(
            for: .bonjour(type: Bonjour.serviceType, domain: nil), using: .tcp)
        private let continuation: AsyncStream<[Endpoint]>.Continuation
        /// Resolved addresses, by the service they came from.
        private let found = Mutex<[NWEndpoint: Endpoint]>([:])
        private let resolving = Mutex<[NWEndpoint: NWConnection]>([:])

        init(_ continuation: AsyncStream<[Endpoint]>.Continuation) {
            self.continuation = continuation
        }

        func start() {
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.update(Set(results.map(\.endpoint)))
            }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.continuation.finish() }
            }
            browser.start(queue: queue)
        }

        func stop() {
            browser.cancel()
            let open = resolving.withLock { open in
                defer { open.removeAll() }
                return Array(open.values)
            }
            open.forEach { $0.cancel() }
        }

        private func update(_ services: Set<NWEndpoint>) {
            found.withLock { found in found = found.filter { services.contains($0.key) } }
            publish()
            for service in services where found.withLock({ $0[service] }) == nil {
                resolve(service)
            }
        }

        /// Connect over IPv4 just far enough to learn the address, then
        /// let go. TLS is never started here.
        private func resolve(_ service: NWEndpoint) {
            let parameters = NWParameters.tcp
            if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: service, using: parameters)
            let started = resolving.withLock { open in
                guard open[service] == nil else { return false }
                open[service] = connection
                return true
            }
            guard started else { return }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint,
                        case .ipv4(let address) = host
                    {
                        let text = "\(address)".split(separator: "%").first.map(String.init)
                        if let text {
                            self?.found.withLock {
                                $0[service] = Endpoint(host: text, port: port.rawValue)
                            }
                            self?.publish()
                        }
                    }
                    self?.finish(service, connection)
                case .failed, .waiting:
                    self?.finish(service, connection)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        private func finish(_ service: NWEndpoint, _ connection: NWConnection) {
            connection.cancel()
            resolving.withLock { _ = $0.removeValue(forKey: service) }
        }

        private func publish() {
            let endpoints = found.withLock { Array(Set($0.values)) }
            continuation.yield(endpoints.sorted { $0.description < $1.description })
        }
    }
}
