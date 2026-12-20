import SwiftUI
import TempestKit

/// Where a row of the list leads.
struct ItemRoute: Hashable {
    var mac: String
    var item: String
    /// Whether the row was an agent's. Kept here, since the item may be
    /// gone from the list by the time the route is drawn.
    var isAgent: Bool
    /// The live terminal, asked for from an agent's screen.
    var live = false

    init(mac: String, item: ListItem) {
        self.mac = mac
        self.item = item.id
        isAgent = item.isAgent
    }

    init(mac: String, liveAgent: String) {
        self.mac = mac
        item = liveAgent
        isAgent = true
        live = true
    }
}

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
private struct NotConnectedView: View {
    let connection: MacConnection

    var body: some View {
        ContentUnavailableView {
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
        } description: {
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
        .foregroundStyle(.secondary)
    }
}

/// The list itself: "Needs you", then repositories, SSH hosts, and folders
/// the daemon does not list.
struct AgentListView: View {
    let list: AgentListModel
    let macID: String

    var body: some View {
        ScrollViewReader { proxy in
            content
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

    private var content: some View {
        List {
            if !list.needsYou.isEmpty {
                Section {
                    ForEach(list.needsYou) { item in
                        NavigationLink(value: ItemRoute(mac: macID, item: item)) {
                            ItemRow(item: item, showsWorktree: true)
                        }
                    }
                } header: {
                    Label("Needs you", systemImage: "bell.badge")
                }
            }
            ForEach(list.repos) { repo in
                Section {
                    RepoRows(repo: repo, macID: macID)
                } header: {
                    Label(repo.name, systemImage: "folder")
                }
                .id(repo.name)
            }
            ForEach(list.hosts) { host in
                Section {
                    ForEach(host.folders) { row in
                        WorktreeRows(row: row, macID: macID)
                    }
                    ForEach(host.repos) { repo in
                        Label(repo.name, systemImage: "folder")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        RepoRows(repo: repo, macID: macID)
                    }
                } header: {
                    Label(host.name, systemImage: "globe")
                }
                .id(host.name)
            }
            if !list.elsewhere.isEmpty {
                Section("Other folders") {
                    ForEach(list.elsewhere) { row in
                        WorktreeRows(row: row, macID: macID)
                    }
                }
            }
        }
        .overlay {
            if list.isEmpty {
                ContentUnavailableView(
                    "Nothing running", systemImage: "rectangle.stack",
                    description: Text("Repositories you add in Tempest on this Mac show here."))
            }
        }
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
            .foregroundStyle(.secondary)
        }
    }
}

/// A worktree's own row, then a row for each agent and terminal in it.
private struct WorktreeRows: View {
    let row: WorktreeRow
    let macID: String

    var body: some View {
        HStack(spacing: 10) {
            StatusDotView(dot: row.dot)
            Text(row.name).font(.headline)
            if let machine = row.machine {
                Text("\(Image(systemName: "globe")) \(machine)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(.quaternary))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        ForEach(row.items) { item in
            NavigationLink(value: ItemRoute(mac: macID, item: item)) {
                ItemRow(item: item, showsWorktree: false)
            }
        }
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
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StatusDotView(dot: item.dot)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                        .foregroundStyle(item.background == nil ? .primary : .secondary)
                    subtitle
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                let status =
                    typeSize.isAccessibilitySize
                    ? AnyLayout(HStackLayout(spacing: 6))
                    : AnyLayout(VStackLayout(alignment: .trailing, spacing: 2))
                status {
                    Text(item.statusText)
                    if let since = item.statusSince, item.status != .idle {
                        ElapsedText(since: since)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, showsWorktree ? 0 : indent)
        .accessibilityElement(children: .combine)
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
            .foregroundStyle(.secondary)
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
        if let connection, route.isAgent, !route.live, connection.access.read {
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
                    }
                }
                .navigationTitle(item.label)
            } else {
                ContentUnavailableView(
                    "Not available", systemImage: "questionmark.square.dashed",
                    description: Text("It has ended, or this Mac is not connected."))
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
