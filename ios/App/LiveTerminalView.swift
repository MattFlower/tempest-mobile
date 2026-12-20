import SwiftUI
import TempestKit

/// One terminal, live: an agent's or a shell's, drawn at the size it has on
/// the Mac, with a keyboard where the Mac allows typing.
struct LiveTerminalView: View {
    let connection: MacConnection
    let terminalID: String
    let isAgent: Bool
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("TerminalFitsWidth") private var fitsWidth = true
    @State private var model: TerminalStreamModel
    @State private var controller = TerminalController()
    /// What the list last said of it, kept while the list is away.
    @State private var lastItem: ListItem?
    @State private var flash: String?
    @State private var measured: String?
    @State private var measuring = false
    @State private var debugStarted = false

    init(connection: MacConnection, terminalID: String, isAgent: Bool) {
        self.connection = connection
        self.terminalID = terminalID
        self.isAgent = isAgent
        _model = State(
            initialValue: TerminalStreamModel(
                terminalID: terminalID, isAgent: isAgent, access: connection.terminalAccess
            ) { [weak connection] in
                connection?.terminalAPI
            })
    }

    var body: some View {
        let item = connection.list.item(id: terminalID) ?? lastItem
        VStack(spacing: 0) {
            TerminalHeader(item: item, size: model.size, phase: model.phase)
            if let banner {
                StateBanner(text: banner.text, symbol: banner.symbol) {
                    if case .ended = model.phase {
                        Button("Open again") { model.reopen() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
            terminal
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { TypingBar(model: model) }
        .navigationTitle(item?.label ?? "Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.typing.takesKeys {
                Button("Keyboard", systemImage: "keyboard") { controller.showKeyboard() }
            }
            Menu("More", systemImage: "ellipsis.circle") {
                Toggle("Fit to width", systemImage: "arrow.left.and.right", isOn: $fitsWidth)
                Button("Copy screen", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = controller.screenText()
                }
                .disabled(!model.hasScreen)
                Button("Select all", systemImage: "selection.pin.in.out") {
                    controller.selectAll()
                }
                .disabled(!model.hasScreen)
                if model.typing.takesKeys {
                    Button("Paste", systemImage: "doc.on.clipboard") { controller.paste() }
                }
                #if DEBUG
                    Button("Measure key to echo", systemImage: "stopwatch") { measure(100) }
                        .disabled(model.typing != .allowed || measuring)
                #endif
            }
        }
        .alert(pasteTitle, isPresented: pasting, presenting: model.pendingPaste) { paste in
            Button("Paste \(paste.lines) \(paste.lines == 1 ? "line" : "lines")") {
                model.confirmPaste()
            }
            Button("Cancel", role: .cancel) { model.cancelPaste() }
        } message: { paste in
            Text(
                paste.bracketed
                    ? "The clipboard holds line breaks. The program takes them as pasted text."
                    : "The clipboard holds line breaks. Each is typed as Enter, so a line may run as a command."
            )
        }
        .alert(
            "Key to echo",
            isPresented: Binding(get: { measured != nil }, set: { if !$0 { measured = nil } })
        ) {
            Button("OK") { measured = nil }
        } message: {
            Text(measured ?? "")
        }
        .onAppear { model.setVisible(true) }
        .onDisappear {
            controller.hideKeyboard()
            model.setVisible(false)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setForeground(phase == .active)
        }
        .onChange(of: connection.terminalAccess, initial: true) { _, access in
            model.access = access
        }
        .onChange(of: connection.list.item(id: terminalID), initial: true) { _, item in
            if let item { lastItem = item }
        }
        // The switch was changed on the Mac since `hello` was asked: ask
        // again, until the two agree.
        .task(id: model.helloIsStale) {
            while model.helloIsStale && !Task.isCancelled {
                await connection.refreshHello()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: model.flash) { _, new in show(new) }
        .onChange(of: model.typing, initial: true) { debugStart() }
    }

    private var terminal: some View {
        ZStack {
            TerminalEmulatorView(model: model, controller: controller, fitsWidth: fitsWidth)
                .opacity(model.hasScreen ? (model.phase == .live ? 1 : 0.5) : 0)
                .accessibilityLabel("Terminal")
            if !model.hasScreen {
                switch model.phase {
                case .connecting, .live:
                    ProgressView("Opening the terminal…")
                case .interrupted(let why):
                    ContentUnavailableView {
                        Label("Not shown yet", systemImage: "wifi.slash")
                    } description: {
                        Text("\(why) Trying again…")
                    }
                case .ended(let end):
                    ContentUnavailableView {
                        Label(Self.title(end), systemImage: "terminal")
                    } description: {
                        Text(Self.detail(end))
                    }
                }
            }
            if let flash {
                Text(flash)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What to say above a terminal that is shown but not live.
    private var banner: (text: String, symbol: String)? {
        guard model.hasScreen else { return nil }
        switch model.phase {
        case .connecting, .live: return nil
        case .interrupted(let why):
            return ("Not live. \(why) Trying again…", "wifi.exclamationmark")
        case .ended(let end): return ("\(Self.title(end)). \(Self.detail(end))", "stop.circle")
        }
    }

    static func title(_ end: TerminalStreamModel.End) -> String {
        switch end {
        case .exited(let code?) where code != 0: "Its program ended (exit \(code))"
        case .exited: "Its program ended"
        case .unavailable: "The Mac lost this terminal"
        case .gone: "No longer on the Mac"
        case .refused: "Can't be shown"
        }
    }

    static func detail(_ end: TerminalStreamModel.End) -> String {
        switch end {
        case .exited: "This is what it left."
        case .unavailable: "It could not be reached for a minute."
        case .gone: "The terminal was closed on the Mac."
        case .refused(let why): why
        }
    }

    private var pasteTitle: String {
        let lines = model.pendingPaste?.lines ?? 0
        return lines == 1 ? "Paste a line that ends in Enter?" : "Paste \(lines) lines?"
    }

    private var pasting: Binding<Bool> {
        Binding(get: { model.pendingPaste != nil }, set: { if !$0 { model.cancelPaste() } })
    }

    private func show(_ new: TerminalStreamModel.Flash?) {
        guard let new else { return }
        withAnimation { flash = new.text }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if model.flash == new { withAnimation { flash = nil } }
        }
    }

    /// Debug builds only: time `count` keys to their echoes in a shell at
    /// its prompt, print the summary, and show it.
    private func measure(_ count: Int) {
        #if DEBUG
            measuring = true
            Task {
                let summary = await model.measureEcho(count: count)
                measuring = false
                let text = summary?.description ?? "Nothing could be typed."
                print("TempestEcho: \(text)")
                measured = text
            }
        #endif
    }

    /// Debug builds only, for screenshots and the measurement:
    /// `-TempestTerminalKeyboard YES` brings the keyboard up once typing is
    /// offered, `-TempestDebugSend <text>` types that (`\r` for Enter), and
    /// `-TempestMeasureEcho <count>` measures.
    private func debugStart() {
        #if DEBUG
            guard !debugStarted, model.typing.takesKeys else { return }
            debugStarted = true
            let defaults = UserDefaults.standard
            Task {
                try? await Task.sleep(for: .seconds(1))
                if defaults.bool(forKey: "TempestTerminalKeyboard") { controller.showKeyboard() }
                if let text = defaults.string(forKey: "TempestDebugSend") {
                    if text == "ctrl" {
                        model.toggleCtrl()
                    } else if text.hasPrefix("paste:") {
                        model.paste(
                            String(text.dropFirst(6)).replacingOccurrences(of: "\\n", with: "\n"),
                            bracketed: false)
                    } else {
                        model.type(Data(text.replacingOccurrences(of: "\\r", with: "\r").utf8))
                    }
                }
                let count = defaults.integer(forKey: "TempestMeasureEcho")
                if count > 0 { measure(count) }
            }
        #endif
    }
}

/// What it is and where, with the size it has on the Mac.
private struct TerminalHeader: View {
    let item: ListItem?
    let size: TerminalSize?
    let phase: TerminalStreamModel.Phase

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let item {
                StatusDotView(dot: item.dot)
                Text(
                    "\(Image(systemName: item.isAgent ? "sparkles" : "terminal")) \(item.kindText) · \(item.worktreeText)"
                )
                .lineLimit(1)
                .truncationMode(.middle)
                if let host = item.host {
                    Text("\(Image(systemName: "globe")) \(host)").lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let size {
                Text("\(size.columns)×\(size.rows)")
                    .monospacedDigit()
                    .accessibilityLabel("\(size.columns) columns, \(size.rows) rows")
            }
            if phase == .live {
                Text("Live").foregroundStyle(.green).fontWeight(.medium)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct StateBanner<Action: View>: View {
    let text: String
    let symbol: String
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(text, systemImage: symbol).font(.footnote)
            Spacer(minLength: 8)
            action
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.yellow.opacity(0.25))
    }
}

/// Under the terminal: what the Mac refused last, and why there is no
/// keyboard when there is none.
private struct TypingBar: View {
    let model: TerminalStreamModel

    var body: some View {
        let words = watchOnly
        if model.notice != nil || words != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let notice = model.notice {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Label(notice.title, systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold))
                                .symbolRenderingMode(.multicolor)
                            Spacer()
                            Button("Dismiss", systemImage: "xmark") { model.dismissNotice() }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                        }
                        Text(notice.detail).font(.footnote)
                    }
                    .padding(10)
                    .background(.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.yellow.opacity(0.5)))
                }
                if let words {
                    Label {
                        Text(words)
                    } icon: {
                        Image(systemName: model.typing.takesKeys ? "keyboard" : "eye")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    /// Why nothing, or not everything, can be typed.
    private var watchOnly: String? {
        if case .ended = model.phase { return nil }
        switch model.typing {
        case .allowed, .notNow:
            return nil
        case .notOffered:
            return
                "Watch only. This Mac's Tempest doesn't offer typing into terminals from the phone; update Tempest on the Mac."
        case .shellsOff:
            return "Watch only. \(TerminalNotice.howToAllowShells)"
        case .leavingShellMode:
            return
                "A shell has the keyboard here: the agent's prompt is in shell mode (!), or a shell runs in its terminal. Only Esc, ⌫ and Ctrl-C are typed."
        case .refused(.agentNotRunning):
            return "Watch only. Its program has ended."
        case .refused:
            return "Watch only. The Mac would not type into this terminal just now."
        }
    }
}
