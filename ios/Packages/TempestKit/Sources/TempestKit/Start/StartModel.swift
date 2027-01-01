import Foundation
import Observation

/// Starting work on one Mac: what the user is filling in, and what they
/// have asked for, until they have seen how it ended. No SwiftUI.
///
/// The rules it keeps are the daemon's (tempest3 `docs/companion-api.md`,
/// "Starting work"):
///
/// - **Never twice.** Each thing the user asks for gets a new request id,
///   kept on the phone before it is sent. The same id is sent again only to
///   ask what came of that one: it got no answer, or is still under way.
/// - **Only while the Mac remembers.** The daemon keeps ids for an hour and
///   forgets them all when it restarts. After that nothing is sent again:
///   what came of it is looked up in the Mac's lists, by the id an agent
///   carries and the name a worktree has.
/// - **Never by itself.** A start that came to nothing, or may have, is put
///   back in the form or said so. Starting it again is the user's to do.
@MainActor
@Observable
public final class StartModel {
    /// The Mac, as it is when asked.
    public struct Mac {
        /// Nil while nothing can be asked of it.
        public var api: (any StartAPI)?
        /// Whether `live` is so now.
        public var isLive: Bool
        public var live: LiveState
        public var hello: Hello?
        public var phoneId: String

        public init(
            api: (any StartAPI)?, isLive: Bool, live: LiveState, hello: Hello?, phoneId: String
        ) {
            self.api = api
            self.isLive = isLive
            self.live = live
            self.hello = hello
            self.phoneId = phoneId
        }
    }

    /// Timings, the clock and the ids, so tests can fix them.
    public struct Timing: Sendable {
        /// Between two looks whether the Mac is there, and between two
        /// requests about one start.
        public var poll: Duration = .seconds(1)
        /// How long the Mac may be away before that is said.
        public var patience: TimeInterval = 3
        /// How long after the tap one that was never answered is asked
        /// about. The daemon's doc says to give up after ten minutes.
        public var askWindow: TimeInterval = 600
        /// The same for one the Mac said is under way: well inside the hour
        /// for which the daemon keeps ids.
        public var workingWindow: TimeInterval = 50 * 60
        /// How long a restarted daemon gets to find its worktrees.
        public var lookWindow: TimeInterval = 20
        /// What is written is saved this long after the last key.
        public var saveDelay: Duration = .milliseconds(500)
        public var now: @Sendable () -> Date = { Date() }
        public var makeID: @Sendable () -> String = { UUID().uuidString.lowercased() }

        public init() {}
    }

    /// Where to take the user once what they wait for has ended.
    public enum Destination: Sendable, Equatable {
        case agent(String)
        /// The list, with this worktree in sight.
        case worktree(String)
        case list
    }

    public enum Field: Sendable, Hashable {
        case worktree, repository, agent, model, prompt, name, title, branch
    }

    /// What is kept on the phone.
    private struct Kept: Codable {
        var draft = StartDraft()
        var choices = StartChoices()
        var starts: [WorkStart] = []
        var options: LaunchOptions?
    }

    public let macID: String

    // MARK: The form

    public var draft: StartDraft { didSet { if draft != oldValue { saveSoon() } } }
    /// What to say over the form: why the last try came to nothing.
    public private(set) var notice: StartNotice?
    /// What the Mac has to start with. From the last time until it answers.
    public private(set) var options: LaunchOptions?
    public private(set) var isLoadingOptions = false
    /// Why they could not be had, when there are none to show.
    public private(set) var optionsProblem: String?

    // MARK: What was asked for

    /// Oldest first.
    public private(set) var starts: [WorkStart]
    public private(set) var progress: [String: StartProgress] = [:]
    /// The one the user is waiting for, with the sheet up.
    public private(set) var watched: String?

    /// Told where to take the user when what they wait for has ended.
    @ObservationIgnored public var onEnd: (Destination) -> Void = { _ in }
    /// Keeps the app running while a request is out, if it leaves the
    /// screen: the user taps Start and puts the phone away. What it gives
    /// back is called when the answer is in.
    @ObservationIgnored public var keepAwake: () -> () -> Void = { {} }

    @ObservationIgnored private var choices: StartChoices
    @ObservationIgnored private let mac: () -> Mac
    @ObservationIgnored private let store: any StartStore
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var followers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    private enum Keeping {
        case on
        /// What was kept could not be read, and is left as it is until it can.
        case unread
        /// The Mac was removed.
        case off
    }
    @ObservationIgnored private var keeping = Keeping.unread

    public init(
        macID: String, store: any StartStore, timing: Timing = Timing(),
        mac: @escaping () -> Mac
    ) {
        self.macID = macID
        self.store = store
        self.timing = timing
        self.mac = mac
        draft = StartDraft()
        choices = StartChoices()
        starts = []
        catchUp()
    }

    /// Read what was kept. Again, if it could not be read when the app was
    /// opened: iOS may open one before the phone is first unlocked.
    private func catchUp() {
        guard keeping == .unread else { return }
        var kept = Kept()
        do {
            if let data = try store.read(mac: macID) {
                kept = (try? JSONDecoder().decode(Kept.self, from: data)) ?? Kept()
            }
        } catch {
            return
        }
        keeping = .on
        if !draft.hasText { draft = kept.draft }
        choices = kept.choices
        options = options ?? kept.options
        // Good news of days ago is no news.
        let still = kept.starts.filter { start in
            switch start.outcome {
            case .started, .made: timing.now().timeIntervalSince(start.askedAt) < 86400
            default: true
            }
        }
        starts = still + starts
        for start in still where start.outcome == nil { follow(start.id) }
    }

    /// The Mac was removed from the phone: nothing of it is kept.
    public func forget() {
        followers.values.forEach { $0.cancel() }
        followers = [:]
        saving?.cancel()
        keeping = .off
        starts = []
        try? store.delete(mac: macID)
    }

    // MARK: What there is to choose from

    public var access: StartAccess { StartAccess(hello: mac().hello) }

    /// This Mac's own worktrees, by repository, in the list's order. Not
    /// those on SSH hosts, where the phone can't start anything, nor those
    /// hidden from the sidebar.
    public var worktreeGroups: [WorktreeGroup] {
        var groups: [WorktreeGroup] = []
        for worktree in localWorktrees where !worktree.hidden {
            if let index = groups.firstIndex(where: { $0.id == worktree.repoId }) {
                groups[index].worktrees.append(worktree)
            } else {
                groups.append(
                    WorktreeGroup(
                        id: worktree.repoId, name: worktree.repoName, worktrees: [worktree]))
            }
        }
        return groups
    }

    public struct WorktreeGroup: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var worktrees: [Worktree]
    }

    private var localWorktrees: [Worktree] { mac().live.worktrees.filter { $0.host == nil } }

    /// The few used last: from this phone, then by the newest agents.
    public var recentWorktrees: [Worktree] {
        let known = localWorktrees
        return recent(choices.worktrees, then: \.worktreeId).compactMap { id in
            known.first { $0.id == id }
        }
        .prefix(3).map { $0 }
    }

    public var repositories: [Repository] {
        if let options { return options.repositories }
        // Until the Mac has said: those of its worktrees.
        return worktreeGroups.map {
            Repository(id: $0.id, name: $0.name, path: "", vcs: "git")
        }
    }

    public var recentRepositories: [Repository] {
        let known = repositories
        let repoOf = Dictionary(
            localWorktrees.map { ($0.id, $0.repoId) }, uniquingKeysWith: { first, _ in first })
        return recent(choices.repositories) { $0.worktreeId.flatMap { repoOf[$0] } }
            .compactMap { id in known.first { $0.id == id } }
            .prefix(3).map { $0 }
    }

    /// `chosen`, then what the newest agents run in, once each.
    private func recent(_ chosen: [String], then place: (Agent) -> String?) -> [String] {
        let agents = mac().live.agents.filter { $0.host == nil }
            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        var seen = Set<String>()
        return (chosen + agents.compactMap(place)).filter { seen.insert($0).inserted }
    }

    public var repository: Repository? {
        draft.repoId.flatMap { id in repositories.first { $0.id == id } }
    }

    /// What is on offer of the agent chosen.
    public var agent: AgentOption? {
        draft.kind.flatMap { kind in options?.agents.first { $0.kind == kind } }
    }

    /// The efforts the chosen model takes, or the agent when it has none of
    /// its own.
    public var efforts: [String] {
        guard let agent else { return draft.effort.map { [$0] } ?? [] }
        return agent.models.first { $0.id == draft.model }?.efforts ?? agent.efforts
    }

    /// Whether an agent is to be started, here or in the new worktree.
    public var startsAgent: Bool {
        draft.place == .worktree || (draft.startsAgent && access.launch)
    }

    /// Whether the new worktree can have a new branch of a name of its own.
    /// A Jujutsu workspace has none.
    public var canNameBranch: Bool { repository?.vcs != "jj" }

    // MARK: Filling in

    /// The form is about to be shown, from the list or from a worktree in
    /// it. Half a prompt is as it was left; with nothing written, it begins
    /// with what was used last.
    public func open(in worktree: Worktree? = nil) {
        catchUp()
        watched = nil
        notice = nil
        if !draft.hasText {
            draft = StartDraft()
            draft.place = choices.place
            draft.worktree = recentWorktrees.first.map(WorktreeChoice.init)
            draft.repoId = recentRepositories.first?.id
        }
        if let worktree {
            draft.place = .worktree
            draft.worktree = WorktreeChoice(worktree)
        }
        fillIn()
        Task { await loadOptions() }
    }

    /// Choose what is not chosen yet, as soon as there is something to
    /// choose from. Nothing that is chosen changes under the user.
    public func fillIn() {
        let access = access
        if access.any {
            if !access.launch { draft.place = .newWorktree }
            if !access.createWorktree { draft.place = .worktree }
        }
        if draft.worktree == nil {
            draft.worktree = (recentWorktrees.first ?? worktreeGroups.first?.worktrees.first)
                .map(WorktreeChoice.init)
        }
        if draft.repoId == nil {
            draft.repoId = (recentRepositories.first ?? repositories.first)?.id
        }
        if draft.kind == nil {
            if let options {
                let usable = options.agents.filter { $0.refused == nil }.map(\.kind)
                let wanted = [choices.kind, .claude].compactMap { $0 }
                if let kind = wanted.first(where: usable.contains) ?? usable.first { choose(kind) }
            } else if let kind = choices.kind {
                choose(kind)
            }
        }
        dropUnknownEffort()
    }

    /// Another agent: with the model and effort it had the last time.
    public func choose(_ kind: AgentKind) {
        let last = choices.agents[kind.rawValue] ?? StartChoices.AgentChoice()
        draft.kind = kind
        draft.model = last.model
        draft.effort = last.effort
        draft.plans = draft.plans && (agent?.planMode ?? false)
        dropUnknownEffort()
    }

    public func choose(model: String) {
        draft.model = model.trimmingCharacters(in: .whitespaces)
        dropUnknownEffort()
    }

    /// The Mac refuses an effort the model does not take.
    private func dropUnknownEffort() {
        if agent != nil, let effort = draft.effort, !efforts.contains(effort) {
            draft.effort = nil
        }
    }

    /// Ask the Mac what there is. What is shown meanwhile is from before.
    public func loadOptions() async {
        guard access.launch, !isLoadingOptions, let api = mac().api else { return }
        isLoadingOptions = true
        defer { isLoadingOptions = false }
        do {
            let answer = try await api.launchOptions()
            optionsProblem = nil
            if options != answer {
                options = answer
                saveSoon()
            }
            fillIn()
        } catch {
            optionsProblem = CompanionError.from(error).localizedDescription
        }
    }

    // MARK: What is wrong with it

    /// The name the new worktree gets: what was typed, or one made from the
    /// title or the prompt.
    public var worktreeName: String {
        draft.name.isEmpty ? suggestedName : draft.name
    }

    public var suggestedName: String {
        let title = draft.title.trimmingCharacters(in: .whitespaces)
        let text = title.isEmpty ? (startsAgent ? draft.prompt : "") : title
        return StartRules.suggestedName(for: text, taken: takenNames)
    }

    /// The names the repository has worktrees of, or is getting, in lower
    /// case: the Mac's disk may not tell upper case from lower.
    private var takenNames: Set<String> {
        let under = starts.compactMap { start -> String? in
            guard case .create(let request) = start.request, start.outcome == nil,
                request.repoId == draft.repoId
            else { return nil }
            return request.name.lowercased()
        }
        return Set(
            localWorktrees.filter { $0.repoId == draft.repoId }.map { $0.name.lowercased() }
                + under)
    }

    /// The worktree that has the name asked for already.
    public var namesake: WorktreeChoice? {
        let name = worktreeName.lowercased()
        return localWorktrees.first { $0.repoId == draft.repoId && $0.name.lowercased() == name }
            .map(WorktreeChoice.init)
    }

    /// What the Mac would refuse, for people, by field. Nothing is started
    /// until these are gone.
    public var problems: [Field: String] {
        var problems: [Field: String] = [:]
        let mac = mac()
        if draft.place == .worktree {
            if mac.isLive, !mac.live.worktrees.isEmpty, let chosen = draft.worktree,
                !localWorktrees.contains(where: { $0.id == chosen.id })
            {
                problems[.worktree] = "\(chosen.name) is no longer on the Mac. Choose another."
            }
        } else {
            if options != nil, draft.repoId != nil, repository == nil {
                problems[.repository] = "This repository is no longer in Tempest. Choose another."
            }
            if !draft.name.isEmpty {
                if let problem = StartRules.name(draft.name) {
                    problems[.name] = problem
                } else if takenNames.contains(draft.name.lowercased()) {
                    problems[.name] = "There is a worktree called \(draft.name) already."
                }
            }
            if !draft.title.isEmpty { problems[.title] = StartRules.title(draft.title) }
            if !draft.branchName.isEmpty, draft.branch == .existing || canNameBranch {
                problems[.branch] = StartRules.branch(draft.branchName)
            }
        }
        if startsAgent {
            if let options, let kind = draft.kind {
                if let agent {
                    if agent.refused != nil {
                        problems[.agent] = "\(agent.name) can't be started from the phone."
                    }
                } else if !options.agents.isEmpty {
                    problems[.agent] = "\(kind.displayName) isn't installed on the Mac."
                }
            }
            if !draft.model.isEmpty { problems[.model] = StartRules.model(draft.model) }
            // With room for the id and the epoch, which it does not have yet.
            let size = request(id: "", epoch: "").map(Self.size) ?? 0
            if size > StartRules.mostBytes - 128 {
                problems[.prompt] = "This is more than the Mac takes at once. Shorten it."
            }
        }
        return problems
    }

    private static func size(_ request: WorkStart.Request) -> Int {
        let body =
            switch request {
            case .launch(let request): try? JSONEncoder().encode(request)
            case .create(let request): try? JSONEncoder().encode(request)
            }
        return body?.count ?? 0
    }

    /// Something the Mac will refuse unless a switch there is on. The
    /// phone's knowledge of it may be old, so it is said and no more.
    public var caution: String? {
        guard startsAgent, StartRules.runsInShell(draft.prompt), mac().hello?.shellInput != true
        else { return nil }
        return
            "An agent runs a line that starts with ! as a shell command. The Mac refuses that from the phone, unless “Allow typing into shells” is on in Tempest's Settings → Phone."
    }

    /// What is still to be filled in, or why nothing can be started now.
    public var lacks: String? {
        let mac = mac()
        guard mac.isLive, mac.api != nil, mac.live.epoch != nil else {
            return "Not connected to the Mac. What you write here is kept."
        }
        if draft.place == .worktree, draft.worktree == nil { return "Choose a worktree." }
        if draft.place == .newWorktree {
            if draft.repoId == nil { return "Choose a repository." }
            if draft.branch == .existing, draft.branchName.isEmpty { return "Name the branch." }
        }
        if startsAgent, draft.kind == nil {
            if let options {
                return options.agents.isEmpty
                    ? "No agent was found on the Mac." : "Choose an agent."
            }
            return optionsProblem ?? "Asking the Mac which agents it has…"
        }
        return nil
    }

    public var canStart: Bool { watched == nil && lacks == nil && problems.isEmpty }

    // MARK: Starting

    /// Start what the form says, once.
    public func start() {
        let mac = mac()
        guard canStart, let epoch = mac.live.epoch else { return }
        let id = timing.makeID()
        guard let request = request(id: id, epoch: epoch) else { return }
        let repoName =
            draft.place == .worktree
            ? draft.worktree?.repoName : repositories.first { $0.id == draft.repoId }?.name
        var asked = draft
        if draft.place == .newWorktree { asked.name = worktreeName }
        starts.append(
            WorkStart(
                id: id, request: request, phoneId: mac.phoneId, draft: asked,
                worktreeName: draft.place == .worktree ? draft.worktree?.name ?? "" : worktreeName,
                repoName: repoName ?? "the repository", askedAt: timing.now()))
        choices.remember(
            draft, worktree: draft.place == .worktree ? draft.worktree?.id : nil,
            repository: draft.place == .worktree ? draft.worktree?.repoId : draft.repoId)
        notice = nil
        watched = id
        draft = draft.withoutText
        // On the phone before it is on its way: if the app is gone by the
        // time the Mac has it, this is how it is found again.
        save()
        follow(id)
    }

    private func request(id: String, epoch: String) -> WorkStart.Request? {
        func text(_ text: String) -> String? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        var agent: AgentStart?
        if startsAgent {
            guard let kind = draft.kind else { return nil }
            agent = AgentStart(
                kind: kind, mode: draft.plans ? .plan : .normal, model: text(draft.model),
                effort: draft.effort, prompt: text(draft.prompt))
        }
        switch draft.place {
        case .worktree:
            guard let worktree = draft.worktree, let agent else { return nil }
            return .launch(
                LaunchRequest(requestId: id, epoch: epoch, worktreeId: worktree.id, agent: agent))
        case .newWorktree:
            guard let repoId = draft.repoId else { return nil }
            let branch: BranchChoice? =
                switch draft.branch {
                case .existing: BranchChoice(name: draft.branchName, existing: true)
                case .new where canNameBranch: text(draft.branchName).map { BranchChoice(name: $0) }
                case .new: nil
                }
            return .create(
                CreateWorktreeRequest(
                    requestId: id, epoch: epoch, repoId: repoId, name: worktreeName,
                    title: text(draft.title), branch: branch, agent: agent))
        }
    }

    // MARK: What the user does about one

    /// The sheet was closed on one that goes on.
    public func leave() { watched = nil }

    /// Stop asking about one that got no answer. It may have been started
    /// all the same, so that is what is said over the form.
    public func giveUp(_ id: String) {
        guard let index = index(id), starts[index].outcome == nil else { return }
        end(id, .uncertain(nil), watchedEnds: false)
        takeBack(id)
    }

    /// Seen, and no longer of interest.
    public func dismiss(_ id: String) {
        guard let start = self[id], start.outcome != nil else { return }
        remove(id)
    }

    /// The agent was opened, from wherever: its good news is old.
    public func opened(agent: String) {
        for start in starts where start.outcome == .started(agent: agent) && start.notes.isEmpty {
            remove(start.id)
        }
    }

    /// Put one that came to nothing back in the form, in place of what is
    /// there; ``StartDraft/hasText`` says whether that would be a loss. One
    /// whose worktree was made goes on from there, and never makes it again.
    public func takeBack(_ id: String) {
        guard let start = self[id], let outcome = start.outcome else { return }
        draft = start.draft
        if case .agentFailed(let worktree, _) = outcome { aim(at: worktree) }
        notice = start.ending
        if case .refused(let error) = outcome, error.kind == .worktreeExists, let namesake {
            notice?.action = .useExisting(namesake)
        }
        if let index = index(id), !start.notes.isEmpty, let said = notice?.detail {
            notice?.detail = ([said] + starts[index].notes).joined(separator: "\n")
        }
        watched = nil
        remove(id)
        fillIn()
        // What was refused may be of what there is to choose from.
        Task { await loadOptions() }
    }

    /// What the notice over the form offers.
    public func take(_ action: StartNotice.Action) {
        switch action {
        case .useExisting(let worktree): aim(at: worktree)
        case .makeBranch: draft.branch = .new
        }
        notice = nil
    }

    public func dismissNotice() { notice = nil }

    private func aim(at worktree: WorktreeChoice) {
        draft.place = .worktree
        draft.worktree = worktree
        draft.name = ""
        draft.title = ""
        draft.branch = .new
        draft.branchName = ""
    }

    // MARK: Following one to its end

    public subscript(id: String) -> WorkStart? { starts.first { $0.id == id } }

    private func index(_ id: String) -> Int? { starts.firstIndex { $0.id == id } }

    private func follow(_ id: String) {
        guard followers[id] == nil else { return }
        progress[id] = self[id]?.isUnderWay == true ? .working : .asking
        followers[id] = Task { [weak self] in
            var away: Date?
            var lookedSince: Date?
            while !Task.isCancelled, let start = self?[id], start.outcome == nil {
                guard let self else { return }
                let mac = self.mac()
                guard mac.isLive, let api = mac.api, let epoch = mac.live.epoch else {
                    let since = away ?? self.timing.now()
                    away = since
                    if self.timing.now().timeIntervalSince(since) >= self.timing.patience {
                        self.say(.noAnswer, of: id)
                    }
                    try? await Task.sleep(for: self.timing.poll)
                    continue
                }
                away = nil
                if self.remembers(start, epoch: epoch, phoneId: mac.phoneId) {
                    await self.ask(start, of: api)
                } else {
                    let since = lookedSince ?? self.timing.now()
                    lookedSince = since
                    await self.look(for: start, at: api, since: since)
                }
                if self[id]?.outcome == nil { try? await Task.sleep(for: self.timing.poll) }
            }
        }
    }

    /// Whether the daemon would know this one: the same run of it, asked by
    /// the phone it knew then, and not too long ago.
    private func remembers(_ start: WorkStart, epoch: String, phoneId: String) -> Bool {
        guard !start.isForgotten, start.epoch == epoch, start.phoneId == phoneId else {
            return false
        }
        let age = abs(timing.now().timeIntervalSince(start.askedAt))
        return age < (start.isUnderWay ? timing.workingWindow : timing.askWindow)
    }

    private func say(_ now: StartProgress, of id: String) {
        if progress[id] != now { progress[id] = now }
    }

    /// Send the request, for the first time or to hear what came of it.
    private func ask(_ start: WorkStart, of api: any StartAPI) async {
        let id = start.id
        say(start.isUnderWay ? .working : .asking, of: id)
        let answered = keepAwake()
        defer { answered() }
        let reply: StartReply
        do {
            switch start.request {
            case .launch(let request): reply = try await api.launch(request)
            case .create(let request): reply = try await api.create(request)
            }
        } catch {
            return failed(start, CompanionError.from(error))
        }
        guard let index = index(id), starts[index].outcome == nil else { return }
        guard reply.state == .done else {
            if !starts[index].isUnderWay {
                starts[index].isUnderWay = true
                save()
            }
            return say(.working, of: id)
        }
        starts[index].notes = reply.notes
        let worktree = reply.worktree.map(WorktreeChoice.init)
        if let agent = reply.agentId {
            end(id, .started(agent: agent))
        } else if let worktree {
            let wantsAgent = start.agentKind != nil
            end(id, wantsAgent ? .agentFailed(worktree, reply.agentError) : .made(worktree))
        } else {
            // Done, and gone from the Mac since.
            forgotten(id)
        }
    }

    private func failed(_ start: WorkStart, _ error: CompanionError) {
        guard let index = index(start.id), starts[index].outcome == nil else { return }
        switch error {
        case .badReply:
            // Done, perhaps, in words this build does not know.
            return forgotten(start.id)
        case .api(let api, _):
            switch api.kind {
            case .epochChanged, .unauthorized:
                // The daemon restarted, or the session ended just before it
                // was carried out. Either way the lists can tell.
                return forgotten(start.id)
            case .notPaired where start.wentUnanswered || start.isUnderWay:
                break
            case .deliveryUnknown, .unknown:
                // A kind this build does not know may mean as much.
                return end(start.id, .uncertain(api))
            default:
                return end(start.id, .refused(api))
            }
        default:
            break
        }
        if !starts[index].wentUnanswered {
            starts[index].wentUnanswered = true
            save()
        }
        say(.noAnswer, of: start.id)
    }

    private func forgotten(_ id: String) {
        guard let index = index(id) else { return }
        starts[index].isForgotten = true
        save()
        say(.looking, of: id)
    }

    /// Look for what came of `start` in the Mac's lists. They are asked for,
    /// not taken from the event stream: a daemon that has just started
    /// sends a snapshot before it knows of any agent, while the lists are
    /// refused until it does.
    private func look(for start: WorkStart, at api: any StartAPI, since: Date) async {
        if !start.isForgotten { forgotten(start.id) }
        do {
            if let agent = try await api.agents().first(where: { $0.requestId == start.id }) {
                return end(start.id, .started(agent: agent.id))
            }
            guard case .create(let request) = start.request else {
                return end(start.id, .notFound)
            }
            let there = try await api.worktrees().filter {
                $0.host == nil && $0.repoId == request.repoId
            }
            if let made = there.first(where: {
                $0.name.lowercased() == request.name.lowercased()
            }) {
                let worktree = WorktreeChoice(made)
                if request.agent != nil { return end(start.id, .agentFailed(worktree, nil)) }
                if let index = index(start.id) {
                    starts[index].notes = [
                        "Tempest's phone service on the Mac restarted in between. If the repository has a prepare script, it may not have finished."
                    ]
                }
                return end(start.id, .made(worktree))
            }
            // The repository's own folder is one of its worktrees, so with
            // none at all the daemon has not looked yet.
            if there.isEmpty, timing.now().timeIntervalSince(since) < timing.lookWindow { return }
            end(start.id, .notFound)
        } catch {
            say(.noAnswer, of: start.id)
        }
    }

    /// `start` has ended: keep that, and if the user is waiting for it, take
    /// them where it leads.
    private func end(_ id: String, _ outcome: WorkStart.Outcome, watchedEnds: Bool = true) {
        guard let index = index(id), starts[index].outcome == nil else { return }
        starts[index].outcome = outcome
        progress[id] = nil
        followers[id]?.cancel()
        followers[id] = nil
        switch outcome {
        case .started, .made:
            // A prompt that was sent is not kept.
            starts[index].draft = starts[index].draft.withoutText
            starts[index].request = starts[index].request.withoutPrompt
        default: break
        }
        save()
        guard watchedEnds, watched == id else { return }
        watched = nil
        let isPlain = starts[index].notes.isEmpty
        switch outcome {
        case .started(let agent):
            if isPlain { remove(id) }
            onEnd(.agent(agent))
        case .made(let worktree):
            if isPlain { remove(id) }
            onEnd(.worktree(worktree.id))
        case .uncertain:
            onEnd(.list)
        case .agentFailed, .refused, .notFound:
            takeBack(id)
        }
    }

    private func remove(_ id: String) {
        followers[id]?.cancel()
        followers[id] = nil
        progress[id] = nil
        starts.removeAll { $0.id == id }
        save()
    }

    // MARK: Keeping it

    private func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self, timing] in
            guard (try? await Task.sleep(for: timing.saveDelay)) != nil else { return }
            self?.save()
        }
    }

    /// Keep everything now: also called when the app leaves the screen.
    public func save() {
        saving?.cancel()
        saving = nil
        catchUp()
        guard keeping == .on else { return }
        let kept = Kept(draft: draft, choices: choices, starts: starts, options: options)
        guard let data = try? JSONEncoder().encode(kept) else { return }
        // It can fail if the phone is full. What is unsettled is then asked
        // about again under its id, which starts nothing.
        try? store.write(data, mac: macID)
    }
}

extension WorkStart.Request {
    var withoutPrompt: WorkStart.Request {
        switch self {
        case .launch(var request):
            request.agent.prompt = nil
            return .launch(request)
        case .create(var request):
            request.agent?.prompt = nil
            return .create(request)
        }
    }
}
