import SwiftUI
import TempestKit

/// A row that is chosen by tapping it.
private struct ChoiceRow<Content: View>: View {
    let isChosen: Bool
    let choose: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: choose) {
            HStack {
                content.frame(maxWidth: .infinity, alignment: .leading)
                if isChosen {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(Palette.text)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .listRowBackground(Palette.card)
    }
}

/// A list to choose one thing from, which goes back once that is done.
private struct ChoiceList<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        List { content }
            .contentMargins(.top, 8, for: .scrollContent)
            .onGround()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private func heading(_ text: String) -> some View {
    Text(text).foregroundStyle(Palette.subtext)
}

/// This Mac's worktrees: the few used last, then all, by repository.
struct WorktreePicker: View {
    let model: StartModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ChoiceList(title: "Worktree") {
            let groups = model.worktreeGroups
            let recent = model.recentWorktrees
            if !recent.isEmpty, groups.reduce(0, { $0 + $1.worktrees.count }) > 5 {
                Section {
                    ForEach(recent) { row($0, showsRepository: true) }
                } header: {
                    heading("Recent")
                }
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.worktrees) { row($0, showsRepository: false) }
                } header: {
                    heading(group.name)
                }
            }
        }
        .overlay {
            if model.worktreeGroups.isEmpty {
                EmptyState(
                    "No worktrees", systemImage: "folder",
                    message: "They show here once the Mac is connected.")
            }
        }
    }

    private func row(_ worktree: Worktree, showsRepository: Bool) -> some View {
        ChoiceRow(isChosen: model.draft.worktree?.id == worktree.id) {
            model.draft.worktree = WorktreeChoice(worktree)
            dismiss()
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(worktree.displayName)
                let under = [
                    showsRepository ? worktree.repoName : nil,
                    worktree.displayName == worktree.name ? nil : worktree.name,
                ].compactMap { $0 }
                if !under.isEmpty {
                    Text(under.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Palette.subtext)
                }
            }
        }
    }
}

/// The repositories Tempest has. More are added on the Mac.
struct RepositoryPicker: View {
    let model: StartModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ChoiceList(title: "Repository") {
            let all = model.repositories
            let recent = model.recentRepositories
            if !recent.isEmpty, all.count > 5 {
                Section {
                    ForEach(recent, content: row)
                } header: {
                    heading("Recent")
                }
            }
            Section {
                ForEach(all, content: row)
            } footer: {
                heading("The repositories in Tempest on this Mac.")
            }
        }
    }

    private func row(_ repository: Repository) -> some View {
        ChoiceRow(isChosen: model.draft.repoId == repository.id) {
            model.draft.repoId = repository.id
            dismiss()
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(repository.name)
                if !repository.path.isEmpty {
                    Text(repository.path)
                        .font(.footnote).foregroundStyle(Palette.subtext)
                        .lineLimit(2).truncationMode(.middle)
                }
            }
        }
    }
}

/// The agents on the Mac. One that can't be started from the phone is
/// there too, with the reason.
struct AgentPicker: View {
    let model: StartModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ChoiceList(title: "Agent") {
            ForEach(model.options?.agents ?? [], id: \.kind) { agent in
                if agent.refused == nil {
                    ChoiceRow(isChosen: model.draft.kind == agent.kind) {
                        model.choose(agent.kind)
                        dismiss()
                    } content: {
                        Text(agent.name)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(agent.name) · not from the phone").foregroundStyle(Palette.subtext)
                        if let message = agent.message {
                            Text(message).font(.footnote).foregroundStyle(Palette.subtext)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Palette.card)
                }
            }
        }
    }
}

/// The models the agent told of, its own default, or another by name.
struct ModelPicker: View {
    let model: StartModel
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    var body: some View {
        let models = model.agent?.models ?? []
        ChoiceList(title: "Model") {
            Section {
                ChoiceRow(isChosen: model.draft.model.isEmpty) {
                    choose("")
                } content: {
                    Text("Default")
                }
                ForEach(models) { option in
                    ChoiceRow(isChosen: model.draft.model == option.id) {
                        choose(option.id)
                    } content: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.name)
                            if option.name.lowercased() != option.id.lowercased() {
                                Text(option.id).font(.footnote).foregroundStyle(Palette.subtext)
                            }
                        }
                    }
                }
            }
            Section {
                TextField(
                    "Another model", text: $typed,
                    prompt: Text("Its name").foregroundStyle(Palette.subtext)
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { if !typed.isEmpty { choose(typed) } }
                .listRowBackground(Palette.card)
                if let problem = model.problems[.model] {
                    Text(problem).font(.footnote).foregroundStyle(Palette.red)
                        .listRowBackground(Palette.card)
                }
            } header: {
                heading("Another model")
            } footer: {
                heading("As you would name it to the agent on the Mac.")
            }
        }
        .onAppear {
            if !models.contains(where: { $0.id == model.draft.model }) { typed = model.draft.model }
        }
        .onChange(of: typed) { _, typed in
            if !typed.isEmpty || !models.contains(where: { $0.id == model.draft.model }) {
                model.choose(model: typed)
            }
        }
    }

    private func choose(_ id: String) {
        typed = ""
        model.choose(model: id)
        dismiss()
    }
}
