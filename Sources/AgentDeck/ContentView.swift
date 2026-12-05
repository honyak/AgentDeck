import SwiftUI

struct ContentView: View {
    @Environment(SessionStore.self) private var store
    @State private var showLaunch = CommandLine.arguments.contains("--new")

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            List(selection: $store.selection) {
                Label("Overview", systemImage: "square.grid.2x2")
                    .font(.headline)
                    .padding(.vertical, 4)
                    .tag(SessionStore.overview)
                Label("The Deck", systemImage: "sailboat")
                    .font(.headline)
                    .padding(.vertical, 4)
                    .tag(SessionStore.deck)
                Label("Chat History", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                    .padding(.vertical, 4)
                    .tag(SessionStore.history)
                Label("Usage", systemImage: "chart.bar.xaxis")
                    .font(.headline)
                    .padding(.vertical, 4)
                    .tag(SessionStore.usage)
                ForEach(store.shownProviders) { provider in
                    Section {
                        let sessions = store.sessions(for: provider)
                        ForEach(sessions) { session in
                            AgentRow(session: session, pendingModel: store.pendingModel[session.id])
                                .tag(session.id)
                                .acceptsSessionDrops(for: session, selectOnDrop: true)
                                .contextMenu { AgentActions(session: session) }
                        }
                        .onMove { store.move(fromOffsets: $0, toOffset: $1, provider: provider) }
                        if sessions.isEmpty {
                            Text("No live \(provider.title) terminals")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        }
                    } header: {
                        HStack {
                            Text("\(provider.title) terminals").foregroundStyle(provider.labelColor)
                            Spacer()
                            Text("\(store.sessions(for: provider).count)").monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 300, ideal: 350, max: 460)
            .safeAreaInset(edge: .bottom) { summaryBar }
        } detail: {
            if store.selection == SessionStore.deck {
                DeckView()
            } else if store.selection == SessionStore.history {
                HistoryView()
            } else if store.selection == SessionStore.usage {
                UsageHistoryView()
            } else if let session = store.selected {
                AgentDetailView(session: session)
            } else {
                DashboardView()
            }
        }
        .confirmationDialog(confirmTitle, isPresented: confirmBinding, presenting: store.confirmation) { request in
            switch request.kind {
            case .clear:
                Button(request.session.provider.clearStartsNewConversation ? "New Conversation" : "Clear Conversation", role: .destructive) { store.clear(request.session) }
            case .stop:
                Button("Stop Agent", role: .destructive) { store.stop(request.session) }
            }
        } message: { request in
            switch request.kind {
            case .clear:
                Text(clearMessage(request.session.provider))
            case .stop:
                Text("Ends this \(request.session.provider.title) process (pid \(String(request.session.pid))). The conversation is kept in Chat History and can be resumed later.")
            }
        }
        // The chat's title is the detail's own heading; the title bar shows plan usage instead.
        .modifier(HideToolbarTitle())
        .toolbar {
            ToolbarItem(placement: .principal) {
                let meters = UsageStrip.meters(from: store)
                if !meters.isEmpty {
                    UsageStrip(meters: meters)
                }
            }
            ToolbarItem {
                Menu {
                    Button("Compact Idle Claude Agents") { store.compactIdle() }
                    Menu("Set Model for All Claude Agents") {
                        ForEach(Choices.models, id: \.self) { alias in
                            Button(alias.capitalized) { store.setModelForAll(alias) }
                        }
                    }
                    Menu("Set Effort for All Claude Agents") {
                        ForEach(Choices.efforts, id: \.self) { level in
                            Button(level) { store.setEffortForAll(level) }
                        }
                    }
                } label: {
                    Label("Claude Actions", systemImage: "square.stack.3d.up")
                }
                .help("Claude terminal commands. Message any agent from its conversation view.")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showLaunch = true
                } label: {
                    Label("New Agents", systemImage: "plus")
                }
                .keyboardShortcut("n")
                .help(store.lmStudio.installed ? "Launch one or more Claude or LM Studio agents" : "Launch one or more Claude agents")
            }
        }
        .sheet(isPresented: $showLaunch) {
            LaunchSheet()
        }
        .sheet(item: $store.editRequest) { request in
            EditAgentSheet(request: request)
        }
    }

    private var confirmTitle: String {
        guard let request = store.confirmation else { return "" }
        if request.kind == .clear, request.session.provider.clearStartsNewConversation {
            return "Start a new \(request.session.provider.title) conversation?"
        }
        return (request.kind == .clear ? "Clear " : "Stop ") + request.session.displayTitle + "?"
    }

    private func clearMessage(_ provider: AgentProvider) -> String {
        switch provider {
        case .claude:
            "Sends /clear. The agent forgets this conversation and starts fresh; the old one stays available through claude --resume."
        case .codex, .lmStudio:
            "Starts a new \(provider.title) conversation in this terminal. The current conversation stays in Chat History and can be resumed later."
        }
    }

    private var confirmBinding: Binding<Bool> {
        Binding(get: { store.confirmation != nil }, set: { if !$0 { store.confirmation = nil } })
    }

    private var summaryBar: some View {
        @Bindable var store = store
        return VStack(spacing: 0) {
            if let error = store.errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        store.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(.orange.opacity(0.12))
            }
            Divider()
            VStack(spacing: 4) {
                // One quiet line: counts (the build is in its tooltip), notifications, Privacy Mode.
                HStack(spacing: 10) {
                    Text("\(store.workingCount) working · \(store.sessions.count) terminals")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(BuildInfo.full + (BuildInfo.isUnreleased ? "\nNot a clean build of main." : ""))
                    // Anything but a clean build of main is still called out, as a dot.
                    if BuildInfo.isUnreleased {
                        Circle().fill(Palette.orange).frame(width: 5, height: 5)
                            .help(BuildInfo.full + "\nNot a clean build of main.")
                            .accessibilityLabel("Not a clean build of main")
                    }
                    Spacer()
                    Button {
                        store.notifyWhenDone.toggle()
                    } label: {
                        Image(systemName: store.notifyWhenDone ? "bell" : "bell.slash")
                            .foregroundStyle(.tertiary)
                            .frame(minWidth: 22, minHeight: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .help(store.notifyWhenDone ? "Notifying when an agent finishes. Click to stop."
                                               : "Not notifying when an agent finishes. Click to notify.")
                    .accessibilityLabel("Notify when done")
                    .accessibilityValue(store.notifyWhenDone ? "On" : "Off")
                    .accessibilityAddTraits(.isToggle)
                    // While it is on it says so, since every title and message on screen is hidden.
                    Button {
                        store.privacyMode.toggle()
                    } label: {
                        if store.privacyMode {
                            Label("Privacy on", systemImage: "eye.slash.fill").foregroundStyle(Palette.orange)
                        } else {
                            Image(systemName: "eye.slash").foregroundStyle(.tertiary)
                                .frame(minWidth: 22, minHeight: 16)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .help(store.privacyMode ? "Privacy Mode is on: titles, messages and folders are hidden. Click to show them."
                                            : "Privacy Mode: hide chat titles, messages and folders")
                    .accessibilityLabel("Privacy Mode")
                    .accessibilityValue(store.privacyMode ? "On" : "Off")
                    .accessibilityAddTraits(.isToggle)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(.bar)
    }
}

struct StatusDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `.inactive` while another app is in front. In the sidebar's list each frame of the pulse
    /// lays out the whole window, which cost about 15% of a core, so it pulses only while
    /// AgentDeck is the app in use.
    @Environment(\.controlActiveState) private var activeState
    let state: AgentState

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 9))
            .foregroundStyle(state.color)
            .symbolEffect(.pulse, isActive: !reduceMotion && activeState != .inactive && state == .working)
            .accessibilityHidden(true)
    }
}

struct ModelBadge: View {
    let model: String?
    var pending: String?

    var body: some View {
        HStack(spacing: 3) {
            Text(Format.modelName(model))
            if let pending {
                Image(systemName: "arrow.right")
                Text(pending.capitalized)
            }
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Format.modelColor(pending ?? model).opacity(0.18), in: Capsule())
        .foregroundStyle(Format.modelColor(pending ?? model))
    }
}

struct AgentRow: View {
    let session: AgentSession
    let pendingModel: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StatusDot(state: session.state)
                Text(session.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                RemoteControlBadge(session: session, compact: true)
                ModelBadge(model: session.info.model, pending: pendingModel)
            }
            HStack(spacing: 4) {
                Text(session.state.label)
                    .foregroundStyle(session.state.color)
                Text("·")
                Text(session.statusUpdatedAt.wholeSecond, style: .relative)
                Text("·")
                Text(session.shortCwd).lineLimit(1).truncationMode(.head)
                if session.runningSubagents > 0 {
                    Spacer(minLength: 4)
                    Label("\(session.runningSubagents)", systemImage: "arrow.triangle.branch")
                        .help("\(session.runningSubagents) subagents running")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let activity = session.info.currentActivity {
                Text(activity)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
            if session.info.contextTokens != nil, session.contextWindow > 0 {
                HStack(spacing: 6) {
                    ContextBar(fraction: session.contextFraction)
                    Text("\(session.contextPercent) context")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else if session.info.contextTokens != nil {
                Text("\(Format.tokens(session.info.contextTokens)) context tokens")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Leaves the window's title (Window menu, Mission Control) but not drawn in the title bar,
/// where the usage strip goes. macOS 14 keeps drawing it.
private struct HideToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}
