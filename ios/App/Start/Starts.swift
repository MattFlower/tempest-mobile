import SwiftUI
import TempestKit
import UIKit

/// What is being started, and about to be, on each paired Mac.
@MainActor
@Observable
final class Starts {
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let navigator: Navigator
    @ObservationIgnored private let files = StartFiles()
    private var models: [String: StartModel] = [:]

    init(app: AppModel, navigator: Navigator) {
        self.app = app
        self.navigator = navigator
        // Before the first view asks, so that one the app was closed on is
        // asked about whether the user looks for it or not.
        for connection in app.connections { models[connection.id] = make(for: connection.id) }
    }

    /// The model of one Mac's starts. It reaches the Mac through whichever
    /// connection is current.
    func model(for mac: String) -> StartModel? { models[mac] }

    private func make(for mac: String) -> StartModel {
        let model = StartModel(macID: mac, store: files) { [weak app] in
            let connection = app?.connections.first { $0.id == mac }
            return StartModel.Mac(
                api: connection?.startAPI, isLive: connection?.isConnected ?? false,
                live: connection?.live ?? LiveState(), hello: connection?.hello,
                phoneId: connection?.mac.phoneId ?? "")
        }
        model.onEnd = { [weak navigator] end in
            guard let navigator else { return }
            switch end {
            case .agent(let id): navigator.open(agent: id, on: mac)
            case .worktree(let id): navigator.reveal(worktree: id, on: mac)
            case .list:
                navigator.sheet = nil
                navigator.close()
            }
        }
        model.keepAwake = { Self.stayAwake() }
        return model
    }

    /// iOS lets an app that leaves the screen finish what it is at, for half
    /// a minute or so: long enough for the Mac to have the request.
    private static func stayAwake() -> () -> Void {
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Starting work") {
            MainActor.assumeIsolated { end() }
        }
        return end
    }

    /// How those the user left ended, and has not put away yet.
    fileprivate var endings: [String: StartNotice] {
        models.values.flatMap(\.starts).reduce(into: [:]) { $0[$1.id] = $1.ending }
    }

    /// Show the form, with a worktree chosen if it is asked for from one.
    func open(on mac: String, in worktree: Worktree? = nil) {
        guard let model = models[mac], model.access.any else { return }
        model.open(in: worktree)
        navigator.sheet = .start
    }

    /// The paired Macs changed: one that was removed leaves nothing here.
    fileprivate func follow(_ macs: [String]) {
        for (mac, model) in models where !macs.contains(mac) {
            model.forget()
            models[mac] = nil
        }
        for mac in macs where models[mac] == nil { models[mac] = make(for: mac) }
    }

    fileprivate func leave() { models.values.forEach { $0.leave() } }

    fileprivate func save() { models.values.forEach { $0.save() } }

    fileprivate func opened(_ route: ItemRoute?) {
        guard let route, route.isAgent else { return }
        models[route.mac]?.opened(agent: route.item)
    }
}

extension View {
    /// What the root of the app does for starting work: keep what is
    /// written when the app leaves the screen, and offer the worktrees in
    /// the list as places to start.
    func startingWork(_ starts: Starts, app: AppModel, navigator: Navigator) -> some View {
        modifier(StartingWork(starts: starts, app: app, navigator: navigator))
    }
}

private struct StartingWork: ViewModifier {
    let starts: Starts
    let app: AppModel
    let navigator: Navigator
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .environment(\.startHere, startHere)
            #if DEBUG
                .task(id: app.selected?.live.epoch) { await openForAScreenshot() }
            #endif
            .onChange(of: app.connections.map(\.id)) { _, macs in starts.follow(macs) }
            .onChange(of: navigator.opened) { _, route in starts.opened(route) }
            // However the sheet was put away: what goes on no longer takes
            // the user anywhere when it ends.
            .onChange(of: navigator.sheet) { _, sheet in if sheet != .start { starts.leave() } }
            // Said once, whichever screen shows it.
            .onChange(of: starts.endings) { old, new in
                for (id, ending) in new where old[id] == nil {
                    say("\(ending.title). \(ending.detail)")
                }
            }
            .onChange(of: scenePhase) { starts.save() }
    }

    #if DEBUG
        @State private var isOpened = false

        /// Debug builds only, for screenshots: `-TempestOpenStart agent` or
        /// `worktree` opens the form, with `-TempestStartPrompt <text>` as its
        /// prompt, `-TempestStartIn <name>` as its worktree or repository and
        /// `-TempestStartName <name>` as the new one's name, and
        /// `-TempestStartNow YES` taps Start.
        private func openForAScreenshot() async {
            let arguments = UserDefaults.standard
            guard !isOpened, let place = arguments.string(forKey: "TempestOpenStart"),
                let mac = app.selected, !mac.live.worktrees.isEmpty,
                let model = starts.model(for: mac.id)
            else { return }
            isOpened = true
            starts.open(on: mac.id)
            let wanted = arguments.string(forKey: "TempestStartIn")
            model.draft.place = place == "worktree" ? .newWorktree : .worktree
            if let wanted {
                if let worktree = model.worktreeGroups.flatMap(\.worktrees).first(where: {
                    $0.name == wanted || ($0.repoName == wanted && $0.id == $0.repoId)
                }) {
                    model.draft.worktree = WorktreeChoice(worktree)
                    model.draft.repoId = worktree.repoId
                }
            }
            model.draft.prompt = arguments.string(forKey: "TempestStartPrompt") ?? ""
            model.draft.name = arguments.string(forKey: "TempestStartName") ?? ""
            guard arguments.bool(forKey: "TempestStartNow") else { return }
            while !model.canStart { try? await Task.sleep(for: .milliseconds(100)) }
            model.start()
        }
    #endif

    private var startHere: StartHere? {
        guard let mac = app.selected?.id, starts.model(for: mac)?.access.launch == true else {
            return nil
        }
        return StartHere { [starts] in starts.open(on: mac, in: $0) }
    }
}

/// Opens the form from a worktree in the list. Not there when the Mac's
/// Tempest doesn't start agents for the phone.
struct StartHere {
    let open: @MainActor (Worktree) -> Void
}

extension EnvironmentValues {
    @Entry var startHere: StartHere?
}

/// The list's button for a new agent or worktree: not there when the Mac's
/// Tempest offers neither.
struct StartButton: View {
    @Environment(Starts.self) private var starts
    let mac: String

    /// Beside an open agent the list is narrow, and the system would put
    /// this in a menu of its own. From iOS 27 it can be told not to.
    static var placement: ToolbarItemPlacement {
        // CI's Xcode 26 doesn't know the placement.
        #if compiler(>=6.4)
            if #available(iOS 27.0, *) { return .topBarPinnedTrailing }
        #endif
        return .topBarTrailing
    }

    var body: some View {
        if starts.model(for: mac)?.access.any == true {
            Button("New agent or worktree", systemImage: "plus") { starts.open(on: mac) }
        }
    }
}

/// On a worktree in the list: start an agent there.
struct StartHereButton: View {
    let row: WorktreeRow
    @Environment(\.startHere) private var startHere

    var body: some View {
        if let startHere, let worktree = row.placeToStart {
            // A repository's own folder is "default" in every repository.
            let name =
                worktree.id == worktree.repoId ? "\(worktree.repoName), \(row.name)" : row.name
            Button("New agent in \(name)", systemImage: "plus") { startHere.open(worktree) }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(Palette.subtext)
                .frame(width: touchTarget, height: touchTarget)
                .contentShape(Rectangle())
                // The row has the room already.
                .padding(.vertical, -12)
                .padding(.trailing, -12)
        }
    }
}
