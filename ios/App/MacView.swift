import SwiftUI
import TempestKit

/// One Mac: connected or not, and the raw agent list as the event stream
/// delivers it. Session 6 replaces this with the real list.
struct MacView: View {
    let connection: MacConnection

    var body: some View {
        List {
            Section {
                LinkLabel(link: connection.link)
                if let hello = connection.hello {
                    LabeledContent("Features", value: hello.features.joined(separator: ", "))
                }
                if let epoch = connection.live.epoch, let seq = connection.live.seq {
                    LabeledContent("Events", value: "epoch \(epoch), seq \(seq)")
                }
            }
            Section("Agents") {
                if connection.live.agents.isEmpty {
                    Text(connection.isConnected ? "No agents running" : "—")
                        .foregroundStyle(.secondary)
                }
                ForEach(connection.live.agents) { agent in
                    AgentRow(agent: agent)
                }
            }
        }
        .navigationTitle(connection.mac.name)
    }
}

private struct AgentRow: View {
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(agent.label).font(.headline)
                Spacer()
                Text(agent.status.rawValue + (agent.needs.map { " (\($0))" } ?? ""))
                    .font(.subheadline.monospaced())
                    .foregroundStyle(.secondary)
            }
            Text("\(agent.kind.rawValue) · \(agent.worktreeName ?? agent.worktreePath)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(agent.id).font(.caption2.monospaced()).foregroundStyle(.tertiary)
        }
    }
}
