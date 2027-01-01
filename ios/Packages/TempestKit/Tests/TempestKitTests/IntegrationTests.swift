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
    /// A git repository Tempest lists, made by `addRepository()`.
    private(set) var repo: String?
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
        environment["XDG_RUNTIME_DIR"] = nil
        environment["HC_SOCKET"] = nil
        // Run inside a terminal of Tempest's, the test would otherwise
        // carry that terminal's ties to the real session.
        for name in environment.keys
        where name.hasPrefix("HC_TERMINAL") || name == "HC_SCOPE"
            || (name.hasPrefix("TEMPEST_") && name != "TEMPEST_COMPANION_BIN")
        {
            environment[name] = nil
        }
        environment["TEMPEST_HC_SESSION"] = session
        environment["TEMPEST_CONFIG_DIR"] = dir.appending(path: "data").path
        self.environment = environment
    }

    deinit { stop() }

    /// What adding a repository in Tempest does: a git repository, listed
    /// in the data folder's `repos.json`. Call before `start()`.
    func addRepository(_ name: String = "demo-app") throws {
        let folder = dir.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The real path, as Tempest keeps it (`/private/tmp`, not `/tmp`).
        let path = try #require(realpath(folder.path, nil).map { String(cString: $0) })
        let git = "/usr/bin/git"
        try #require(try run(git, ["-C", path, "init", "-q", "-b", "main"]) == 0)
        try #require(
            try run(
                git,
                [
                    "-C", path, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit",
                    "-q", "--allow-empty", "-m", "first",
                ]) == 0)
        let data = dir.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [path]).write(
            to: data.appending(path: "repos.json"))
        repo = path
    }

    /// A stand-in coding agent: it reports its status as an agent's hooks
    /// would (OSC 7501). It waits at its prompt until the file it is given
    /// appears, then stops at a permission prompt, and goes back to work
    /// when that is answered. The file makes the change on the Mac happen
    /// at a known moment; `hc send` itself takes a second to return.
    static let fakeAgent = #"""
        #!/bin/sh
        status() { printf '\033]7501;state=%s:app=claude\033\\' "$1"; }
        status idle
        while [ ! -e "$1" ]; do sleep 0.01; done
        status blocked:kind=permission
        IFS= read -r answer
        status working
        sleep 600
        """#

    /// What Tempest does to start a terminal in the repository: `hc run`
    /// with Tempest's labels. Returns its hc address.
    func startTerminal(id: String, kind: String, label: String, argv: [String]) throws -> String {
        let repo = try #require(repo)
        let hc = try #require(RealDaemon.hc)
        let labels = [
            "tempest=1", "tempest.terminal=\(id)", "tempest.kind=\(kind)",
            "tempest.workspace=\(repo)", "tempest.label=\(label)",
        ]
        let out = try output(
            hc,
            ["run", "--json", "--bg", "--no-parent", "--cwd", repo]
                + labels.flatMap { ["--label", $0] } + ["--"] + argv)
        let json = try #require(
            try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any], "\(out)")
        let address = (json["address"] as? String) ?? (json["terminal"] as? String)
        return try #require(address, "no address in \(out)")
    }

    /// The stand-in agent, started as Claude. It asks for permission once
    /// `trigger` exists.
    func startAgent(id: String, label: String, trigger: URL) throws -> String {
        let script = dir.appending(path: "fake-agent")
        if !FileManager.default.fileExists(atPath: script.path) {
            try #require(
                FileManager.default.createFile(
                    atPath: script.path, contents: Data(Self.fakeAgent.utf8),
                    attributes: [.posixPermissions: 0o755]))
        }
        return try startTerminal(
            id: id, kind: "claude", label: label, argv: [script.path, trigger.path])
    }

    /// A stand-in for Claude that can be read and answered. It does what
    /// the line it is sent says, and writes every line and key it gets to
    /// `<itself>.log`:
    ///
    /// - `ask <what>` stops at a permission prompt until a key answers it;
    /// - `work` works until Esc;
    /// - `become-a-shell` leaves a shell in its terminal; `quit` ends it;
    /// - anything else is a turn that finishes at once.
    ///
    /// The file is called `claude`, since the daemon types only into a
    /// program it can tell is the agent ("Never a shell").
    static let demoAgent = #"""
        #!/bin/sh
        log="$0.log"
        status() { printf '\033]7501;state=%s:app=claude\033\\' "$1"; }
        key() {
          stty -icanon -echo -icrnl min 0 time 2
          k=$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
          stty sane
          case "$k" in 1b) k=esc;; 0d) k=enter;; 31) k=1;; 32) k=2;; 79) k=y;; 6e) k=n;; esac
          [ -n "$k" ] && echo "key $k" >> "$log"
        }
        ask() {
          status blocked:kind=permission
          while :; do
            printf '\033[H\033[2J⏺ Bash(%s)\r\n\r\n Do you want to run %s?\r\n ❯ 1. Yes\r\n   2. No\r\n\r\n Esc to cancel\r\n' "$1" "$1"
            key
            case "$k" in
              enter|1|y) echo "yes $1" >> "$log"; break;;
              esc|2|n) echo "no $1" >> "$log"; break;;
            esac
          done
          printf '\033[H\033[2J'
          status working
        }
        status idle
        printf '\033[1;32mready\033[0m to go\n'
        while IFS= read -r line; do
          echo "line $line" >> "$log"
          status working
          sleep 0.05
          case "$line" in
            ask\ *) ask "${line#ask }";;
            work) k=; while [ "$k" != esc ]; do key; done;;
            become-a-shell) status idle; exec /bin/sh -i;;
            quit) exit 0;;
          esac
          echo "did $line"
          status idle
        done
        """#

    /// The stand-in Claude, in a terminal of the repository.
    func startDemoAgent(id: String, label: String) throws -> String {
        let script = dir.appending(path: "claude")
        if !FileManager.default.fileExists(atPath: script.path) {
            try #require(
                FileManager.default.createFile(
                    atPath: script.path, contents: Data(Self.demoAgent.utf8),
                    attributes: [.posixPermissions: 0o755]))
        }
        return try startTerminal(id: id, kind: "claude", label: label, argv: [script.path])
    }

    /// What the stand-in agent wrote down: `line …`, `key …`, `yes …`, `no …`.
    var agentLog: [String] {
        let log = try? String(contentsOf: dir.appending(path: "claude.log"), encoding: .utf8)
        return (log ?? "").split(separator: "\n").map(String.init)
    }

    /// What Tempest saves when its tabs change: here, one tab for each id.
    func saveTabs(_ ids: [(id: String, kind: String, label: String)]) throws {
        let repo = try #require(repo)
        let tabs = ids.map { ["kind": $0.kind, "label": $0.label, "terminalId": $0.id] }
        let state: [String: Any] = [
            "version": 1,
            "workspaces": [
                repo: [
                    "workspacePath": repo,
                    "paneTree": [
                        "type": "leaf", "pane": ["selectedTabIndex": 0, "tabs": tabs],
                    ],
                ]
            ],
        ]
        try JSONSerialization.data(withJSONObject: state).write(
            to: dir.appending(path: "data/session-state.json"), options: .atomic)
    }

    func start() async throws {
        try await startCore()
        try await startDaemon()
    }

    func startCore() async throws {
        let hc = try #require(RealDaemon.hc)
        let started = try run(hc, ["server", "start"])
        try #require(started == 0, "hc server start failed")
        hcStarted = true
        let socket = dir.appending(path: "herdr-core/\(session)/\(session).sock")
        try await until("hc's socket") { FileManager.default.fileExists(atPath: socket.path) }
    }

    func startDaemon() async throws {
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
        stopDaemon()
        stopCore()
        try? FileManager.default.removeItem(at: dir)
    }

    /// What turning "Let phones connect" off does: the daemon ends.
    func stopDaemon() {
        if let daemon, daemon.isRunning {
            // Never hang here: five seconds after SIGTERM, SIGKILL.
            let asked = Date()
            daemon.terminate()
            while daemon.isRunning && Date().timeIntervalSince(asked) < 5 { usleep(20_000) }
            if daemon.isRunning {
                print("scratch: the daemon was still running 5 s after SIGTERM; killed it")
                kill(daemon.processIdentifier, SIGKILL)
                daemon.waitUntilExit()
            } else if Date().timeIntervalSince(asked) > 1 {
                print("scratch: the daemon took \(Date().timeIntervalSince(asked)) s to stop")
            }
        }
        daemon = nil
    }

    func stopCore() {
        if hcStarted, let hc = RealDaemon.hc {
            _ = try? run(hc, ["server", "stop"])
            hcStarted = false
        }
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

    /// The daemon ends in the middle of whatever it is at, as in a crash.
    func killDaemon() {
        guard let daemon else { return }
        kill(daemon.processIdentifier, SIGKILL)
        // Not `waitUntilExit`, which on the main actor never returns.
        while daemon.isRunning { usleep(20_000) }
        self.daemon = nil
    }

    /// What "Allow typing into shells" in Settings → Phone does: it writes
    /// `shellInput` to the companion's `settings.json`, which the daemon
    /// reads for every frame typed.
    func allowShells(_ allow: Bool) throws {
        try writePrivate("settings.json", ["port": Int(port), "shellInput": allow])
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

    private func output(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(arguments) failed")
        return String(decoding: data, as: UTF8.self)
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

    /// Session 6's "done": start agents and terminals on the Mac, and the
    /// phone's list follows within a second. Measured from just before the
    /// change is made on the Mac to the view model showing it.
    @MainActor @Test func theListFollowsTheMacWithinASecond() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.addRepository()
        try await scratch.start()
        let vault = KeyVault(store: MemoryStore(), kind: .software)
        let (codeId, code) = try scratch.showCode()
        let pairing = try Pairing(code: code, vault: vault)
        async let allowed: Void = scratch.allow(codeId: codeId, phone: pairing.key)
        let mac = try await pairing.complete(phoneName: "Integration phone")
        try await allowed
        let client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints,
            key: try vault.load(mac.keyReference), configuration: .quick())
        let hello = try await client.fetchHello()
        #expect(hello.supports(.terminals))

        // The phone's side: the stream, applied to the state the list is
        // drawn from, as the app does.
        let watcher = ListWatcher(hello: hello)
        let following = Task { await watcher.follow(client.events()) }
        defer { following.cancel() }
        let repo = try #require(scratch.repo)
        try await watcher.until("the repository listed", within: 20) {
            $0.repos.first?.worktrees.first?.worktree?.path == repo
        }

        var timings: [(String, Duration)] = []
        func timed(
            _ what: String, change: () throws -> Void,
            until wanted: @escaping @Sendable (AgentListModel) -> Bool
        ) async throws {
            let clock = ContinuousClock()
            let start = clock.now
            try change()
            let made = clock.now - start
            try await watcher.until(what, within: 5, wanted)
            let total = clock.now - start
            timings.append((what, total))
            print("latency: \(what): \(total) (the change itself took \(made))")
            #expect(total < .seconds(1), "\(what) took \(total)")
        }

        // A new agent, in the background until Tempest gives it a tab.
        let trigger = scratch.dir.appending(path: "ask")
        try await timed(
            "a new agent",
            change: { _ = try scratch.startAgent(id: "agent-1", label: "Worker", trigger: trigger) }
        ) {
            $0.item(id: "agent-1") != nil
        }
        let worker = try #require(watcher.list.item(id: "agent-1"))
        #expect(worker.isAgent && worker.label == "Worker")
        #expect(worker.background == .noTab, "no tab saved for it yet")
        #expect(watcher.list.repos.first?.worktrees.first?.items.map(\.id) == ["agent-1"])

        // A status change, through to "Needs you".
        try await watcher.until("the agent at its prompt", within: 5) {
            $0.item(id: "agent-1")?.dot == .idle
        }
        try await timed(
            "a status change",
            change: {
                try #require(FileManager.default.createFile(atPath: trigger.path, contents: nil))
            }
        ) {
            $0.needsYou.map(\.id) == ["agent-1"]
        }
        #expect(watcher.list.item(id: "agent-1")?.needs == "permission")
        try await watcher.until("the worktree's dot", within: 2) {
            $0.repos.first?.worktrees.first?.dot == .needsInput
        }

        // A new shell: a terminal, with no dot, since it reports nothing.
        try await timed(
            "a new shell",
            change: {
                _ = try scratch.startTerminal(
                    id: "shell-1", kind: "shell", label: "Server", argv: ["/bin/sleep", "600"])
            }
        ) { $0.item(id: "shell-1") != nil }
        let shell = try #require(watcher.list.item(id: "shell-1"))
        #expect(shell.kind == .terminal("shell") && shell.dot == nil)

        // Tempest opens a tab for the agent: no longer in the background.
        try await timed(
            "a tab opened",
            change: {
                try scratch.saveTabs([
                    ("agent-1", "claude", "Worker"), ("shell-1", "shell", "Server"),
                ])
            }
        ) { $0.item(id: "agent-1")?.background == nil && $0.item(id: "shell-1")?.background == nil }

        let summary = timings.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        print("latency summary: \(summary)")
    }

    /// Session 7: read an agent, send it a message, press keys at its
    /// prompt, mark its turn seen, interrupt it, and see a shell refused,
    /// through the model the agent screen draws.
    @MainActor @Test func anAgentIsReadAndAnswered() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.addRepository()
        try await scratch.start()
        let vault = KeyVault(store: MemoryStore(), kind: .software)
        let (codeId, code) = try scratch.showCode()
        let pairing = try Pairing(code: code, vault: vault)
        async let allowed: Void = scratch.allow(codeId: codeId, phone: pairing.key)
        let mac = try await pairing.complete(phoneName: "Integration phone")
        try await allowed
        let client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints,
            key: try vault.load(mac.keyReference), configuration: .quick())
        let hello = try await client.fetchHello()
        let access = AgentAccess(hello: hello)
        #expect(access == AgentAccess(read: true, input: true, seen: true))

        _ = try scratch.startDemoAgent(id: "agent-1", label: "Worker")
        var timing = AgentScreenModel.Timing()
        timing.poll = .milliseconds(100)
        let model = AgentScreenModel(agentID: "agent-1", access: access, timing: timing) {
            client
        }
        func logged(_ line: String) -> Int { scratch.agentLog.filter { $0 == line }.count }
        func status() async throws -> AgentStatus? {
            try await client.agents().first { $0.id == "agent-1" }?.status
        }

        // Read it.
        model.setVisible(true)
        await eventually("read", within: 20) {
            model.screenText.contains("ready") && model.keyboard == .all
        }
        #expect(model.reading == .live && model.status == .idle)
        let first = try #require(model.shown)
        #expect(!first.epoch.isEmpty && first.columns > 0 && first.rows > 0)
        let same = try await client.screen(agent: "agent-1", since: first.version)
        #expect(same.unchanged && same.text == nil)
        // With its colours, and only those: "ready", bold and green.
        let text = model.screenText.split(separator: "\n", omittingEmptySubsequences: false)
        let at = try #require(text.firstIndex { $0.hasPrefix("ready to go") })
        let colors = try #require(model.screenColors)
        #expect(colors.lines.count == text.count)
        let run = try #require(colors.lines[at].first)
        #expect(colors.lines[at].count == 1 && run.start == 0 && run.length == 5)
        #expect(colors.styles[run.style] == TextStyle(foreground: .palette(2), bold: true))

        // Send it a message: exactly that, once.
        model.draft = "hello there"
        await model.send()
        #expect(model.notice == nil && model.draft.isEmpty, "\(String(describing: model.notice))")
        await eventually("typed", within: 10) { logged("line hello there") == 1 }

        // Its turn finishes in front of the user: marked seen, and the
        // blue dot clears for everyone.
        await eventually("seen", within: 10) { (model.seenTurn ?? 0) >= 1 }
        await eventually("idle again", within: 10) { model.status == .idle }
        #expect(try await status() == .idle, "no longer finishedUnseen in the list")
        // History was asked for on opening and when the turn ended. All of
        // it is still on the screen, so nothing lies above.
        await eventually("history", within: 10) {
            model.history == .loaded(complete: true, truncated: false)
        }
        #expect(model.above.isEmpty && model.screenText.contains("did hello there"))

        // At a prompt a message is refused, and keys answer it.
        model.draft = "ask ls"
        await model.send()
        await eventually("asked", within: 10) {
            model.atPrompt && model.screenText.contains("Do you want to run ls?")
        }
        #expect(model.needs == "permission" && !model.canSend)
        let asked = try #require(model.shown)
        await #expect {
            try await client.send(
                agent: "agent-1",
                SendRequest(requestId: UUID().uuidString, epoch: asked.epoch, text: "yes please"))
        } throws: { error in
            (error as? CompanionError)?.kind == .agentNeedsInput
        }
        await model.press(.digit(1))
        #expect(model.notice == nil, "\(String(describing: model.notice))")
        await eventually("answered", within: 10) { logged("yes ls") == 1 }
        #expect(logged("key 1") == 1)

        // A key for a prompt that is no longer there is refused.
        await eventually("done", within: 10) { model.status != .working && !model.atPrompt }
        model.draft = "ask rm"
        await model.send()
        await eventually("asked again", within: 10) {
            model.atPrompt && model.screenText.contains("Do you want to run rm?")
        }
        await #expect {
            try await client.press(
                agent: "agent-1",
                KeyRequest(
                    requestId: UUID().uuidString, epoch: asked.epoch, screen: asked.screen,
                    key: .digit(1)))
        } throws: { error in
            (error as? CompanionError)?.kind == .screenChanged
        }
        #expect(logged("yes rm") == 0)
        // Two keys in a row, each for the screen read after the last.
        await model.press(.space)
        #expect(model.notice == nil, "\(String(describing: model.notice))")
        await model.press(.esc)
        #expect(model.notice == nil, "\(String(describing: model.notice))")
        await eventually("refused", within: 10) { logged("no rm") == 1 }

        // Interrupt it while it works.
        await eventually("done", within: 10) { model.status != .working && !model.atPrompt }
        model.draft = "work"
        await model.send()
        await eventually("working", within: 10) { model.status == .working }
        await model.interrupt()
        #expect(model.notice == nil, "\(String(describing: model.notice))")
        await eventually("stopped", within: 10) { model.status != .working }
        #expect(logged("key esc") >= 2, "one for the prompt, one or more to stop it")

        // History holds what is on the screen (the prompts cleared what
        // was there before them).
        let history = try await client.history(agent: "agent-1", lines: 200)
        #expect(history.text.contains("did ask rm") && history.text.contains("did work"))

        // A shell is never typed into: not a shell tab, …
        _ = try scratch.startTerminal(
            id: "shell-1", kind: "shell", label: "Shell", argv: ["/bin/sh"])
        try await Task.sleep(for: .milliseconds(500))
        await #expect {
            try await client.screen(agent: "shell-1", since: nil)
        } throws: { error in
            (error as? CompanionError)?.kind == .notAnAgent
        }
        for attempt in 0..<3 {
            await #expect {
                let id = UUID().uuidString
                switch attempt {
                case 0:
                    _ = try await client.send(
                        agent: "shell-1",
                        SendRequest(requestId: id, epoch: asked.epoch, text: "touch pwned"))
                case 1:
                    _ = try await client.press(
                        agent: "shell-1",
                        KeyRequest(requestId: id, epoch: asked.epoch, screen: "none", key: .enter))
                default:
                    _ = try await client.interrupt(
                        agent: "shell-1", InterruptRequest(requestId: id, epoch: asked.epoch))
                }
            } throws: { error in
                (error as? CompanionError)?.kind == .shellInputOff
            }
        }

        // … nor an agent's terminal once a shell is what runs in it.
        model.draft = "become-a-shell"
        await model.send()
        await eventually("a shell", within: 15) { model.refusal == .shellInputOff }
        #expect(model.keyboard == .leavingShellMode && !model.canWrite)
        await model.press(.esc)
        #expect(model.notice?.kind == .shellInputOff, "\(String(describing: model.notice))")
        let repo = try #require(scratch.repo)
        #expect(!FileManager.default.fileExists(atPath: "\(repo)/pwned"))
        model.setVisible(false)

        // An agent that has ended can be read and not answered.
        _ = try scratch.startDemoAgent(id: "agent-2", label: "Short")
        let other = AgentScreenModel(agentID: "agent-2", access: access, timing: timing) {
            client
        }
        other.setVisible(true)
        await eventually("read", within: 20) { other.keyboard == .all }
        other.draft = "quit"
        await other.send()
        await eventually("ended", within: 15) { other.refusal == .agentNotRunning }
        #expect(other.status == .exited && other.keyboard == .none)
        #expect(other.reading == .live && other.screenText.contains("ready"))
        other.setVisible(false)
    }

    /// Session 8: watch a terminal's output arrive, type into an agent, and
    /// see a shell refuse typing until the Mac's switch allows it, through
    /// the model the terminal screen draws from.
    @MainActor @Test func aTerminalIsWatchedAndTypedInto() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.addRepository()
        try await scratch.start()
        let vault = KeyVault(store: MemoryStore(), kind: .software)
        let (codeId, code) = try scratch.showCode()
        let pairing = try Pairing(code: code, vault: vault)
        async let allowed: Void = scratch.allow(codeId: codeId, phone: pairing.key)
        let mac = try await pairing.complete(phoneName: "Integration phone")
        try await allowed
        let client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints,
            key: try vault.load(mac.keyReference), configuration: .quick())
        // Without a session the switch is not said; with one, it is off.
        #expect(try await client.fetchHello().shellInput == nil)
        let hello = try await client.fetchHelloWithSession()
        #expect(hello.supports(.terminalStream) && hello.supports(.terminalInput))
        #expect(hello.shellInput == false)
        let access = TerminalAccess(hello: hello)
        #expect(access == TerminalAccess(stream: true, input: true, shellInput: false))
        let repo = try #require(scratch.repo)

        /// A model in front, with what it drew as text.
        final class Drawn { var text = "" }
        func open(_ id: String, agent: Bool) -> (TerminalStreamModel, Drawn) {
            let model = TerminalStreamModel(terminalID: id, isAgent: agent, access: access) {
                client
            }
            let drawn = Drawn()
            model.onDraw = { draw in
                if case .output(let bytes) = draw {
                    drawn.text += String(decoding: bytes, as: UTF8.self)
                }
            }
            model.setVisible(true)
            return (model, drawn)
        }

        // An agent: watched from its repaint, and typed into with no switch.
        _ = try scratch.startDemoAgent(id: "agent-1", label: "Worker")
        let (agent, agentScreen) = open("agent-1", agent: true)
        await eventually("the agent's screen", within: 20) {
            agent.typing == .allowed && agentScreen.text.contains("ready")
        }
        let size = try #require(agent.size)
        #expect(size.columns > 0 && size.rows > 0 && agent.phase == .live)
        agent.type(Data("hello there".utf8))
        agent.type(Data([0x0d]))
        await eventually("typed into the agent", within: 10) {
            scratch.agentLog.filter { $0 == "line hello there" }.count == 1
        }
        // Its output arrives as it is written.
        await eventually("the agent's answer", within: 10) {
            agentScreen.text.contains("did hello there")
        }
        #expect(agent.notice == nil, "\(String(describing: agent.notice))")
        agent.setVisible(false)

        // A shell that prints when told to, then waits at its prompt.
        let trigger = scratch.dir.appending(path: "build")
        _ = try scratch.startTerminal(
            id: "shell-1", kind: "shell", label: "Shell",
            argv: [
                "/bin/sh", "-c",
                "while [ ! -e '\(trigger.path)' ]; do sleep 0.02; done; echo built in 3s; exec /bin/sh",
            ])
        let (shell, shellScreen) = open("shell-1", agent: false)
        await eventually("the shell's screen", within: 20) { shell.phase == .live }
        #expect(!shellScreen.text.contains("built in 3s"))
        try #require(FileManager.default.createFile(atPath: trigger.path, contents: nil))
        await eventually("output arriving", within: 10) {
            shellScreen.text.contains("built in 3s")
        }

        // The switch is off: watch-only, and the daemon refuses what a
        // phone types anyway.
        await eventually("watch-only", within: 5) { shell.typing == .shellsOff }
        #expect(!shell.helloIsStale)
        shell.type(Data("touch pwned\r".utf8))
        let raw = client.openTerminal(id: "shell-1", history: 0)
        var updates = raw.updates.makeAsyncIterator()
        let opening = try await read(&updates, within: 10) {
            if case .message(.input) = $0 { return true }
            return false
        }
        #expect(opening.last == .message(.input(refused: .shellInputOff)))
        raw.type(Data("touch pwned\r".utf8))
        let refusal = try await read(&updates, within: 10) {
            if case .message(.refused) = $0 { return true }
            return false
        }
        guard case .message(.refused(let kind, _))? = refusal.last else { return }
        #expect(kind == .shellInputOff)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: "\(repo)/pwned"))

        // Turned on, on the Mac: the stream says so, `hello` is asked
        // again, and the shell takes a command.
        try scratch.allowShells(true)
        await eventually("the stream saying so", within: 5) { shell.helloIsStale }
        #expect(shell.typing == .shellsOff, "not before hello agrees")
        let on = try await client.fetchHelloWithSession()
        #expect(on.shellInput == true)
        shell.access = TerminalAccess(hello: on)
        #expect(shell.typing == .allowed)
        shell.type(Data("touch typed-from-phone\r".utf8))
        await eventually("a command run", within: 10) {
            FileManager.default.fileExists(atPath: "\(repo)/typed-from-phone")
        }
        #expect(shell.notice == nil, "\(String(describing: shell.notice))")

        // A key is timed to its echo, as the app's Debug measurement does.
        let echo = try #require(await shell.measureEcho(count: 20, gap: .milliseconds(20)))
        print("latency: loopback, \(echo)")
        #expect(echo.count >= 18, "\(echo)")

        // Turned off again: typing stops at once, on the open stream too.
        try scratch.allowShells(false)
        _ = try await read(&updates, within: 10) { $0 == .message(.input(refused: nil)) }
        await eventually("watch-only again", within: 5) { shell.typing == .shellsOff }
        raw.type(Data("touch pwned-later\r".utf8))
        _ = try await read(&updates, within: 10) {
            if case .message(.refused(.shellInputOff, _)) = $0 { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: "\(repo)/pwned-later"))
        raw.close()

        // Its program ends: the stream says so, and is over.
        try scratch.allowShells(true)
        shell.access = TerminalAccess(hello: try await client.fetchHelloWithSession())
        await eventually("typing again", within: 5) { shell.typing == .allowed }
        shell.type(Data("exit 3\r".utf8))
        await eventually("the end", within: 10) { shell.phase == .ended(.exited(code: 3)) }
        #expect(shell.typing == .notNow)

        // Opened once it has ended, it is refused, and tried again.
        let (after, _) = open("shell-1", agent: false)
        await eventually("refused", within: 10) {
            if case .interrupted(let why) = after.phase { return why.contains("ended") }
            return false
        }
        after.setVisible(false)
        // And one the Mac never had is gone for good.
        let (never, _) = open("no-such-terminal", agent: false)
        await eventually("gone", within: 10) { never.phase == .ended(.gone) }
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

/// Follows the stream as the app does, building the list's view model from
/// each update, and waits for it to show something.
@MainActor
final class ListWatcher {
    private(set) var state = LiveState()
    private(set) var list: AgentListModel
    private let hello: Hello
    private var changed: [CheckedContinuation<Void, Never>] = []

    init(hello: Hello) {
        self.hello = hello
        list = AgentListModel(LiveState(), hello: hello)
    }

    func follow(_ updates: AsyncStream<CompanionClient.StreamUpdate>) async {
        for await update in updates {
            guard case .event(let event) = update else { continue }
            state.apply(event)
            list = AgentListModel(state, hello: hello)
            let waiting = changed
            changed = []
            waiting.forEach { $0.resume() }
        }
    }

    func until(
        _ what: String, within seconds: Double, _ wanted: @Sendable (AgentListModel) -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                let waiting = self.changed
                self.changed = []
                waiting.forEach { $0.resume() }
            }
        }
        defer { ticker.cancel() }
        while !wanted(list) {
            if ContinuousClock.now > deadline {
                Issue.record("timed out waiting for \(what); the list is \(list)")
                throw TimedOut()
            }
            await withCheckedContinuation { changed.append($0) }
        }
    }
}
