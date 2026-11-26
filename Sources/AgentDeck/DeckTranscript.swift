import SwiftUI

extension MarkdownStyle {
    /// Agent replies on The Deck's paper: palette ink, square corners.
    static func deck(_ pal: DeckPalette) -> MarkdownStyle {
        MarkdownStyle(size: 13.5, ink: pal[0], dim: pal[1], codeFill: pal[2].opacity(0.4), line: pal[1].opacity(0.55), corner: 0)
    }
}

/// The conversation as The Deck shows it: your messages as dark slips, replies as
/// formatted text, and each run of tool calls folded into one line you can open.
struct DeckTranscript: View {
    let session: AgentSession
    let pal: DeckPalette

    var body: some View {
        let entries = ChatEntry.entries(Array(session.info.feed.suffix(60)))
        let newestReply = session.info.feed.last { $0.kind == .assistant }?.id
        LazyVStack(alignment: .leading, spacing: 11) {
            if entries.isEmpty {
                Text("Nothing to report yet.").font(DeckFont.body).foregroundStyle(pal[1])
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                switch entry {
                case .steps(let steps):
                    DeckSteps(steps: steps, pal: pal,
                              live: index == entries.count - 1 && session.state == .working)
                case .message(let item):
                    message(item, opensTurn: index == 0 || !entries[index - 1].isAgent, newest: item.id == newestReply)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stamp(_ who: String, _ time: Date?) -> Text {
        Text(who).fontWeight(.heavy) + Text(time.map { "  " + $0.formatted(date: .omitted, time: .shortened) } ?? "")
    }

    @ViewBuilder
    private func message(_ item: FeedItem, opensTurn: Bool, newest: Bool) -> some View {
        switch item.kind {
        case .user:
            VStack(alignment: .leading, spacing: 3) {
                stamp("YOU", item.time).font(DeckFont.label).foregroundStyle(pal[2])
                DeckOrder(text: item.text)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(pal[3])
            .background(pal[0])
        case .assistant:
            VStack(alignment: .leading, spacing: 4) {
                // One name per turn; the replies between tool runs follow on without it.
                if opensTurn {
                    stamp(session.provider.title.uppercased(), item.time).font(DeckFont.label).foregroundStyle(pal[1])
                }
                AgentReply(text: item.text, style: .deck(pal), startsOpen: newest)
            }
        case .note:
            HStack(spacing: 8) {
                Rectangle().fill(pal[1]).frame(height: 1)
                Text(item.text.uppercased()).font(DeckFont.label).foregroundStyle(pal[1]).fixedSize()
                Rectangle().fill(pal[1]).frame(height: 1)
            }
        case .tool:
            EmptyView()
        }
    }
}

private extension ChatEntry {
    var isAgent: Bool {
        switch self {
        case .steps: return true
        case .message(let item): return item.kind == .assistant
        }
    }
}

/// Something you said. A long paste shows its first lines until asked for the rest.
private struct DeckOrder: View {
    let text: String
    @State private var open = false

    var body: some View {
        let long = text.count > 900
        VStack(alignment: .leading, spacing: 4) {
            Text(long && !open ? Markdown.excerpt(text, limit: 500) : text)
                .font(DeckFont.body).lineSpacing(2).textSelection(.enabled)
            if long {
                Button(open ? "▴ SHOW LESS" : "▾ SHOW ALL") { open.toggle() }
                    .buttonStyle(.plain).font(DeckFont.label)
            }
        }
    }
}

/// A run of tool calls. Finished runs fold to a tally; the run in progress shows its last few.
struct DeckSteps: View {
    let steps: [FeedItem]
    let pal: DeckPalette
    var live = false
    @State private var open = false

    var body: some View {
        let failed = steps.filter(\.failed).count
        let shown = open ? steps : live ? Array(steps.suffix(3)) : steps.count == 1 ? steps : []
        VStack(alignment: .leading, spacing: 3) {
            if steps.count > 1 {
                Button { open.toggle() } label: {
                    (Text(open ? "▾ " : "▸ ")
                     + Text("\(steps.count) STEPS").fontWeight(.heavy)
                     + Text("  \(ChatEntry.tally(steps))")
                     + Text(failed > 0 ? "  ✗ \(failed) FAILED" : "").fontWeight(.heavy))
                        .font(DeckFont.label).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Fold these steps" : "Show every step")
            }
            ForEach(shown) { step in
                (Text(step.failed ? "✗ " : "· ").fontWeight(.heavy)
                 + Text(step.title).fontWeight(.heavy)
                 + Text(step.text.isEmpty ? "" : "  \(step.text)"))
                    .font(DeckFont.label).lineLimit(open ? 3 : 1).truncationMode(.middle)
                    .foregroundStyle(step.failed ? pal[0] : pal[1])
                    .padding(.leading, steps.count > 1 ? 12 : 0)
                    .textSelection(.enabled)
            }
        }
        .foregroundStyle(pal[1])
        .padding(.leading, 8)
        .overlay(alignment: .leading) { Rectangle().fill(pal[2]).frame(width: 3) }
    }
}
