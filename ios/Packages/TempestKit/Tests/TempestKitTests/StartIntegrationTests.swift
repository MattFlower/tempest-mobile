import Foundation
import Testing

@testable import TempestKit

extension Scratch {
    /// A stand-in for Claude that the daemon can start: it writes down where
    /// it was started and with what, asks whether the folder is trusted
    /// while there is a file `<itself>.asks`, as Claude does in a new one,
    /// and then waits for lines.
    static let startableAgent = #"""
        #!/bin/sh
        log="$0.log"
        status() { printf '\033]7501;state=%s:app=claude\033\\' "$1"; }
        {
          echo "started in $PWD"
          for a in "$@"; do printf 'arg %s\n' "$a"; done
        } >> "$log"
        if [ -e "$0.asks" ]; then
          printf '\033[H\033[2J Accessing workspace:\r\n\r\n %s\r\n\r\n Is this a project you created or one you trust?\r\n\r\n ❯ 1. Yes, I trust this folder\r\n   2. No, exit\r\n\r\n Enter to confirm · Esc to cancel\r\n' "$PWD"
          stty -icanon -echo -icrnl min 1 time 0
          k=$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
          stty sane
          echo "trust $k" >> "$log"
          case "$k" in 1b|32) exit 1;; esac
          printf '\033[H\033[2J'
        fi
        status idle
        echo "ready to go"
        while IFS= read -r line; do echo "line $line" >> "$log"; done
        """#

    private var agent: URL { dir.appending(path: "claude") }

    /// The stand-in as the Mac's Claude, and worktrees in the scratch
    /// folder. `prepare` runs in each new worktree.
    func setUpStarting(prepare: String = "") throws {
        try addRepository()
        let real = try #require(realpath(dir.path, nil).map { String(cString: $0) })
        try #require(
            FileManager.default.createFile(
                atPath: agent.path, contents: Data(Self.startableAgent.utf8),
                attributes: [.posixPermissions: 0o755]))
        // None of the Mac's own agents: these would be asked for models.
        let config = ["claudePath": agent.path, "workspaceRoot": "\(real)/worktrees"]
            .merging(
                ["codex", "pi", "antigravity", "vibe"].map { ("\($0)Path", "/nowhere/\($0)") }
            ) {
                first, _ in first
            }
        let data = dir.appending(path: "data")
        var settings: [String: Any] = config
        settings["claudeArgs"] = [String]()
        try JSONSerialization.data(withJSONObject: settings).write(
            to: data.appending(path: "config.json"))
        if !prepare.isEmpty {
            try JSONSerialization.data(
                withJSONObject: [try #require(repo): ["prepareScript": prepare]]
            ).write(to: data.appending(path: "repo-settings.json"))
        }
    }

    func asksForTrust() {
        FileManager.default.createFile(atPath: agent.path + ".asks", contents: nil)
    }

    /// Times the stand-in was started.
    var agentStarts: Int { agentLog.filter { $0.hasPrefix("started in ") }.count }

    /// The worktrees git knows, the repository itself left out.
    var madeWorktrees: [String] {
        let root = dir.appending(path: "worktrees")
        let found = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (found?.allObjects as? [URL] ?? [])
            .filter { $0.lastPathComponent == ".git" }
            .map { $0.deletingLastPathComponent().lastPathComponent }
    }
}

/// A phone paired with a scratch Mac, following it as the app does.
@MainActor
final class RealPhone {
    let client: CompanionClient
    let hello: Hello
    let phoneId: String
    let store = MemoryStarts()
    private(set) var live = LiveState()
    private(set) var isLive = false
    private var following: Task<Void, Never>?
    var ends: [StartModel.Destination] = []

    init(_ scratch: Scratch) async throws {
        let vault = KeyVault(store: MemoryStore(), kind: .software)
        let (codeId, code) = try scratch.showCode()
        let pairing = try Pairing(code: code, vault: vault)
        async let allowed: Void = scratch.allow(codeId: codeId, phone: pairing.key)
        let mac = try await pairing.complete(phoneName: "Integration phone")
        try await allowed
        client = CompanionClient(
            fingerprint: mac.fingerprint, endpoints: mac.pairedEndpoints,
            key: try vault.load(mac.keyReference), configuration: .quick())
        hello = try await client.fetchHello()
        phoneId = mac.phoneId
        following = Task { [weak self, client] in
            for await update in client.events() {
                guard let self else { return }
                switch update {
                case .event(let event):
                    self.live.apply(event)
                    self.isLive = true
                case .disconnected, .connecting: self.isLive = false
                case .connected, .heartbeat: break
                }
            }
        }
    }

    deinit { following?.cancel() }

    /// The app, opened on what it kept.
    func open() -> StartModel {
        var timing = StartModel.Timing()
        timing.poll = .milliseconds(100)
        // Weakly: what a model is asking may end after the test has.
        let gone = StartModel.Mac(
            api: nil, isLive: false, live: LiveState(), hello: nil, phoneId: "")
        let model = StartModel(macID: "mac", store: store, timing: timing) { [weak self] in
            guard let self else { return gone }
            return StartModel.Mac(
                api: client, isLive: isLive, live: live, hello: hello, phoneId: phoneId)
        }
        model.onEnd = { [weak self] in self?.ends.append($0) }
        return model
    }

    /// The form, ready to send.
    func form(_ prompt: String) async -> StartModel {
        let model = open()
        await eventually("the repository's worktree", within: 20) { !live.worktrees.isEmpty }
        model.open()
        await eventually("the agents", within: 30) { model.draft.kind == .claude }
        model.draft.prompt = prompt
        return model
    }
}

/// Starting work against a real daemon (session 9). Each test has its own,
/// so they run beside each other.
@MainActor
@Suite(
    .enabled(if: RealDaemon.available, "needs TEMPEST_COMPANION_BIN and hc"),
    .timeLimit(.minutes(2)))
struct StartIntegrationTests {
    @Test func anAgentStartsOnceAndItsFirstQuestionIsAnswered() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.setUpStarting()
        scratch.asksForTrust()
        try await scratch.start()
        let phone = try await RealPhone(scratch)
        let model = await phone.form("Look at the login\nand 'quote' $(touch pwned)")
        #expect(model.access == StartAccess(launch: true, createWorktree: true))
        #expect(model.draft.worktree?.repoName == "demo-app")
        model.choose(model: "opus")
        model.draft.plans = true
        model.start()
        await eventually("the agent opens", within: 30) { !phone.ends.isEmpty }
        guard case .agent(let id) = try #require(phone.ends.first) else {
            Issue.record("\(phone.ends)")
            return
        }
        await eventually("it runs", within: 10) { scratch.agentStarts == 1 }
        let log = scratch.agentLog
        for argument in ["opus", "plan", "Look at the login"] {
            #expect(log.contains("arg \(argument)"), "\(log)")
        }
        await eventually("it is in the list", within: 10) {
            phone.live.agents.contains { $0.id == id && $0.requestId != nil }
        }

        // What the user sees first: its question, which the agent screen
        // answers as it does any other.
        var timing = AgentScreenModel.Timing()
        timing.poll = .milliseconds(100)
        let screen = AgentScreenModel(
            agentID: id, access: AgentAccess(hello: phone.hello), timing: timing
        ) { phone.client }
        screen.setVisible(true)
        await eventually("the question", within: 20) {
            screen.screenText.contains("Yes, I trust this folder")
        }
        // Until the login shell it is started through has become it, the
        // daemon can't tell it from a shell, and takes no keys for it.
        await eventually("its keys", within: 10) { screen.keyboard == .all }
        await screen.press(.enter)
        #expect(screen.notice == nil, "\(String(describing: screen.notice))")
        await eventually("it is answered", within: 10) { scratch.agentLog.contains("trust 0d") }
        await eventually("it goes on", within: 10) { screen.screenText.contains("ready to go") }
    }

    /// The user taps Start and puts the phone away while the repository's
    /// prepare script runs; the app is closed and opened again.
    @Test func aSlowWorktreeIsMadeOnceThoughTheAppIsClosed() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.setUpStarting(prepare: "sleep 3")
        try await scratch.start()
        let phone = try await RealPhone(scratch)
        do {
            let model = await phone.form("Fix the login page")
            model.draft.place = .newWorktree
            model.draft.title = "The login"
            #expect(model.worktreeName == "login")
            model.start()
            await eventually("git has made it", within: 20) { scratch.madeWorktrees == ["login"] }
            #expect(scratch.agentStarts == 0)
            model.leave()
        }
        let model = phone.open()
        let id = try #require(model.starts.first?.id)
        await eventually("it has ended", within: 30) { model[id]?.outcome != nil }
        guard case .started(let agent) = model[id]?.outcome else {
            Issue.record("\(String(describing: model[id]))")
            return
        }
        await eventually("it runs", within: 10) { scratch.agentStarts == 1 }
        #expect(scratch.madeWorktrees == ["login"] && phone.ends.isEmpty)
        await eventually("it is listed", within: 10) {
            phone.live.agents.contains { $0.id == agent && $0.requestId == id }
        }
        #expect(phone.live.worktrees.contains { $0.title == "The login" })
        #expect(!phone.store.text.contains("Fix the login page"))
    }

    /// The daemon is killed while the prepare script runs: the worktree is
    /// there, and its agent never was. Then it is started in it.
    @Test func aDaemonKilledInTheMiddleLeavesAWorktreeToStartIn() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.setUpStarting(prepare: "touch '\(scratch.dir.path)/preparing'; sleep 2")
        try await scratch.start()
        let phone = try await RealPhone(scratch)
        let model = await phone.form("Fix it")
        model.draft.place = .newWorktree
        model.draft.name = "cut-short"
        model.start()
        // Git is done by then. Killed sooner, it takes back what it made.
        await eventually("its prepare script runs", within: 20) {
            FileManager.default.fileExists(atPath: scratch.dir.appending(path: "preparing").path)
        }
        scratch.killDaemon()
        try await scratch.startDaemon()
        await eventually("the form is back", within: 40) { model.notice != nil }
        #expect(model.notice?.title == "cut-short is made, but Claude didn't start")
        #expect(model.draft.worktree?.name == "cut-short" && model.draft.prompt == "Fix it")
        #expect(scratch.agentStarts == 0)
        await eventually("it can start", within: 20) { model.canStart }
        model.start()
        await eventually("the agent opens", within: 30) { !phone.ends.isEmpty }
        await eventually("it runs", within: 10) { scratch.agentStarts == 1 }
        #expect(scratch.agentLog.contains { $0.hasSuffix("/cut-short") })
        #expect(scratch.madeWorktrees == ["cut-short"])
    }

    /// The daemon restarts before the phone has heard that the agent
    /// started: it is found by its id, and not started again.
    @Test func anAgentStartedBeforeARestartIsFound() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        try scratch.setUpStarting()
        try await scratch.start()
        let phone = try await RealPhone(scratch)
        let first = await phone.form("Look around")
        first.start()
        let id = try #require(first.watched)
        // What is kept as it is sent: all there is, had the app been closed
        // before the answer came.
        let kept = phone.store.kept.withLock { $0 }
        await eventually("it has ended", within: 30) { !phone.ends.isEmpty }
        await eventually("it runs", within: 10) { scratch.agentStarts == 1 }
        scratch.stopDaemon()
        phone.store.kept.withLock { $0 = kept }
        try await scratch.startDaemon()
        let model = phone.open()
        #expect(model.starts.map(\.id) == [id])
        await eventually("it is found", within: 40) { model[id]?.outcome != nil }
        #expect(
            phone.ends
                == model[id]?.outcome.map { outcome in
                    if case .started(let agent) = outcome { [.agent(agent)] } else { [] }
                })
        #expect(scratch.agentStarts == 1)
    }

    /// Without an agent, with what the daemon refuses, and with an agent
    /// that fails in a worktree that was made.
    @Test func whatTheDaemonRefusesIsSaid() async throws {
        let scratch = try Scratch()
        defer { scratch.stop() }
        // Takes the agent away once that worktree is made.
        try scratch.setUpStarting(
            prepare: "case \"$PWD\" in */lonely) rm '\(scratch.dir.path)/claude';; esac")
        try await scratch.start()
        let phone = try await RealPhone(scratch)
        let model = await phone.form("Carry on")
        #expect(model.options?.agents.first { $0.kind == .vibe } == nil)
        model.draft.place = .newWorktree
        model.draft.name = "branchy"
        model.draft.branch = .existing
        model.draft.branchName = "no-such"
        model.start()
        await eventually("no such branch", within: 30) { model.notice != nil }
        #expect(model.notice?.kind == .branchNotFound && scratch.madeWorktrees.isEmpty)
        model.take(.makeBranch)
        model.draft.startsAgent = false
        model.start()
        await eventually("it is made", within: 30) { !phone.ends.isEmpty }
        let made = try #require(phone.live.worktrees.first { $0.name == "branchy" })
        #expect(phone.ends == [.worktree(made.id)] && scratch.agentStarts == 0)

        model.open()
        model.draft.place = .newWorktree
        model.draft.startsAgent = true
        model.draft.name = "lonely"
        model.draft.prompt = "Carry on"
        model.start()
        await eventually("it is said", within: 30) { model.notice != nil }
        #expect(model.notice?.title == "lonely is made, but Claude didn't start")
        #expect(model.draft.place == .worktree && model.draft.worktree?.name == "lonely")
        #expect(scratch.madeWorktrees.sorted() == ["branchy", "lonely"])
        #expect(model.draft.prompt == "Carry on")
    }
}
