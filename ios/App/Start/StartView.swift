import SwiftUI
import TempestKit

/// The sheet that starts work: the form, and once it is sent, how it goes
/// until it has ended or the user leaves it to go on.
struct StartView: View {
    let mac: String?
    @Environment(Starts.self) private var starts
    @State private var pages: [StartPage] = []

    var body: some View {
        NavigationStack(path: $pages) {
            if let model = mac.flatMap(starts.model) {
                Group {
                    if let id = model.watched, let start = model[id] {
                        StartWaiting(model: model, start: start)
                    } else {
                        #if DEBUG
                            // `-TempestStartEnd YES` shows the form's end,
                            // for a screenshot.
                            ScrollViewReader { proxy in
                                StartForm(model: model)
                                    .task {
                                        guard
                                            UserDefaults.standard.bool(forKey: "TempestStartEnd")
                                        else { return }
                                        try? await Task.sleep(for: .seconds(1))
                                        proxy.scrollTo(StartForm.end, anchor: .bottom)
                                    }
                            }
                        #else
                            StartForm(model: model)
                        #endif
                    }
                }
                .navigationDestination(for: StartPage.self) { page in
                    switch page {
                    case .worktree: WorktreePicker(model: model)
                    case .repository: RepositoryPicker(model: model)
                    case .agent: AgentPicker(model: model)
                    case .model: ModelPicker(model: model)
                    }
                }
            }
        }
        #if DEBUG
            .task {
                // `-TempestStartPage agent` opens that page of the form.
                guard let name = UserDefaults.standard.string(forKey: "TempestStartPage"),
                    let page = StartPage(rawValue: name)
                else { return }
                try? await Task.sleep(for: .seconds(2))
                pages = [page]
            }
        #endif
        .presentationBackground(Palette.ground)
    }
}

/// The form's own pages, each to choose one thing on.
enum StartPage: String, Hashable { case worktree, repository, agent, model }

/// What to start and where. Short enough for the usual case: the last
/// worktree and agent are chosen, and the prompt is ready to be written.
private struct StartForm: View {
    @Bindable var model: StartModel
    @Environment(Navigator.self) private var navigator
    static let end = "end"

    var body: some View {
        let problems = model.problems
        Form {
            if let notice = model.notice {
                StartNoticeRow(model: model, notice: notice)
            }
            if let lacks = model.lacks {
                Label(lacks, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(Palette.subtext)
                    .listRowBackground(Color.clear)
            }
            WhereSection(model: model, problems: problems)
            if model.startsAgent { PromptSection(model: model, problems: problems) }
            AgentSection(model: model, problems: problems)
            if model.draft.place == .newWorktree {
                WorktreeSection(model: model, problems: problems)
            }
        }
        .onGround()
        .foregroundStyle(Palette.text)
        // The keyboard leaves little room, so none is given away.
        .listSectionSpacing(14)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(model.draft.place == .worktree ? "New agent" : "New worktree")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                // What is written is kept, so this is not "Cancel".
                Button("Close", systemImage: "xmark") { navigator.sheet = nil }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    model.start()
                } label: {
                    Text(model.startsAgent ? "Start" : "Make")
                        .foregroundStyle(model.canStart ? Palette.onBlue : Palette.subtext)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canStart)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .onChange(of: model.worktreeGroups.isEmpty) { model.fillIn() }
        .onChange(of: model.notice, initial: true) { _, notice in
            if let notice { say("\(notice.title). \(notice.detail)") }
        }
        .onChange(of: model.lacks) { old, lacks in if old != nil, let lacks { say(lacks) } }
    }
}

/// Why the last try came to nothing, and what can be done about it.
private struct StartNoticeRow: View {
    let model: StartModel
    let notice: StartNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NoticeTitle(title: notice.title) { model.dismissNotice() }
            Text(notice.detail).font(.footnote).textSelection(.enabled)
            switch notice.action {
            case .useExisting(let worktree):
                Button("Start it in \(worktree.name)") { model.take(.useExisting(worktree)) }
                    .buttonStyle(KeyButtonStyle())
            case .makeBranch:
                Button("Make it as a new branch") { model.take(.makeBranch) }
                    .buttonStyle(KeyButtonStyle())
            case nil: EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .noticeBox()
        .inBar(upTo: .accessibility3)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .contain)
    }
}

/// A menu in its row, or a page of its own at the sizes a menu would cut off.
private struct ChoiceStyle: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            content.pickerStyle(.navigationLink)
        } else {
            content.pickerStyle(.menu).tint(Palette.text)
        }
    }
}

/// Something the Mac would refuse, under the field it is in.
private struct Problem: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(Palette.red)
        }
    }
}

/// An existing worktree, or a new one in a repository.
private struct WhereSection: View {
    @Bindable var model: StartModel
    let problems: [StartModel.Field: String]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if model.access.launch, model.access.createWorktree {
            Section {
                if typeSize.isAccessibilitySize {
                    // Segments do not grow with the text, and a menu cuts
                    // off what takes two lines.
                    choice.pickerStyle(.inline).labelsHidden().listRowBackground(Palette.card)
                } else {
                    // As tall as a finger needs.
                    choice.pickerStyle(.segmented).controlSize(.extraLarge)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        Section {
            if model.draft.place == .worktree {
                NavigationLink(value: StartPage.worktree) {
                    LabeledContent("Worktree") {
                        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing) {
                            Text(model.draft.worktree?.name ?? "Choose").foregroundStyle(
                                Palette.text)
                            if let repo = model.draft.worktree?.repoName {
                                Text(repo).font(.footnote).foregroundStyle(Palette.subtext)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Problem(text: problems[.worktree])
            } else {
                NavigationLink(value: StartPage.repository) {
                    LabeledContent("Repository") {
                        Text(model.repository?.name ?? "Choose").foregroundStyle(Palette.text)
                    }
                }
                Problem(text: problems[.repository])
            }
        } footer: {
            if model.draft.place == .newWorktree {
                // Below, where the keyboard may cover it, the name can be
                // changed. What it is now is said here.
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan)
                    Problem(text: problems[.name])
                    Problem(text: problems[.branch])
                }
                .foregroundStyle(Palette.subtext)
            }
        }
        .listRowBackground(Palette.card)
    }

    private var choice: some View {
        Picker("Where", selection: $model.draft.place) {
            Text("In a worktree").tag(StartDraft.Place.worktree)
            Text("New worktree").tag(StartDraft.Place.newWorktree)
        }
    }

    private var plan: String {
        let made = "Makes the worktree \(model.worktreeName)"
        let branch = model.draft.branchName
        switch model.draft.branch {
        case .existing:
            return "\(made), on the branch \(branch.isEmpty ? "you name below" : branch)."
        case .new where !model.canNameBranch: return "\(made)."
        case .new:
            return branch.isEmpty
                ? "\(made), on a new branch of that name." : "\(made), on the new branch \(branch)."
        }
    }
}

/// What to ask of the agent first. It may be left empty.
private struct PromptSection: View {
    @Bindable var model: StartModel
    let problems: [StartModel.Field: String]
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var isWriting: Bool
    /// It was being written in when the phone was folded.
    @State private var wasWriting = false

    var body: some View {
        Section {
            TextField("What should it do?", text: $model.draft.prompt, axis: .vertical)
                .lineLimit(3...12)
                .focused($isWriting)
                .accessibilityLabel("Prompt")
                // Folding takes the keyboard away with the column it was in.
                .background {
                    WindowWatcher(
                        leaving: { wasWriting = isWriting },
                        returned: {
                            if wasWriting { isWriting = true }
                            wasWriting = false
                        })
                }
            Problem(text: problems[.prompt])
            if let caution = model.caution {
                Text(caution).font(.footnote).foregroundStyle(Palette.subtext)
            }
        } header: {
            Text("Prompt").foregroundStyle(Palette.subtext)
        }
        .listRowBackground(Palette.card)
        .task {
            // Ready to write or dictate, unless there is something to read
            // first, or the keyboard would leave no room to read it in.
            guard model.notice == nil, !typeSize.isAccessibilitySize else { return }
            #if DEBUG
                if UserDefaults.standard.bool(forKey: "TempestNoKeyboard") { return }
            #endif
            isWriting = true
        }
    }
}

/// Which agent, and how.
private struct AgentSection: View {
    @Bindable var model: StartModel
    let problems: [StartModel.Field: String]

    var body: some View {
        if model.access.launch {
            Section {
                if model.draft.place == .newWorktree {
                    Toggle("Start an agent in it", isOn: $model.draft.startsAgent)
                }
                if model.startsAgent { rows }
            } header: {
                Text("Agent").foregroundStyle(Palette.subtext)
            } footer: {
                if model.startsAgent, model.agent?.planMode == true {
                    Text(
                        "Your default is how it starts on the Mac, with the settings you have there."
                    )
                    .foregroundStyle(Palette.subtext)
                }
            }
            .listRowBackground(Palette.card)
        }
    }

    @ViewBuilder private var rows: some View {
        if model.options != nil {
            NavigationLink(value: StartPage.agent) {
                LabeledContent("Agent") {
                    Text(model.agent?.name ?? model.draft.kind?.displayName ?? "Choose")
                        .foregroundStyle(Palette.text)
                }
            }
            Problem(text: problems[.agent])
            NavigationLink(value: StartPage.model) {
                LabeledContent("Model") {
                    Text(modelName).foregroundStyle(Palette.text)
                }
            }
            Problem(text: problems[.model])
            if !model.efforts.isEmpty {
                Picker("Effort", selection: $model.draft.effort) {
                    Text("Default").tag(String?.none)
                    ForEach(model.efforts, id: \.self) { effort in
                        Text(Self.name(ofEffort: effort)).tag(String?.some(effort))
                    }
                }
                .modifier(ChoiceStyle())
            }
            if model.agent?.planMode == true {
                Picker("Mode", selection: $model.draft.plans) {
                    Text("Your default").tag(false)
                    Text("Plan").tag(true)
                }
                .modifier(ChoiceStyle())
            }
        } else if let problem = model.optionsProblem {
            Text("The Mac didn't say which agents it has. \(problem)").font(.footnote)
            Button("Try again") { Task { await model.loadOptions() } }
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("Asking the Mac which agents it has…").foregroundStyle(Palette.subtext)
            }
        }
    }

    private var modelName: String {
        let id = model.draft.model
        if id.isEmpty { return "Default" }
        return model.agent?.models.first { $0.id == id }?.name ?? id
    }

    static func name(ofEffort effort: String) -> String {
        effort == "xhigh" ? "Extra high" : effort.capitalized
    }
}

/// What the new worktree is called, and its branch.
private struct WorktreeSection: View {
    @Bindable var model: StartModel
    let problems: [StartModel.Field: String]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Section {
            plain(
                TextField("Name", text: $model.draft.name, prompt: prompt(model.suggestedName)),
                called: "Name")
            if let namesake = model.namesake, problems[.name] != nil {
                Button("Start it in \(namesake.name) instead") {
                    model.take(.useExisting(namesake))
                }
            }
            labelled("Title") {
                TextField("Title", text: $model.draft.title, prompt: prompt("Optional"))
            }
            Problem(text: problems[.title])
            Picker("Branch", selection: $model.draft.branch) {
                Text(model.canNameBranch ? "New" : "None").tag(StartDraft.BranchKind.new)
                Text("Existing").tag(StartDraft.BranchKind.existing)
            }
            .modifier(ChoiceStyle())
            if model.draft.branch == .existing || model.canNameBranch {
                plain(
                    TextField(
                        "Branch name", text: $model.draft.branchName,
                        prompt: prompt(
                            model.draft.branch == .existing
                                ? "Here or on a remote" : model.worktreeName)),
                    called: "Branch name"
                )
                .id(StartForm.end)
            }
        } header: {
            Text("Worktree").foregroundStyle(Palette.subtext)
        } footer: {
            Text(
                "Left empty, the name comes from the title or the prompt. The title is what Tempest's sidebar calls it."
            )
            .foregroundStyle(Palette.subtext)
        }
        .listRowBackground(Palette.card)
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Palette.subtext) }

    private func labelled(_ name: String, @ViewBuilder _ field: () -> some View) -> some View {
        LabeledContent(name) {
            field()
                // Under its name at the largest sizes, and not beside it.
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .accessibilityLabel(name)
        }
    }

    /// For a name git sees: nothing is corrected or capitalised.
    private func plain(_ field: some View, called name: String) -> some View {
        labelled(name) { field }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }
}

/// How a start goes, while the user waits for it.
private struct StartWaiting: View {
    let model: StartModel
    let start: WorkStart
    @Environment(Navigator.self) private var navigator

    var body: some View {
        let progress = model.progress[start.id] ?? .asking
        EmptyState {
            Label {
                Text(start.title(progress))
            } icon: {
                if progress == .noAnswer {
                    Image(systemName: "wifi.exclamationmark")
                } else {
                    ProgressView().controlSize(.large)
                }
            }
        } message: {
            VStack(spacing: 8) {
                Text(start.detail(progress))
                Text(start.askedAt, style: .timer).monospacedDigit().font(.footnote)
                    .accessibilityLabel("Since")
            }
        } actions: {
            Button {
                navigator.sheet = nil
            } label: {
                Text("Leave it running").foregroundStyle(Palette.onBlue).frame(minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            if progress == .noAnswer, !start.isUnderWay {
                Button("Stop asking") { model.giveUp(start.id) }
                    .frame(minHeight: touchTarget)
            }
            Text("The list says how it ends.")
                .font(.footnote).foregroundStyle(Palette.subtext)
        }
        .background(Palette.ground.ignoresSafeArea())
        .navigationTitle(start.makesWorktree ? "New worktree" : "New agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { navigator.sheet = nil }
            }
        }
        .onChange(of: progress, initial: true) { _, progress in
            say("\(start.title(progress)) \(start.detail(progress))")
        }
    }
}
