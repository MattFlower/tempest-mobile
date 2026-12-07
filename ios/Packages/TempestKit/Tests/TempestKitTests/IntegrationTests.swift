import CryptoKit
import Foundation
import Testing

@testable import TempestKit

/// Level 3 (CLAUDE.md rule 6): the client against a real `tempest-companion`
/// built from tempest3 (`TEMPEST_COMPANION_BIN`), on a scratch data folder,
/// a free loopback port and a scratch hc session. Skipped when the binary
/// or `hc` is missing.
///
/// The test plays the Mac app's part through the files
/// `docs/companion-api.md` lists: it writes `pairing.json`, waits for the
/// phone to show up in `state.json`, and writes `pairing-decision.json`.
enum RealDaemon {
    static let binary: String? = ProcessInfo.processInfo.environment["TEMPEST_COMPANION_BIN"]
        .flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }

    static let hc: String? = (ProcessInfo.processInfo.environment["PATH"] ?? "")
        .split(separator: ":")
        .map { "\($0)/hc" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static var available: Bool { binary != nil && hc != nil }
}

/// A scratch hc session and daemon. `stop()` leaves nothing running.
///
/// Unchecked: `start()` and `stop()` are called from the test alone; only
/// the file helpers run beside the phone, and they share no state.
final class Scratch: @unchecked Sendable {
    let dir: URL
    let session: String
    let port: UInt16
    let companion: URL
    private var daemon: Process?
    private var hcStarted = false
    private let environment: [String: String]

    init() throws {
        // Short, because the hc socket's path must fit in sun_path.
        let tag = String(UInt32.random(in: 0..<UInt32.max), radix: 36)
        dir = URL(filePath: "/tmp/tkq-\(tag)")
        session = "tkq-\(tag)"
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        companion = dir.appending(path: "data/companion")
        port = try Self.freePort()
        var environment = ProcessInfo.processInfo.environment
        environment["XDG_STATE_HOME"] = dir.path
        environment["HC_SESSION"] = session
        environment["TEMPEST_HC_SESSION"] = session
        environment["TEMPEST_CONFIG_DIR"] = dir.appending(path: "data").path
        environment["XDG_RUNTIME_DIR"] = nil
        environment["HC_SOCKET"] = nil
        self.environment = environment
    }

    deinit { stop() }

    func start() async throws {
        let hc = try #require(RealDaemon.hc)
        let started = try run(hc, ["server", "start"])
        try #require(started == 0, "hc server start failed")
        hcStarted = true
        let socket = dir.appending(path: "herdr-core/\(session)/\(session).sock")
        try await until("hc's socket") { FileManager.default.fileExists(atPath: socket.path) }

        let daemon = Process()
        daemon.executableURL = URL(filePath: try #require(RealDaemon.binary))
        daemon.arguments = ["--port", String(port), "--session", session]
        daemon.environment = environment
        let log = dir.appending(path: "daemon.out")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        daemon.standardOutput = handle
        daemon.standardError = handle
        try daemon.run()
        self.daemon = daemon
        try await until("the daemon to listen") {
            let listening = self.readJSON("state.json")?["listening"] as? [String] ?? []
            return self.fingerprint != nil && listening.contains { $0.hasSuffix(":\(self.port)") }
        }
    }

    func stop() {
        if let daemon, daemon.isRunning {
            daemon.terminate()
            daemon.waitUntilExit()
        }
        daemon = nil
        if hcStarted, let hc = RealDaemon.hc {
            _ = try? run(hc, ["server", "stop"])
            hcStarted = false
        }
        try? FileManager.default.removeItem(at: dir)
    }

    var fingerprint: String? {
        guard
            let der = FileManager.default.contents(
                atPath: companion.appending(path: "tls-cert.der").path)
        else { return nil }
        return Hex.string(SHA256.hash(data: der))
    }

    var endpoint: Endpoint { Endpoint(host: "127.0.0.1", port: port) }

    /// What Settings → Phone does to show a QR code.
    func showCode() throws -> (id: String, code: PairingCode) {
        let code = Hex.string((0..<16).map { _ in UInt8.random(in: 0...255) })
        let id = Hex.string((0..<8).map { _ in UInt8.random(in: 0...255) })
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        try writePrivate(
            "pairing.json",
            [
                "id": id, "codeHash": Hex.string(SHA256.hash(data: Data(code.utf8))),
                "createdAt": now, "expiresAt": now + 300_000,
            ])
        let pairing = PairingCode(
            name: "Scratch Mac", addresses: ["127.0.0.1"], port: port,
            fingerprint: try #require(fingerprint), code: code)
        return (id, pairing)
    }

    /// What Allow does, once the phone waits: checks the digits the Mac
    /// shows against the phone's, and allows it.
    func allow(codeId: String, phone: any PhoneKey) async throws {
        var shown: String?
        try await until("the phone waiting in state.json") {
            let state = self.readJSON("state.json")
            let pairing = state?["pairing"] as? [String: Any]
            let waiting = pairing?["waiting"] as? [String: Any]
            guard pairing?["id"] as? String == codeId,
                waiting?["phoneId"] as? String == phone.phoneId
            else { return false }
            shown = waiting?["check"] as? String
            return true
        }
        #expect(shown == phone.checkDigits, "the Mac and the phone show the same digits")
        try writePrivate(
            "pairing-decision.json", ["id": codeId, "phoneId": phone.phoneId, "allow": true])
    }

    /// What Remove in Settings → Phone does: rewrite `phones.json` under
    /// the lock the daemon takes too.
    func removePhone(_ phoneId: String) throws {
        let lock = open(companion.appending(path: "phones.lock").path, O_RDWR | O_CREAT, 0o600)
        try #require(lock >= 0)
        defer { close(lock) }
        try #require(flock(lock, LOCK_EX) == 0)
        let phones = (readJSON("phones.json")?["phones"] as? [[String: Any]]) ?? []
        try writePrivate(
            "phones.json", ["phones": phones.filter { $0["id"] as? String != phoneId }])
    }

    var pairedPhones: [String] {
        ((readJSON("phones.json")?["phones"] as? [[String: Any]]) ?? []).compactMap {
            $0["id"] as? String
        }
    }

    private func readJSON(_ name: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: companion.appending(path: name).path)
        else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func writePrivate(_ name: String, _ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        let partial = companion.appending(path: ".\(name).partial")
        try #require(
            FileManager.default.createFile(
                atPath: partial.path, contents: data, attributes: [.posixPermissions: 0o600]))
        _ = try FileManager.default.replaceItemAt(
            companion.appending(path: name), withItemAt: partial)
    }

    private func run(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func until(
        _ what: String, within seconds: Double = 15, _ done: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline {
                let log =
                    (try? String(contentsOf: dir.appending(path: "daemon.out"), encoding: .utf8))
                    ?? ""
                Issue.record("timed out waiting for \(what)\n\(log)")
                throw TimedOut()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A loopback port nothing listens on just now.
    static func freePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(fd, address, length) == 0 && getsockname(fd, address, &length) == 0
            }
        }
        try #require(bound)
        return UInt16(bigEndian: address.sin_port)
    }
}

@Suite(.serialized, .enabled(if: RealDaemon.available, "needs TEMPEST_COMPANION_BIN and hc"))
struct IntegrationTests {
    @Test func pairOpenASessionListAgentsAndFollowEvents() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try await scratch.start()
        let vault = KeyVault(store: MemoryStore(), kind: .software)

        // Pair, with the Mac's user allowing it after comparing the digits.
        let (codeId, code) = try scratch.showCode()
        let pairing = try Pairing(code: code, vault: vault)
        async let allowed: Void = scratch.allow(codeId: codeId, phone: pairing.key)
        let mac = try await pairing.complete(phoneName: "Integration phone")
        try await allowed
        #expect(mac.phoneId == pairing.key.phoneId)
        #expect(mac.lastEndpoint == scratch.endpoint)
        #expect(scratch.pairedPhones == [mac.phoneId])

        // A session, the lists and the event stream.
        let client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints,
            key: try vault.load(mac.keyReference), configuration: .quick())
        let hello = try await client.fetchHello()
        #expect(hello.servesThisAPI && hello.supports(.events))
        let agents = try await client.agents()
        #expect(agents.isEmpty, "a scratch hc has no agents")
        _ = try await client.worktrees()
        #expect(await client.sessionsOpened == 1)

        var updates = client.events().makeAsyncIterator()
        let first = try await next(&updates, within: 10, where: isEvent)
        guard case .event(.snapshot(_, let epoch, _, let snapshotAgents, _)) = first else {
            Issue.record("expected a snapshot first, got \(first)")
            return
        }
        #expect(!epoch.isEmpty)
        #expect(snapshotAgents == agents)

        // Another certificate is refused by the real daemon too.
        let impostor = CompanionClient(
            fingerprint: String(repeating: "0", count: 64), endpoints: [scratch.endpoint],
            key: SoftwarePhoneKey(), configuration: .quick())
        await #expect(throws: CompanionError.wrongCertificate) { try await impostor.connect() }

        // Removed on the Mac: the next session is refused with not_paired.
        try scratch.removePhone(mac.phoneId)
        try await Task.sleep(for: .seconds(1))
        await #expect {
            try await client.agents()
        } throws: { error in
            (error as? CompanionError)?.kind == .notPaired
        }
    }

    @Test func aWrongCodeIsRefused() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try await scratch.start()
        let vault = KeyVault(store: MemoryStore(), kind: .software)
        var (_, code) = try scratch.showCode()
        code.code = String(repeating: "0", count: 32)
        let pairing = try Pairing(code: code, vault: vault)
        await #expect {
            try await pairing.complete(phoneName: "Guesser")
        } throws: { error in
            (error as? CompanionError)?.kind == .pairingClosed
        }
        #expect(scratch.pairedPhones.isEmpty)
        #expect(throws: KeyError.notFound) { try vault.load(pairing.keyReference) }
    }
}
