import SwiftUI
import AppKit

struct AgentDetailView: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession
    @State private var tab = CommandLine.arguments.contains("--environment") ? Tab.environment
        : CommandLine.arguments.contains("--subagents") ? Tab.subagents : Tab.activity

    private enum Tab: String, CaseIterable {
        case activity = "Activity"
        case subagents = "Subagents"
        case environment = "Environment"
    }

    /// The tabs this provider's chats have; with only Activity there is no picker.
    private var tabs: [Tab] {
        Tab.allCases.filter { tab in
            switch tab {
            case .activity: true
            case .subagents: session.provider.hasSubagents
            case .environment: session.provider.hasEnvironment
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            controls
            Divider()
            usagePanel
            Divider()
            if tabs.count > 1 {
                Picker("", selection: $tab) {
                    ForEach(tabs, id: \.self) { tab in
                        // The Subagents tab carries its own count, so nothing else needs to show it.
                        Text(tab == .subagents && !session.subagents.isEmpty
                             ? "Subagents · \(session.runningSubagents) of \(session.subagents.count) running"
                             : tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: tabs.count > 2 ? 520 : 360)
                .padding(.vertical, 7)
                Divider()
            }
            if tab == .environment, tabs.contains(.environment) {
                EnvironmentView(session: session)
            } else if tab == .subagents, tabs.contains(.subagents) {
                SubagentsView(session: session)
            } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ActivityTranscript(session: session)
                        if session.info.feed.isEmpty {
                            Text("No activity recorded yet.")
                                .foregroundStyle(.secondary)
                                .padding(.top, 20)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(16)
                }
                .onAppear { proxy.scrollTo("bottom") }
                .onChange(of: session.info.feed.last?.id) { proxy.scrollTo("bottom") }
                .onChange(of: session.id) { proxy.scrollTo("bottom") }
                // Privacy Mode changes the length of every message, so return to the newest one,
                // as this view does for any new activity. Rows are measured as they scroll into
                // view, so one scroll lands on an estimate; a few spaced ones settle it.
                .onChange(of: store.privacyMode) {
                    for delay in [0, 0.15, 0.4, 0.8] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo("bottom") }
                    }
                }
            }
            }
            if session.state == .needsYou {
                if session.provider.answersQuestions, let question = session.info.question {
                    Divider()
                    QuestionCard(session: session, question: question)
                } else if session.isLiveTerminal {
                    Divider()
                    TerminalPromptCard(session: session)
                }
            }
            if session.isLiveTerminal {
                Divider()
                ActivityComposer(session: session)
            }
        }
        .navigationTitle(session.displayTitle)
        .acceptsSessionDrops(for: session)
    }

    private var usagePanel: some View {
        ViewThatFits(in: .horizontal) {
            usageRow(showTools: true, showSparkline: true)
            usageRow(showTools: false, showSparkline: true)
            usageRow(showTools: false, showSparkline: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func usageRow(showTools: Bool, showSparkline: Bool) -> some View {
        let u = session.usage.combined
        return HStack(alignment: .center, spacing: 18) {
            ContextRing(session: session, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text("Context").font(.caption).foregroundStyle(.secondary)
                Text(contextSummary)
                    .font(.callout.weight(.medium).monospacedDigit())
            }
            .fixedSize()
            Divider().frame(height: 50)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 3) {
                GridRow {
                    usageCell("Output", u.output)
                    usageCell("Fresh input", u.input)
                    usageCell("Replies", u.messages)
                }
                GridRow {
                    usageCell("Cache read", u.cacheRead)
                    usageCell("Cache written", u.cacheWrite)
                    usageCell("From subagents", session.usage.subagents.total)
                }
            }
            if let cost = session.reported?.costUSD {
                Divider().frame(height: 50)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Cost at API prices").font(.caption2).foregroundStyle(.secondary)
                    Text(Format.money(cost)).font(.callout.weight(.medium).monospacedDigit())
                    if let hit = session.reported?.cacheHitRatio {
                        Text("Cache hits").font(.caption2).foregroundStyle(.secondary).padding(.top, 3)
                        Text("\(Int((hit * 100).rounded()))%").font(.callout.weight(.medium).monospacedDigit())
                    }
                }
                .fixedSize()
                .help("Claude Code's estimate at list prices. On a subscription this is not what you pay.")
            }
            if showSparkline {
                Divider().frame(height: 50)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Output/min, last hour · \(Format.tokens(session.usage.outputLastHour))")
                        .font(.caption).foregroundStyle(.secondary)
                    Sparkline(values: session.usage.perMinuteOutput)
                        .frame(width: 170, height: 40)
                }
                .fixedSize()
            }
            if showTools, !session.usage.tools.isEmpty {
                Divider().frame(height: 50)
                ToolBars(tools: session.usage.tools, limit: 4)
                    .frame(width: 290)
            }
            Spacer(minLength: 0)
        }
    }

    private var contextSummary: String {
        guard session.info.contextTokens != nil else { return "Unavailable" }
        guard session.contextWindow > 0 else { return "\(Format.tokens(session.info.contextTokens)) tokens" }
        return "\(Format.tokens(session.info.contextTokens)) of \(session.contextWindowIsExact ? "" : "~")\(Format.tokens(session.contextWindow))"
    }

    private func usageCell(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(Format.tokens(value)).font(.callout.weight(.medium).monospacedDigit())
        }
        .fixedSize()
        .help("\(value.formatted()) \(label.lowercased())")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                StatusDot(state: session.state)
                Text(session.displayTitle).font(.title2.weight(.semibold)).lineLimit(1)
                Button {
                    store.beginEdit(session)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(session.provider.canRename ? "Rename this chat or give it an icon" : "Give this chat an icon")
                ProviderBadge(provider: session.provider)
                Text(session.state.label)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(session.state.color.opacity(0.18), in: Capsule())
                    .foregroundStyle(session.state.color)
                RemoteControlBadge(session: session, compact: false)
                Spacer()
            }
            HStack(spacing: 14) {
                Label(session.shortCwd, systemImage: "folder")
                if let branch = session.info.gitBranch, branch != "HEAD" {
                    Label(branch, systemImage: "arrow.triangle.branch")
                }
                Label("\(Format.tokens(session.info.contextTokens)) context", systemImage: "gauge.with.dots.needle.33percent")
                if session.mayIdleCompact {
                    // The chat itself is not changing, so the clock has to drive this.
                    TimelineView(.periodic(from: .now, by: 20)) { timeline in
                        if let minutes = session.idleCompactMinutes(now: timeline.date) {
                            Label("likely to auto-compact in \(minutes)m", systemImage: "arrow.down.right.and.arrow.up.left")
                                .foregroundStyle(.orange)
                                .help("Claude Code usually compacts a chat this large after 55 minutes without a reply. Sending a message resets the clock.")
                        }
                    }
                }
                if let mode = session.info.permissionMode {
                    Label(mode, systemImage: "lock.shield")
                }
                Label {
                    Text(session.startedAt.wholeSecond, style: .relative)
                } icon: {
                    Image(systemName: "clock")
                }
                if session.isLiveTerminal {
                    Text("\(session.name) · pid \(String(session.pid))\(session.tty.map { " · " + $0.replacingOccurrences(of: "/dev/", with: "") } ?? "")")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if session.provider.hasClaudeCommands {
                    Menu {
                        ForEach(Choices.models, id: \.self) { alias in
                            Button(alias.capitalized) { store.setModel(alias, for: session) }
                        }
                    } label: {
                        Label("Model: \(Format.modelName(session.info.model))\(store.pendingModel[session.id].map { " → \($0.capitalized)" } ?? "")", systemImage: "cpu")
                    }
                    .help("Sends /model to this session")
                    Menu {
                        ForEach(Choices.efforts, id: \.self) { level in
                            Button(level) { store.setEffort(level, for: session) }
                        }
                    } label: {
                        Label("Effort: \(session.info.effort ?? "—")", systemImage: "dial.medium")
                    }
                    .help("Sends /effort to this session")
                } else if let picker = session.provider.terminalModelPicker {
                    Button {
                        store.chooseCodexModel(session)
                    } label: {
                        Label(picker.label, systemImage: "cpu")
                    }
                    .help(picker.help)
                    ModelBadge(model: session.info.model)
                    if let effort = session.info.effort {
                        Text("Effort: \(effort)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button {
                    store.compact(session)
                } label: {
                    Label("Compact", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .help("Sends /compact to free up context")
                Button {
                    store.confirmation = .init(kind: .clear, session: session)
                } label: {
                    Label(session.provider.clearStartsNewConversation ? "New Conversation" : "Clear", systemImage: "eraser")
                }
                .help(session.provider.clearStartsNewConversation
                      ? "Start a new \(session.provider.title) conversation; this one stays in history"
                      : "Sends /clear to start the conversation over")
                Spacer(minLength: 4)
                Button {
                    store.focus(session)
                } label: {
                    Label("Terminal", systemImage: "terminal")
                }
                Button {
                    store.interrupt(session)
                } label: {
                    Label("Interrupt", systemImage: "pause.circle")
                }
                .disabled(session.state != .working)
                .help("Sends Escape to stop the current turn")
                Button(role: .destructive) {
                    store.confirmation = .init(kind: .stop, session: session)
                } label: {
                    Label("Stop", systemImage: "xmark.circle")
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

}

/// The Activity tab's message box. A view of its own, so that typing redraws the box and not
/// the whole chat.
struct ActivityComposer: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession
    private var draft: String { store.drafts[session.id] ?? "" }

    private var draftBinding: Binding<String> {
        Binding(get: { store.drafts[session.id] ?? "" }, set: { store.drafts[session.id] = $0 })
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { store.attach(panel.urls.map(\.path), to: session.id) }
    }

    var body: some View {
        let canSend = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // One box: attach, the message, the microphone and send. The buttons stay on the last
        // line as the message grows.
        return HStack(alignment: .bottom, spacing: 10) {
            Button(action: chooseFiles) {
                Image(systemName: "paperclip")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Attach files or images. You can also drag them anywhere onto this agent.")
            .accessibilityLabel("Attach files")
            Group {
                // Privacy Mode hides what is being typed, and any file paths dropped in.
                if store.privacyMode {
                    SecureField("Message \(session.displayTitle)…", text: draftBinding)
                        .textFieldStyle(.plain)
                        .onSubmit(submit)
                } else {
                    MessageEditor(text: draftBinding, placeholder: "Message \(session.displayTitle)…",
                                  maxLines: 12, onSubmit: submit)
                }
            }
                .dictation(key: "activity-\(session.id)", text: draftBinding)
                .padding(.vertical, 2)
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSend)
            .help("Send (Return, or Command-Return)")
            .accessibilityLabel("Send")
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .padding(12)
    }

    private func submit() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        VoiceInput.shared.stop("activity-\(session.id)")
        store.send(text, to: session)
        if store.errorMessage == nil { store.drafts[session.id] = "" }
    }
}

/// The conversation in the app's own look. The same entries, in the same order and with
/// the same folding, as `DeckTranscript`, so one chat reads the same in both places.
struct ActivityTranscript: View {
    let session: AgentSession

    var body: some View {
        let newest = session.info.feed.last { $0.kind == .assistant }?.id
        let entries = ChatEntry.entries(session.info.feed)
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            switch entry {
            case .message(let item):
                FeedRow(item: item, latest: item.id == newest)
            case .steps(let steps):
                let failed = steps.contains(where: \.failed)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: failed ? "xmark.circle" : "wrench.and.screwdriver")
                        .foregroundStyle(failed ? Palette.red : .secondary)
                        .frame(width: 18)
                    ToolSteps(steps: steps, style: .plain,
                              live: index == entries.count - 1 && session.state == .working)
                    Spacer(minLength: 8)
                    if let time = steps.last?.time {
                        Text(time, style: .time).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        // What it is doing now, as at the foot of the Deck's conversation.
        if let doing = session.doingNow {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                HStack(spacing: 8) {
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(Color.accentColor).frame(width: 18)
                    Text("\(doing) · \(Format.elapsed(since: session.statusUpdatedAt, now: timeline.date))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct FeedRow: View {
    let item: FeedItem
    /// The newest reply is shown in full; older long ones fold.
    var latest = false

    var body: some View {
        if item.kind == .note {
            HStack(spacing: 8) {
                VStack { Divider() }
                Text(item.text).font(.caption).foregroundStyle(.secondary).fixedSize()
                VStack { Divider() }
            }
            .padding(.vertical, 2)
        } else {
            row
        }
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                switch item.kind {
                case .tool:
                    EmptyView()             // tool calls are drawn folded, as ToolSteps
                case .user:
                    Text(item.text)
                        .padding(8)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        .lineLimit(12)
                        .textSelection(.enabled)
                case .assistant, .note:
                    AgentReply(text: item.text, startsOpen: latest)
                }
            }
            Spacer(minLength: 8)
            if let time = item.time {
                Text(time, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var icon: String {
        switch item.kind {
        case .user: return "person.fill"
        case .assistant, .note: return "sparkle"
        case .tool: return "wrench.and.screwdriver"
        }
    }

    private var tint: Color {
        switch item.kind {
        case .user: return .accentColor
        case .assistant, .note: return .purple
        case .tool: return .secondary
        }
    }
}

/// A prompt AgentDeck cannot answer, most likely a permission request: it has to be answered in the terminal.
struct TerminalPromptCard: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            Text("Waiting on you in the terminal, most likely a permission prompt.")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Open Terminal") { store.focus(session) }
                .controlSize(.small)
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
    }
}

/// The question an agent is waiting on, with its options as buttons.
struct QuestionCard: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession
    let question: PendingQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(question.items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
                        if !item.header.isEmpty {
                            Text(item.header).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    Text(item.question).font(.callout.weight(.medium)).textSelection(.enabled)
                    ForEach(item.options) { option in
                        Button {
                            store.answer(option, for: session)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(option.id)").font(.callout.monospacedDigit().weight(.semibold))
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label).fontWeight(.medium)
                                    if !option.detail.isEmpty {
                                        Text(option.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!question.answerableHere)
                    }
                }
            }
            HStack {
                Text(question.answerableHere
                     ? "Click an option to answer. For your own wording, answer in the terminal."
                     : "This one has several parts or allows multiple picks, so answer it in the terminal.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Answer in Terminal") { store.focus(session) }
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
    }
}
