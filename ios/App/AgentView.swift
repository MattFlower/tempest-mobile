import SwiftUI
import TempestKit

/// One agent: its screen and recent history as text, kept fresh while it
/// is in front, with a reply box and a row of keys to answer it.
struct AgentView: View {
    let connection: MacConnection
    let agentID: String
    @Environment(\.isInFront) private var isInFront
    @AppStorage("WrapAgentScreen") private var wraps = true
    /// What the list last said of it, kept while the list is away
    /// (reconnecting), for the title and the header.
    @State private var lastItem: ListItem?
    @State private var debugSent = false
    @State private var viewer = UUID()

    var body: some View {
        let model = connection.screen(for: agentID)
        let item = connection.list.item(id: agentID) ?? lastItem
        VStack(spacing: 0) {
            AgentHeader(item: item, status: model.status, needs: model.needs)
            if let bar = staleness(model) {
                Label(bar, systemImage: "wifi.exclamationmark")
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Palette.noticeFill)
            }
            content(model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Its own room and no more: beside it, on a folded iPhone
                // Duo, are the clock and the buttons.
                .background(Palette.base, ignoresSafeAreaEdges: [])
                // Dark in both themes, as Tempest's terminals are: an agent
                // chooses its colours for that.
                .environment(\.colorScheme, .dark)
        }
        .foregroundStyle(Palette.text)
        // Under the keyboard's round corners too.
        .background { Palette.bar.ignoresSafeArea() }
        .safeAreaInset(edge: .bottom, spacing: 0) { AnswerBar(model: model, item: item) }
        .navigationTitle(item?.label ?? "Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if connection.terminalAccess.stream {
                NavigationLink(
                    value: ItemRoute(mac: connection.id, item: agentID, isAgent: true, live: true)
                ) {
                    Label("Live terminal", systemImage: "terminal")
                }
            }
            Menu("More", systemImage: "ellipsis.circle") {
                Toggle("Wrap long lines", systemImage: "text.word.spacing", isOn: $wraps)
                Button("Load earlier output", systemImage: "arrow.up.to.line") {
                    Task { await model.loadHistory() }
                }
                .disabled(model.history == .loading)
                Button("Copy screen", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = model.screenText
                }
                .disabled(model.screenText.isEmpty)
            }
        }
        .onScreen { model.setVisible($0, to: viewer) }
        .onChange(of: isInFront, initial: true) { _, inFront in
            // Not the app switcher, not under Notification Centre, and not
            // behind the app's lock.
            model.setForeground(inFront)
        }
        // Two taps to the hand, and no more: the message went, and the
        // agent was stopped. They differ, so that they are told apart.
        .sensoryFeedback(trigger: model.felt) { _, felt in
            switch felt?.what {
            case .sent: .impact(weight: .light)
            case .interrupted: .impact(weight: .heavy)
            case nil: nil
            }
        }
        // What a sighted user sees change at the edge of the screen.
        .onChange(of: model.status) { old, status in
            guard old != nil, let status, var item else { return }
            item.status = status
            say(item.statusText)
        }
        .onChange(of: model.notice) { _, notice in
            if let notice { say("\(notice.title). \(notice.detail)") }
        }
        .onChange(of: connection.list.item(id: agentID), initial: true) { _, item in
            if let item { lastItem = item }
        }
        .onChange(of: model.reading) { debugSend(model) }
    }

    @ViewBuilder private func content(_ model: AgentScreenModel) -> some View {
        switch model.reading {
        case .loading:
            ProgressView("Reading the screen…")
                .foregroundStyle(Palette.subtext)
        case .gone(let why) where model.shown == nil:
            EmptyState(
                "Can't be read", systemImage: "questionmark.square.dashed", message: why)
        case .stale(_, let why) where model.shown == nil:
            EmptyState("Not read yet", systemImage: "wifi.slash", message: why)
        case .live, .stale, .gone:
            ScreenTextView(
                note: historyNote(model), above: model.above, aboveColors: model.aboveColors,
                screen: model.screenText, screenColors: model.screenColors,
                columns: Int(model.shown?.columns ?? 80), wraps: wraps
            )
            .opacity(model.reading == .live ? 1 : 0.55)
        }
    }

    /// What to say above the text when it is not what the Mac shows now.
    private func staleness(_ model: AgentScreenModel) -> String? {
        switch model.reading {
        case .stale(let since?, let why):
            "Not live. Last read at \(since.formatted(date: .omitted, time: .standard)). \(why)"
        case .gone(let why) where model.shown != nil:
            why
        default:
            nil
        }
    }

    private func historyNote(_ model: AgentScreenModel) -> String? {
        switch model.history {
        case .none: nil
        case .loading: model.above.isEmpty ? "Loading earlier output…" : nil
        // There is nothing earlier yet.
        case .loaded(complete: false, _)
        where connection.list.item(id: agentID)?.isStarting() == true:
            nil
        case .loaded(complete: false, _):
            model.status == .working || model.status == .needsInput
                ? "Earlier output can't be read while the agent is working or asking. It loads when the turn ends."
                : "The Mac couldn't read all of this agent's earlier output."
        case .loaded(_, truncated: true): "Older output is cut off here."
        case .loaded: nil
        case .failed(let why): "Earlier output couldn't be loaded. \(why)"
        }
    }

    /// Debug builds only, for screenshots of a refusal: `-TempestDebugSend
    /// <text>` sends that once the screen has been read.
    private func debugSend(_ model: AgentScreenModel) {
        #if DEBUG
            guard !debugSent, model.reading == .live,
                let text = UserDefaults.standard.string(forKey: "TempestDebugSend")
            else { return }
            debugSent = true
            Task {
                try? await Task.sleep(for: .seconds(1))
                if text.hasPrefix("key:") {
                    await model.press(Key(rawValue: String(text.dropFirst(4))))
                } else {
                    model.draft = text
                    await model.debugSendAnyway()
                }
            }
        #endif
    }
}

/// Status, agent kind and worktree, under the title.
private struct AgentHeader: View {
    let item: ListItem?
    let status: AgentStatus?
    let needs: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            HStack(spacing: 6) {
                StatusDotView(dot: dot)
                Text(statusText).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            if let item {
                where_(item)
                    .foregroundStyle(Palette.subtext)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BarBackground(edge: .bottom))
        .inBar()
        .accessibilityElement()
        .accessibilityLabel(spoken)
        .accessibilityShowsLargeContentViewer {
            Text(spoken)
        }
    }

    /// The screen's status when it has been read, else the list's.
    private var current: AgentStatus? { status ?? item?.status }

    private var dot: StatusDot? {
        guard let current else { return nil }
        // The list knows whether it reports; a status from the screen is
        // one it reported.
        if status == nil || status == item?.status { return item?.dot }
        return StatusDot(status: current, reportsStatus: true)
    }

    private var statusText: String {
        guard var item else { return "" }
        if let current { item.status = current }
        var text = item.statusText
        if item.status == .needsInput, let needs = needs ?? item.needs, !needs.isEmpty {
            text += ": \(needs)"
        }
        return text
    }

    private var spoken: String {
        guard let item else { return statusText }
        let place = item.host.map { " on \($0)" } ?? ""
        return "\(statusText), \(item.kindText), in \(item.worktreeText)\(place)"
    }

    private func where_(_ item: ListItem) -> Text {
        var text = Text("\(Image(systemName: "sparkles")) \(item.kindText) · \(item.worktreeText)")
        if let host = item.host {
            text = Text("\(text) · \(Image(systemName: "globe")) \(host)")
        }
        return text
    }
}

/// Everything under the screen: what went wrong last, the keys, and the
/// reply box. What the daemon would refuse is not offered.
private struct AnswerBar: View {
    @Bindable var model: AgentScreenModel
    let item: ListItem?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = model.notice {
                NoticeView(model: model, notice: notice).inBar(upTo: .accessibility3)
            }
            if !model.access.input {
                quiet(
                    "Read only. This Mac's Tempest doesn't offer answering from the phone; update Tempest on the Mac."
                )
            } else if model.shown != nil {
                switch model.keyboard {
                case .all:
                    KeysRow(model: model, keys: KeysRow.all).inBar()
                        // The finger's room around the caps parts them from
                        // the message, until they are as large as it.
                        .padding(.vertical, typeSize.isAccessibilitySize ? 0 : -5)
                    ReplyBox(model: model)
                case .leavingShellMode where item?.isStarting() == true:
                    quiet("The agent is starting…")
                case .leavingShellMode:
                    quiet(
                        "The phone doesn't type into shells, and what's in this terminal is one or can't be told from one. If it is the agent's own shell mode (!), Esc or ⌫ leaves it."
                    )
                    KeysRow(model: model, keys: [.esc, .backspace]).inBar()
                case .none:
                    quiet(
                        model.refusal == .agentNotRunning
                            ? "This agent has ended. What it left can still be read."
                            : "This agent can't be answered from the phone just now.")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BarBackground(edge: .top))
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Palette.subtext)
    }
}

/// What happened to the last input, in words, and what can be done.
private struct NoticeView: View {
    let model: AgentScreenModel
    let notice: InputNotice
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the largest sizes the words would push the screen they are
        // about off the display, so they scroll in a box of their own.
        if typeSize.isAccessibilitySize {
            ScrollView { words }
                .frame(maxHeight: 190)
                .scrollBounceBehavior(.basedOnSize)
                .noticeBox()
        } else {
            words.noticeBox()
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 6) {
            NoticeTitle(title: notice.title) { model.dismissNotice() }
            Text(notice.detail).font(.footnote)
            switch notice.action {
            case .retry:
                Button("Try again") { Task { await model.retry() } }
                    .buttonStyle(KeyButtonStyle())
                    .disabled(model.busy != nil)
            case .sendAsOneLine:
                Button("Send as one line") { Task { await model.sendAsOneLine() } }
                    .buttonStyle(KeyButtonStyle())
                    .disabled(model.busy != nil)
            case nil:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The first line of a notice, with the way to put it away.
struct NoticeTitle: View {
    let title: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .symbolRenderingMode(.multicolor)
            Spacer()
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .foregroundStyle(Palette.subtext)
                // A finger's room, taken from the box's own margins.
                .frame(width: touchTarget, height: touchTarget)
                .contentShape(Rectangle())
                .padding(-10)
        }
    }
}

/// Named keys for prompts, scrolling sideways, with Stop set apart at the
/// end. Each press answers the screen now shown.
private struct KeysRow: View {
    let model: AgentScreenModel
    let keys: [Key]
    @State private var stopping = false

    /// What prompts ask for first, then the rest of what the daemon offers.
    static let all: [Key] =
        [.enter, .esc, .up, .down, .tab, .shiftTab, .digit(1), .digit(2), .digit(3), .yes, .no]
        + [.space, .backspace, .left, .right]
        + (4...9).map(Key.digit) + [.digit(0), .pageUp, .pageDown]

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(keys, id: \.self) { key in
                        Button {
                            Task { await model.press(key) }
                        } label: {
                            Self.cap(key)
                                .opacity(model.busy == .pressing(key) ? 0.3 : 1)
                                .overlay {
                                    if model.busy == .pressing(key) { ProgressView() }
                                }
                        }
                        .buttonStyle(KeyButtonStyle())
                        .disabled(!model.canPress(key))
                        .accessibilityLabel(key.name)
                        .accessibilityShowsLargeContentViewer {
                            Text(key.name)
                        }
                    }
                }
            }
            // Interrupt and Ctrl-C can end work, so they are behind one
            // button, away from the keys, and asked about.
            Button(role: .destructive) {
                stopping = true
            } label: {
                Label("Stop", systemImage: "stop.fill")
                    .labelStyle(.iconOnly)
                    .overlay {
                        if model.busy == .interrupting || model.busy == .pressing(.ctrlC) {
                            ProgressView()
                        }
                    }
            }
            .buttonStyle(KeyButtonStyle(color: Palette.red))
            .disabled(!model.canInterrupt)
            .confirmationDialog(
                "Stop the agent?", isPresented: $stopping, titleVisibility: .visible
            ) {
                Button("Interrupt", role: .destructive) { Task { await model.interrupt() } }
                Button("Press Ctrl-C", role: .destructive) {
                    Task { await model.press(.ctrlC) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Interrupt presses Esc until the agent stops what it is doing. Ctrl-C can end the agent itself."
                )
            }
        }
    }

    /// In the same symbols and words as the keys of a keyboard.
    private static func cap(_ key: Key) -> Text {
        func symbol(_ name: String) -> Text { Text(Image(systemName: name)) }
        return switch key {
        case .enter: symbol("return")
        case .esc: Text("esc")
        case .up: symbol("arrow.up")
        case .down: symbol("arrow.down")
        case .left: symbol("arrow.left")
        case .right: symbol("arrow.right")
        case .tab: Text("tab")
        case .shiftTab: Text("\(symbol("shift"))\u{2009}tab")
        case .space: Text("space")
        case .backspace: symbol("delete.left")
        case .pageUp: Text("pg up")
        case .pageDown: Text("pg dn")
        default: Text(key.rawValue)
        }
    }
}

/// A message to the agent: typed there, then Enter.
private struct ReplyBox: View {
    @Bindable var model: AgentScreenModel
    @State private var slow = false
    @State private var slowTimer: Task<Void, Never>?
    @FocusState private var isWriting: Bool
    /// It was being written in when the phone was folded.
    @State private var wasWriting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    model.atPrompt ? "Answer the prompt with the keys first" : "Message",
                    text: $model.draft, axis: .vertical
                )
                .lineLimit(1...5)
                .focused($isWriting)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: touchTarget)
                .background(Palette.base, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.key))
                .disabled(model.busy == .sending)
                Button {
                    Task { await model.send() }
                } label: {
                    Group {
                        if model.busy == .sending {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                        }
                    }
                    .frame(width: touchTarget, height: touchTarget)
                    .contentShape(Rectangle())
                }
                .disabled(!model.canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
            }
            if slow {
                Text("Waiting: if someone is typing on the Mac, it goes after them.")
                    .font(.footnote)
                    .foregroundStyle(Palette.subtext)
            }
        }
        // Folding takes the keyboard away with the column it was in.
        .background {
            WindowWatcher(
                leaving: { wasWriting = isWriting },
                returned: {
                    if wasWriting { isWriting = true }
                    wasWriting = false
                })
        }
        #if DEBUG
            // `-TempestDebugDraft <text>`: half a message, being written.
            .task {
                guard let text = launchArgument("TempestDebugDraft"), model.draft.isEmpty
                else { return }
                model.draft = text
                isWriting = true
            }
        #endif
        .onChange(of: model.busy == .sending, initial: true) { _, sending in
            slowTimer?.cancel()
            slow = false
            guard sending else { return }
            slowTimer = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { slow = true }
            }
        }
    }
}
