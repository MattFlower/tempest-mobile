import SwiftUI
import TempestKit

/// Under the list: what was started and left to go on, and how each ended
/// until the user has dealt with it.
struct StartCards: View {
    let mac: String
    @Environment(Starts.self) private var starts

    var body: some View {
        if let model = starts.model(for: mac) {
            let shown = model.starts.filter { $0.id != model.watched }
            if !shown.isEmpty {
                ViewThatFits(in: .vertical) {
                    cards(shown, model)
                    ScrollView { cards(shown, model) }
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(BarBackground(edge: .top))
            }
        }
    }

    private func cards(_ shown: [WorkStart], _ model: StartModel) -> some View {
        VStack(spacing: 8) {
            ForEach(shown.reversed()) { StartCard(mac: mac, model: model, start: $0) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Over an agent or a terminal that covers the list: how the last start
/// ended, since the list can't say it there.
struct StartEndings: View {
    let mac: String
    @Environment(Starts.self) private var starts
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if width == .compact, let model = starts.model(for: mac),
            let ended = model.starts.last(where: { $0.outcome != nil })
        {
            EndingLine(mac: mac, model: model, start: ended)
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
                .modifier(BarBackground(edge: .bottom))
        }
    }
}

/// How a start ended, in as little room as it takes: an agent is being read
/// or answered under it. The card in the list has the rest.
private struct EndingLine: View {
    let mac: String
    let model: StartModel
    let start: WorkStart
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if let ending = start.ending {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(ending.title).font(.footnote.weight(.semibold)).lineLimit(2)
                    Text(under).font(.footnote).foregroundStyle(Palette.subtext).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                if case .started(let agent) = start.outcome {
                    if navigator.opened?.item != agent {
                        Button("Open") {
                            navigator.open(agent: agent, on: mac)
                            model.dismiss(start.id)
                        }
                        .buttonStyle(KeyButtonStyle())
                    }
                } else {
                    Button("Show") { navigator.close() }.buttonStyle(KeyButtonStyle())
                }
                Button("Dismiss", systemImage: "xmark") { model.dismiss(start.id) }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Palette.subtext)
                    .frame(width: touchTarget, height: touchTarget)
                    .contentShape(Rectangle())
                    .padding(.trailing, -10)
            }
            .foregroundStyle(Palette.text)
            .inBar()
        }
    }

    /// Over the very agent it started there is only what the Mac added.
    private var under: String {
        if case .started(let agent) = start.outcome, navigator.opened?.item == agent,
            !start.notes.isEmpty
        {
            return start.notes.joined(separator: " ")
        }
        return "\(start.what), \(start.repoName)"
    }
}

/// One start: that it goes on, or how it ended and what can be done.
private struct StartCard: View {
    let mac: String
    let model: StartModel
    let start: WorkStart
    @Environment(Navigator.self) private var navigator
    @State private var replacing = false

    var body: some View {
        Group {
            if let ending = start.ending {
                ended(ending)
            } else {
                goingOn(model.progress[start.id] ?? .asking)
            }
        }
        .foregroundStyle(Palette.text)
        .inBar(upTo: .accessibility3)
    }

    private func goingOn(_ progress: StartProgress) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if progress == .noAnswer {
                Image(systemName: "wifi.exclamationmark").accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(start.title(progress)).font(.subheadline.weight(.semibold))
                if progress == .noAnswer {
                    Text(start.detail(progress)).font(.footnote)
                } else {
                    Text(start.askedAt, style: .timer).monospacedDigit().font(.footnote)
                        .foregroundStyle(Palette.subtext)
                }
                if progress == .noAnswer, !start.isUnderWay {
                    Button("Stop asking") { putBack { model.giveUp(start.id) } }
                        .buttonStyle(KeyButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private func ended(_ ending: StartNotice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(
                    ending.title,
                    systemImage: isGood ? "checkmark.circle" : "exclamationmark.triangle.fill"
                )
                .font(.subheadline.weight(.semibold))
                .symbolRenderingMode(isGood ? .monochrome : .multicolor)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { model.dismiss(start.id) }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Palette.subtext)
                    .frame(width: touchTarget, height: touchTarget)
                    .contentShape(Rectangle())
                    .padding(-10)
            }
            Text(([ending.detail] + start.notes).joined(separator: "\n"))
                .font(.footnote)
                .lineLimit(8)
            action
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardBox(isGood: isGood))
        .accessibilityElement(children: .contain)
        .confirmationDialog(
            "Replace what you were writing?", isPresented: $replacing, titleVisibility: .visible
        ) {
            Button("Replace it", role: .destructive) { show { model.takeBack(start.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The form has another prompt in it that isn't sent yet.")
        }
    }

    private var isGood: Bool {
        switch start.outcome {
        case .started, .made: true
        default: false
        }
    }

    @ViewBuilder private var action: some View {
        switch start.outcome {
        case .started(let agent):
            if navigator.opened?.item != agent {
                Button("Open") {
                    navigator.open(agent: agent, on: mac)
                    // Its notes were read here.
                    model.dismiss(start.id)
                }
                .buttonStyle(KeyButtonStyle())
            }
        case .made(let worktree):
            Button("Show in the list") {
                navigator.reveal(worktree: worktree.id, on: mac)
                model.dismiss(start.id)
            }
            .buttonStyle(KeyButtonStyle())
        case .agentFailed:
            Button("Start an agent there…") { putBack { model.takeBack(start.id) } }
                .buttonStyle(KeyButtonStyle())
        case .refused, .notFound, .uncertain:
            Button("Back to the form…") { putBack { model.takeBack(start.id) } }
                .buttonStyle(KeyButtonStyle())
        case nil: EmptyView()
        }
    }

    /// Put it back in the form, asking first if that would lose something.
    private func putBack(_ act: @escaping () -> Void) {
        if model.draft.hasText, start.outcome != nil { replacing = true } else { show(act) }
    }

    private func show(_ act: () -> Void) {
        act()
        navigator.sheet = .start
    }
}

private struct CardBox: ViewModifier {
    let isGood: Bool

    func body(content: Content) -> some View {
        if isGood {
            content
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.key))
        } else {
            content.noticeBox()
        }
    }
}
