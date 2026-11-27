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
        let entries = ChatEntry.entries(session.info.feed)
        let newestReply = session.info.feed.last { $0.kind == .assistant }?.id
        LazyVStack(alignment: .leading, spacing: 11) {
            if entries.isEmpty {
                Text("Nothing to report yet.").font(DeckFont.body).foregroundStyle(pal[1])
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                switch entry {
                case .steps(let steps):
                    ToolSteps(steps: steps, style: .deck(pal),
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
                stamp("YOU", item.time).font(DeckFont.label).foregroundStyle(pal.dark ? pal[1] : pal[2])
                DeckOrder(text: item.text)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Your messages are slips of the ink colour. On a dark theme that would be a
            // block of white, so they are a raised shade of the panel instead.
            .foregroundStyle(pal.dark ? pal[0] : pal[3])
            .background(pal.dark ? pal[2] : pal[0])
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

extension ChatEntry {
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

/// How a run of tool calls is drawn: The Deck's paper, or the app's own look.
struct StepsStyle {
    var font: Font
    var ink: Color          // failures
    var dim: Color          // everything else
    var bar: Color
    var capitals: Bool

    static func deck(_ pal: DeckPalette) -> StepsStyle {
        StepsStyle(font: DeckFont.label, ink: pal[0], dim: pal[1], bar: pal[2], capitals: true)
    }
    static let plain = StepsStyle(font: .callout.monospaced(), ink: Palette.red, dim: .secondary,
                                  bar: Color.secondary.opacity(0.35), capitals: false)
}

/// A run of tool calls. Finished runs fold to a tally; the run in progress shows its last few.
/// Both conversation views use this, so the same chat reads the same in each.
struct ToolSteps: View {
    let steps: [FeedItem]
    let style: StepsStyle
    var live = false
    @State private var open = false

    var body: some View {
        let failed = steps.filter(\.failed).count
        let shown = open ? steps : live ? Array(steps.suffix(3)) : steps.count == 1 ? steps : []
        VStack(alignment: .leading, spacing: 3) {
            if steps.count > 1 {
                Button { open.toggle() } label: {
                    (Text(open ? "▾ " : "▸ ")
                     + Text(style.capitals ? "\(steps.count) STEPS" : "\(steps.count) steps").fontWeight(.heavy)
                     // Before the tally, so a narrow column cuts the tally short and not this.
                     + Text(failed > 0 ? (style.capitals ? "  ✗ \(failed) FAILED" : "  ✗ \(failed) failed") : "")
                        .fontWeight(.heavy).foregroundColor(style.ink)
                     + Text("  \(ChatEntry.tally(steps))"))
                        .font(style.font).lineLimit(1)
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
                    .font(style.font).lineLimit(open ? 3 : 1).truncationMode(.middle)
                    .foregroundStyle(step.failed ? style.ink : style.dim)
                    .padding(.leading, steps.count > 1 ? 12 : 0)
                    .textSelection(.enabled)
            }
        }
        .foregroundStyle(style.dim)
        .padding(.leading, 8)
        .overlay(alignment: .leading) { Rectangle().fill(style.bar).frame(width: 3) }
    }
}
