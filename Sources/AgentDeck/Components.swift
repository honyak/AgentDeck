import SwiftUI
import Charts
import AppKit

extension AgentProvider {
    /// Stronger text shades keep the provider accents readable in both appearances.
    var labelColor: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex: Int
            switch self {
            case .claude: hex = dark ? 0xffb86b : 0x985012
            case .codex: hex = dark ? 0x6ad7df : 0x0b646b
            case .lmStudio: hex = dark ? 0xb3a6ff : 0x4a3bb0
            }
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                           green: CGFloat((hex >> 8) & 0xff) / 255,
                           blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }
}

extension Date {
    /// This date dropped to the whole second, for `Text(date, style: .relative)`.
    ///
    /// A relative text redraws every second, counted from its own date. Chats' dates fall at
    /// different fractions of a second, so each text re-laid out the whole window at its own
    /// moment: seven chats meant seven layouts a second, about 18% of a core with the window
    /// idle on the Overview. On whole seconds they all tick together, once a second. What they
    /// show differs from the exact date by under a second.
    var wholeSecond: Date { Date(timeIntervalSinceReferenceDate: timeIntervalSinceReferenceDate.rounded(.down)) }
}

/// What AgentDeck can do for a provider's chats. Each is a switch so a new provider has to choose.
extension AgentProvider {
    /// Model, effort and Remote Control are set by typing Claude Code's own commands.
    var hasClaudeCommands: Bool {
        switch self {
        case .claude: true
        case .codex, .lmStudio: false
        }
    }

    /// AgentDeck can read the CLI's multiple-choice questions and answer them.
    var answersQuestions: Bool {
        switch self {
        case .claude: true
        case .codex, .lmStudio: false
        }
    }

    /// Clearing starts a new conversation (`/new`) and keeps the old one in history.
    var clearStartsNewConversation: Bool {
        switch self {
        case .claude: false
        case .codex, .lmStudio: true
        }
    }

    /// The chat's name can be changed from AgentDeck; the icon always can.
    var canRename: Bool {
        switch self {
        case .claude, .codex: true
        case .lmStudio: false
        }
    }

    /// The CLI reports its subagents.
    var hasSubagents: Bool {
        switch self {
        case .claude, .lmStudio: true
        case .codex: false
        }
    }

    /// The Environment tab reads Claude Code's files.
    var hasEnvironment: Bool {
        switch self {
        case .claude: true
        case .codex, .lmStudio: false
        }
    }

    /// The label and help for opening the CLI's own model picker in its terminal.
    var terminalModelPicker: (label: String, help: String)? {
        switch self {
        case .claude: nil
        case .codex: ("Change Model / Effort…", "Open Codex's model and reasoning effort picker in its terminal")
        case .lmStudio: ("Change Model…", "Open opencode's model picker in its terminal")
        }
    }

    /// "Claude, Codex or LM Studio"
    static func spoken(_ providers: [AgentProvider], joinedBy word: String = "or") -> String {
        let titles = providers.map(\.title)
        guard titles.count > 1 else { return titles.first ?? "" }
        return titles.dropLast().joined(separator: ", ") + " \(word) " + titles[titles.count - 1]
    }
}

extension SessionStore {
    /// Providers worth a section of their own. LM Studio appears once it is installed or has a chat.
    var shownProviders: [AgentProvider] {
        AgentProvider.allCases.filter { provider in
            switch provider {
            case .claude, .codex: true
            case .lmStudio: lmStudio.installed || !sessions(for: .lmStudio).isEmpty
            }
        }
    }

    /// "3 Claude · 1 LM Studio", leaving out providers with nothing running.
    var providerCounts: String {
        let parts = AgentProvider.allCases.compactMap { provider -> String? in
            let n = sessions(for: provider).count
            return n > 0 ? "\(n) \(provider.title)" : nil
        }
        return parts.isEmpty ? "None running" : parts.joined(separator: " · ")
    }
}

extension LMStudioStatus {
    /// One line for LM Studio's state: "Server on · port 1234".
    var summary: String {
        if !installed { return "Not installed" }
        if serverRunning { return "Server on" + (port.map { " · port \($0)" } ?? "") }
        return appRunning ? "App open, server off" : "App closed"
    }
}

struct ProviderBadge: View {
    let provider: AgentProvider

    var body: some View {
        Text(provider.title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(provider.color.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(provider.color.opacity(0.35), lineWidth: 0.5))
            .foregroundStyle(provider.labelColor)
            .accessibilityLabel("\(provider.title) chat")
    }
}

extension View {
    @ViewBuilder
    func acceptsSessionDrops(for session: AgentSession, selectOnDrop: Bool = false) -> some View {
        if session.isLiveTerminal {
            acceptsDrops(for: session.id, selectOnDrop: selectOnDrop)
        } else {
            self
        }
    }
}

/// Shows whether Remote Control is on for a session. When on, clicking opens its page.
struct RemoteControlBadge: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession
    let compact: Bool

    var body: some View {
        let on = session.remoteControlOn
        Group {
            if !session.provider.hasClaudeCommands {
                EmptyView()
            } else if compact {
                Image(systemName: on ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .font(.caption)
                    .foregroundStyle(on ? Color.green : Color.secondary.opacity(0.5))
            } else {
                Button {
                    if let url = session.remoteControlURL {
                        NSWorkspace.shared.open(url)
                    } else {
                        store.send("/remote-control", to: session)
                    }
                } label: {
                    Label(on ? "RC on" : "RC off",
                          systemImage: on ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background((on ? Color.green : Color.gray).opacity(0.18), in: Capsule())
                        .foregroundStyle(on ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .help(on ? "Remote Control is on. Click to open this chat on claude.ai; it is also in the Claude mobile app."
                 : "Remote Control is off. Click to turn it on for this chat.")
    }
}

/// Ring showing how full the context window is, with the percentage in the middle.
struct ContextRing: View {
    let session: AgentSession
    var size: CGFloat = 54

    var body: some View {
        ZStack {
            Circle().stroke(Palette.track, lineWidth: size * 0.11)
            if session.info.contextTokens != nil, session.contextWindow > 0 {
                Circle()
                    .trim(from: 0, to: max(0.01, session.contextFraction))
                    .stroke(Palette.context(session.contextFraction),
                            style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Text(session.info.contextTokens == nil || session.contextWindow == 0 ? "—" : session.contextPercent)
                .font(.system(size: size * 0.26, weight: .semibold).monospacedDigit())
        }
        .frame(width: size, height: size)
        .help(contextHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(contextHelp)
    }

    private var contextHelp: String {
        guard session.info.contextTokens != nil else { return "Context usage is unavailable for this chat" }
        guard session.contextWindow > 0 else { return "\(Format.tokens(session.info.contextTokens)) context tokens; window size unavailable" }
        return "Context: \(Format.tokens(session.info.contextTokens)) of \(session.contextWindowIsExact ? "" : "about ")\(Format.tokens(session.contextWindow))"
    }
}

/// Thin bar version of the context gauge, for list rows.
struct ContextBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(Palette.context(fraction))
                    .frame(width: max(3, geo.size.width * fraction))
            }
        }
        .frame(height: 3)
    }
}

/// Output tokens per minute over the last hour, as a small filled line.
struct Sparkline: View {
    let values: [Int]
    var color: Color = Palette.blue

    var body: some View {
        Chart(Array(values.enumerated()), id: \.offset) { index, value in
            AreaMark(x: .value("Minute", index), y: .value("Tokens", value))
                .foregroundStyle(color.opacity(0.18))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Minute", index), y: .value("Tokens", value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...max(1, values.max() ?? 1))
        .help("Output tokens per minute, last 60 minutes")
    }
}

struct StatTile<Content: View>: View {
    let title: String
    let value: String
    var caption: String = ""
    @ViewBuilder var extra: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold).monospacedDigit())
            if !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            extra
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

extension StatTile where Content == EmptyView {
    init(title: String, value: String, caption: String = "") {
        self.init(title: title, value: value, caption: caption) { EmptyView() }
    }
}

/// One segment per agent state, sized by how many agents are in it.
struct StateStrip: View {
    let sessions: [AgentSession]

    private var groups: [(state: AgentState, count: Int)] {
        let order: [AgentState] = [.needsYou, .working, .idle]
        var out = order.map { s in (s, sessions.filter { $0.state == s }.count) }
        let other = sessions.count - out.map(\.1).reduce(0, +)
        if other > 0 { out.append((.other("Other"), other)) }
        return out.filter { $0.1 > 0 }.map { (state: $0.0, count: $0.1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(groups, id: \.state.label) { g in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(g.state.color)
                            .frame(width: max(6, (geo.size.width - CGFloat(groups.count - 1) * 2)
                                              * CGFloat(g.count) / CGFloat(max(sessions.count, 1))))
                    }
                }
            }
            .frame(height: 8)
            HStack(spacing: 10) {
                ForEach(groups, id: \.state.label) { g in
                    HStack(spacing: 4) {
                        Circle().fill(g.state.color).frame(width: 7, height: 7)
                        Text("\(g.count) \(g.state.label.lowercased())")
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// Horizontal bars for the tools a session has called most.
struct ToolBars: View {
    let tools: [ToolCount]
    var limit = 5

    var body: some View {
        let top = Array(tools.prefix(limit))
        let maxCount = max(top.map(\.count).max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(top) { tool in
                HStack(spacing: 6) {
                    Text(tool.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 130, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Palette.blue)
                            .frame(width: max(2, geo.size.width * CGFloat(tool.count) / CGFloat(maxCount)))
                    }
                    .frame(height: 6)
                    Text("\(tool.count)")
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// The per-agent actions, shared by the row context menu, the card menu and the detail bar.
struct AgentActions: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession

    var body: some View {
        Button(session.isLiveTerminal ? "Show Terminal" : "Resume in Terminal", systemImage: "terminal") {
            if session.isLiveTerminal { store.focus(session) } else { store.resume(session) }
        }
        Divider()
        Button(session.provider.canRename ? "Rename and Icon…" : "Icon…", systemImage: "pencil") { store.beginEdit(session) }
        Button("Move Up", systemImage: "arrow.up") { store.move(session, by: -1) }
            .disabled(!store.canMove(session, by: -1))
        Button("Move Down", systemImage: "arrow.down") { store.move(session, by: 1) }
            .disabled(!store.canMove(session, by: 1))
        Divider()
        Button("Compact Conversation", systemImage: "arrow.down.right.and.arrow.up.left") { store.compact(session) }
        Button(session.provider.clearStartsNewConversation ? "New Conversation…" : "Clear Conversation…", systemImage: "eraser") {
            store.confirmation = .init(kind: .clear, session: session)
        }
        if session.provider.hasClaudeCommands {
            Menu("Model") {
                ForEach(Choices.models, id: \.self) { alias in
                    Button(alias.capitalized) { store.setModel(alias, for: session) }
                }
            }
            Menu("Effort") {
                ForEach(Choices.efforts, id: \.self) { level in
                    Button(level) { store.setEffort(level, for: session) }
                }
            }
            if let url = session.remoteControlURL {
                Button("Open Remote Control Page", systemImage: "antenna.radiowaves.left.and.right") { NSWorkspace.shared.open(url) }
            } else {
                Button("Turn On Remote Control", systemImage: "antenna.radiowaves.left.and.right") {
                    store.send("/remote-control", to: session)
                }
            }
        } else if let picker = session.provider.terminalModelPicker {
            Button(picker.label, systemImage: "cpu") { store.chooseCodexModel(session) }
        }
        Divider()
        Button("Interrupt", systemImage: "pause.circle") { store.interrupt(session) }
            .disabled(session.state != .working)
        Button("Stop Agent…", systemImage: "xmark.circle", role: .destructive) {
            store.confirmation = .init(kind: .stop, session: session)
        }
    }
}
