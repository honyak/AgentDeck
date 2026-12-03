import SwiftUI

/// The helpers an agent has spawned: how many are running and what each has cost so far.
/// Their transcripts stay out of it; this is the at-a-glance view.
struct SubagentsView: View {
    let session: AgentSession

    private var running: [Subagent] { session.subagents.filter { !$0.finished } }
    private var finished: [Subagent] { session.subagents.filter(\.finished) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if session.subagents.isEmpty {
                    ContentUnavailableView("No subagents", systemImage: "arrow.triangle.branch",
                                           description: Text("This agent has not spawned any helpers."))
                        .padding(.top, 30)
                } else {
                    summary
                    if !running.isEmpty { group("Running", running) }
                    if !finished.isEmpty { group("Finished", finished) }
                    if session.subagents.count >= 60 {
                        Text("Showing the 60 most recent.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    private var summary: some View {
        let all = session.subagents
        return HStack(spacing: 12) {
            StatTile(title: "Running", value: "\(running.count)", caption: "\(finished.count) finished")
            StatTile(title: "Output tokens", value: Format.tokens(all.map(\.usage.output).reduce(0, +)),
                     caption: "\(Format.tokens(all.map(\.usage.total).reduce(0, +))) processed in total")
            StatTile(title: "Tool calls", value: "\(all.map(\.toolCalls).reduce(0, +))",
                     caption: "\(all.map(\.usage.messages).reduce(0, +)) replies")
        }
    }

    private func group(_ title: String, _ items: [Subagent]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 6)
            ForEach(items) { sub in
                SubagentRow(sub: sub)
                if sub.id != items.last?.id { Divider() }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct SubagentRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    let sub: Subagent

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: sub.finished ? "checkmark.circle" : "circle.dotted")
                .foregroundStyle(sub.finished ? Color.secondary : Color.blue)
                .symbolEffect(.pulse, isActive: !reduceMotion && activeState != .inactive && !sub.finished)
            VStack(alignment: .leading, spacing: 2) {
                Text(sub.description).lineLimit(1)
                HStack(spacing: 6) {
                    if !sub.agentType.isEmpty { Text(sub.agentType) }
                    if let tool = sub.lastTool {
                        Text("·")
                        Text(sub.finished ? "last used \(tool)" : "using \(tool)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            metric(sub.duration.map(Self.clock) ?? "—", sub.finished ? "ran" : "running")
            metric(Format.tokens(sub.usage.output), "output")
            metric("\(sub.toolCalls)", "tools")
            metric(Format.tokens(sub.contextTokens), "context")
            ModelBadge(model: sub.model)
                .frame(width: 84, alignment: .trailing)
        }
        .font(.callout)
        .padding(.vertical, 6)
        .help("\(sub.usage.total.formatted()) tokens processed over \(sub.usage.messages) replies")
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(value).font(.callout.weight(.medium).monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: 62, alignment: .trailing)
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s >= 3600 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }
}
