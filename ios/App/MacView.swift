import SwiftUI
import TempestKit

/// One Mac: its agents and terminals, live, or why they are not shown.
struct MacView: View {
    let connection: MacConnection

    var body: some View {
        Group {
            if connection.isConnected {
                AgentListView(list: connection.list, macID: connection.id)
            } else {
                NotConnectedView(connection: connection)
            }
        }
        .navigationTitle(connection.mac.name)
    }
}

/// Not connected, connecting, or refused: never the list, since what the
/// phone last heard may no longer be true.
struct NotConnectedView: View {
    let connection: MacConnection

    var body: some View {
        EmptyState {
            switch connection.link {
            case .idle, .connecting, .connected:
                Label {
                    Text("Connecting…")
                } icon: {
                    ProgressView().controlSize(.large)
                }
            case .offline:
                Label("Not connected", systemImage: "wifi.slash")
            case .refused:
                Label("Can't connect", systemImage: "exclamationmark.triangle")
            }
        } message: {
            VStack(spacing: 8) {
                if case .offline(let why) = connection.link {
                    Text(why)
                }
                if case .refused(let why) = connection.link {
                    Text(why)
                }
                LastSeenText(date: connection.lastSeen)
            }
        }
    }
}

/// "Last seen 4 minutes ago", kept up to date.
struct LastSeenText: View {
    let date: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let date {
                Text(
                    "Last seen \(date.formatted(.relative(presentation: .named, unitsStyle: .wide)))"
                )
            } else {
                Text("Not seen yet from this phone")
            }
        }
        .font(.footnote)
        .foregroundStyle(Palette.subtext)
    }
}

/// The list itself: "Needs you", then repositories, SSH hosts, and folders
/// the daemon does not list.
struct AgentListView: View {
    let list: AgentListModel
    let macID: String
    @Environment(Navigator.self) private var navigator

    var body: some View {
        ScrollViewReader { proxy in
            content
                .onChange(of: shownWorktree, initial: true) { _, id in
                    // One just made, once it is listed.
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(WorktreeRows.scrollID(id), anchor: .center) }
                }
                .onAppear {
                    // Debug builds only, for screenshots of what lies below:
                    // `-TempestScrollTo <repository or host name>`.
                    #if DEBUG
                        if let target = UserDefaults.standard.string(forKey: "TempestScrollTo") {
                            Task {
                                try? await Task.sleep(for: .milliseconds(300))
                                proxy.scrollTo(target, anchor: .top)
                            }
                        }
                    #endif
                }
        }
    }

    /// The worktree to bring into sight, when the list has it.
    private var shownWorktree: String? {
        navigator.revealed.flatMap { id in
            list.repos.contains { $0.worktrees.contains { $0.id == id } } ? id : nil
        }
    }

    private var content: some View {
        List(selection: Binding(get: { navigator.opened }, set: { navigator.choose($0) })) {
            if !list.needsYou.isEmpty {
                Section {
                    ForEach(list.needsYou) { item in
                        ItemLink(item: item, macID: macID, showsWorktree: true)
                    }
                } header: {
                    SectionTitle(name: "Needs you", symbol: "bell.badge")
                }
            }
            ForEach(list.repos) { repo in
                Section {
                    RepoRows(repo: repo, macID: macID)
                } header: {
                    SectionTitle(name: repo.name, symbol: "folder")
                }
                .id(repo.name)
            }
            ForEach(list.hosts) { host in
                Section {
                    ForEach(host.folders) { row in
                        WorktreeRows(row: row, macID: macID)
                    }
                    ForEach(host.repos) { repo in
                        SectionTitle(name: repo.name, symbol: "folder")
                            .font(.subheadline.weight(.semibold))
                            .listRowBackground(Palette.card)
                        RepoRows(repo: repo, macID: macID)
                    }
                } header: {
                    SectionTitle(name: host.name, symbol: "globe")
                }
                .id(host.name)
            }
            if !list.elsewhere.isEmpty {
                Section {
                    ForEach(list.elsewhere) { row in
                        WorktreeRows(row: row, macID: macID)
                    }
                } header: {
                    SectionTitle(name: "Other folders", symbol: "folder")
                }
            }
        }
        .listStyle(.insetGrouped)
        .onGround()
        .overlay {
            if list.isEmpty {
                EmptyState(
                    "Nothing running", systemImage: "rectangle.stack",
                    message: "Repositories you add in Tempest on this Mac show here.")
            }
        }
    }
}

/// What heads a part of the list. The symbol is for the eye only.
private struct SectionTitle: View {
    let name: String
    let symbol: String

    var body: some View {
        Label {
            Text(name)
        } icon: {
            Image(systemName: symbol).accessibilityHidden(true)
        }
        .foregroundStyle(Palette.subtext)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A row that opens its agent or terminal, lit while that is what is open
/// beside the list.
private struct ItemLink: View {
    let item: ListItem
    let macID: String
    let showsWorktree: Bool
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let route = ItemRoute(mac: macID, item: item)
        NavigationLink(value: route) {
            ItemRow(item: item, showsWorktree: showsWorktree)
        }
        .listRowBackground(navigator.opened == route ? Palette.key : Palette.card)
        .accessibilityAddTraits(navigator.opened == route ? .isSelected : [])
    }
}

/// A repository's worktrees, with the hidden ones folded under a line.
private struct RepoRows: View {
    let repo: RepoGroup
    let macID: String

    var body: some View {
        ForEach(repo.worktrees) { row in
            WorktreeRows(row: row, macID: macID)
        }
        if !repo.hidden.isEmpty {
            DisclosureGroup("Hidden  \(repo.hidden.count)") {
                ForEach(repo.hidden) { row in
                    WorktreeRows(row: row, macID: macID).opacity(0.6)
                }
            }
            .font(.subheadline)
            .foregroundStyle(Palette.subtext)
            .listRowBackground(Palette.card)
        }
    }
}

/// A worktree's own row, then a row for each agent and terminal in it.
private struct WorktreeRows: View {
    let row: WorktreeRow
    let macID: String
    @Environment(Navigator.self) private var navigator

    /// Apart from the ids of what runs in it.
    static func scrollID(_ worktree: String) -> String { "worktree \(worktree)" }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                StatusDotView(dot: row.dot)
                Text(row.name).font(.headline).foregroundStyle(Palette.text)
                if let machine = row.machine {
                    Text("\(Image(systemName: "globe")) \(machine)")
                        .font(.caption)
                        .foregroundStyle(Palette.subtext)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(Palette.key))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement()
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isHeader)
            StartHereButton(row: row)
        }
        .listRowBackground(navigator.revealed == row.id ? Palette.key : Palette.card)
        .id(WorktreeRows.scrollID(row.id))
        ForEach(row.items) { item in
            ItemLink(item: item, macID: macID, showsWorktree: false)
        }
    }
}

extension WorktreeRows {
    fileprivate var spoken: String {
        var parts = [row.name]
        if let machine = row.machine { parts.append("on \(machine)") }
        if let dot = row.dot, dot != .empty { parts.append(dot.accessibilityLabel) }
        return parts.joined(separator: ", ")
    }
}

/// One agent or terminal: its dot, name, kind and status. A background
/// one (no tab open on the Mac) says so, and is drawn quieter.
struct ItemRow: View {
    let item: ListItem
    let showsWorktree: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = 20

    var body: some View {
        // Again every minute, so that VoiceOver says how long it is now.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            row
                .accessibilityElement()
                .accessibilityLabel(item.spoken(inWorktree: showsWorktree, now: context.date))
        }
    }

    private var row: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusDotView(dot: item.dot)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                        .foregroundStyle(item.background == nil ? Palette.text : Palette.subtext)
                    subtitle
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    Text(item.statusText)
                    if let since = item.statusSince, item.status != .idle {
                        ElapsedText(since: since)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Palette.subtext)
            }
        }
        .padding(.leading, showsWorktree || typeSize.isAccessibilitySize ? 0 : indent)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "✦ Claude · dark-mode · ▭ No tab open · permission", as one text
    /// that wraps rather than squeezing each part.
    private var subtitle: some View {
        var parts: [Text] = [
            Text("\(Image(systemName: item.isAgent ? "sparkles" : "terminal")) \(item.kindText)")
        ]
        if showsWorktree {
            parts.append(Text(item.worktreeText))
        }
        switch item.background {
        case .noTab: parts.append(Text("\(Image(systemName: "rectangle.dashed")) No tab open"))
        case .orphaned: parts.append(Text("\(Image(systemName: "rectangle.dashed")) Orphaned"))
        default: break
        }
        if item.status == .needsInput, let needs = item.needs, !needs.isEmpty {
            parts.append(Text(needs.capitalized))
        }
        let joined = parts.dropFirst().reduce(parts[0]) { Text("\($0) · \($1)") }
        return
            joined
            .font(.footnote)
            .foregroundStyle(Palette.subtext)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
    }
}

/// How long since, as the desktop's Attention list puts it: "3m", "2h".
struct ElapsedText: View {
    let since: UInt64

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(Self.short(since: since, now: context.date))
                .monospacedDigit()
        }
    }

    static func short(since: UInt64, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - Double(since) / 1000)
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86400: return "\(Int(seconds / 3600))h"
        default: return "\(Int(seconds / 86400))d"
        }
    }
}

/// What a row opens, from the Mac's features: an agent's screen where its
/// Tempest offers `read`, a live terminal for a shell (and for an agent,
/// from its screen) where it offers `terminal-stream`, and otherwise what
/// the list knows.
struct ItemView: View {
    let connection: MacConnection?
    let route: ItemRoute

    var body: some View {
        if let connection, connection.hello == nil {
            // Opened from outside the list before the Mac has answered.
            NotConnectedView(connection: connection)
                .background(Palette.base.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
        } else if let connection, route.isAgent, !route.live, connection.access.read {
            AgentView(connection: connection, agentID: route.item)
        } else if let connection, connection.terminalAccess.stream {
            LiveTerminalView(
                connection: connection, terminalID: route.item, isAgent: route.isAgent)
        } else {
            ItemPlaceholderView(connection: connection, itemID: route.item)
        }
    }
}

/// A terminal or an agent of a Mac whose Tempest can't show it to the
/// phone: what the list knows.
struct ItemPlaceholderView: View {
    let connection: MacConnection?
    let itemID: String

    var body: some View {
        let item = connection.flatMap { $0.isConnected ? $0.list.item(id: itemID) : nil }
        Group {
            if let item {
                Form {
                    Section {
                        LabeledContent("Status") {
                            HStack(spacing: 6) {
                                StatusDotView(dot: item.dot)
                                Text(item.statusText)
                            }
                        }
                        LabeledContent("Kind", value: item.kindText)
                        LabeledContent("Worktree", value: item.worktreeText)
                        if let host = item.host {
                            LabeledContent("Host", value: host)
                        }
                        LabeledContent("On the Mac", value: tabText(item.placement))
                    } footer: {
                        Text(
                            item.isAgent
                                ? "This Mac's Tempest doesn't show agents' screens to the phone. Update Tempest on the Mac to read and answer them here."
                                : "This Mac's Tempest doesn't show terminals to the phone. Update Tempest on the Mac to watch them here."
                        )
                        .foregroundStyle(Palette.subtext)
                    }
                    .listRowBackground(Palette.card)
                }
                .onGround()
                .navigationTitle(item.label)
            } else {
                EmptyState(
                    "Not available", systemImage: "questionmark.square.dashed",
                    message: "It has ended, or this Mac is not connected."
                )
                .background(Palette.base.ignoresSafeArea())
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tabText(_ placement: Placement?) -> String {
        switch placement?.handledAs {
        case .inTab: "In a tab"
        case .noTab: "No tab open"
        case .orphaned: "Orphaned"
        case .unknown, nil: "Unknown"
        }
    }
}
