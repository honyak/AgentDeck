import SwiftUI
import Charts

/// The at-a-glance view: fleet state, token usage and one card per agent.
struct DashboardView: View {
    @Environment(SessionStore.self) private var store
    @State private var hoveredMinute: Date?

    private struct MinutePoint: Identifiable {
        let id: Int
        let date: Date
        let tokens: Int
    }

    private var sessions: [AgentSession] { store.sessions }
    private var totals: TokenUsage { sessions.map(\.usage.combined).reduce(TokenUsage(), +) }
    private var outputLastHour: Int { sessions.map(\.usage.outputLastHour).reduce(0, +) }

    private var minutePoints: [MinutePoint] {
        let nowMinute = Int(Date().timeIntervalSince1970 / 60)
        return (0..<60).map { i in
            MinutePoint(id: i, date: Date(timeIntervalSince1970: Double(nowMinute - 59 + i) * 60),
                        tokens: sessions.map { $0.usage.perMinuteOutput[i] }.reduce(0, +))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PlanUsageCard()
                CodexPlanUsageCard()
                if store.shownProviders.contains(.lmStudio) { LMStudioCard() }
                tiles
                activityChart
                if sessions.count > 1 { outputByAgent }
                ForEach(store.shownProviders) { provider in
                    let chats = store.sessions(for: provider)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(provider.title).font(.headline)
                            Text("\(chats.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Live terminal sessions")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if chats.isEmpty {
                            Text("No live \(provider.title) terminals. Resume a saved conversation from Chat History.")
                                .font(.callout).foregroundStyle(.secondary)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                                ForEach(chats) { AgentCard(session: $0) }
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .navigationTitle("Overview")
        .overlay {
            if sessions.isEmpty {
                ContentUnavailableView {
                    Label("No active terminals", systemImage: "terminal")
                } description: {
                    Text("Open a \(AgentProvider.spoken(store.shownProviders)) terminal session, or resume a saved conversation.")
                } actions: {
                    Button("Browse Chat History") { store.selection = SessionStore.history }
                }
            }
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12, alignment: .top)], spacing: 12) {
            StatTile(title: "Live terminals, all providers", value: "\(sessions.count)",
                     caption: store.providerCounts) {
                StateStrip(sessions: sessions)
            }
            StatTile(title: "Observed output, last 60 min", value: Format.tokens(outputLastHour),
                     caption: "All providers combined")
            .help("All providers combined. Codex activity may be partial for older history.")
            StatTile(title: "Output, session totals", value: Format.tokens(totals.output),
                     caption: "\(totals.messages) replies · \(Format.tokens(totals.input)) fresh input")
            StatTile(title: "Cache, session totals", value: Format.tokens(totals.cacheRead),
                     caption: "read · \(Format.tokens(totals.cacheWrite)) written")
            if store.sessions(for: .claude).contains(where: { $0.reported?.costUSD != nil }) {
                StatTile(title: "Claude cost at API prices", value: Format.money(store.sessions(for: .claude).compactMap { $0.reported?.costUSD }.reduce(0, +)),
                         caption: "Claude sessions at off-plan prices")
            }
            StatTile(title: "Subagents running", value: "\(sessions.map(\.runningSubagents).reduce(0, +))",
                     caption: "\(Format.tokens(sessions.map(\.usage.subagents.output).reduce(0, +))) output from subagents")
        }
    }

    private var activityChart: some View {
        let points = minutePoints
        let hovered = hoveredMinute.flatMap { h in points.last { $0.date <= h } }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Observed output per minute, all providers").font(.headline)
                Spacer()
                if let hovered {
                    Text("\(hovered.date, style: .time) · \(hovered.tokens.formatted()) tokens")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("last 60 minutes").font(.callout).foregroundStyle(.secondary)
                }
            }
            Chart(points) { p in
                BarMark(x: .value("Time", p.date, unit: .minute), y: .value("Output tokens", p.tokens), width: .ratio(0.7))
                    .foregroundStyle(Palette.blue)
                    .cornerRadius(2)
                    .opacity(hovered == nil || hovered?.id == p.id ? 1 : 0.45)
            }
            .chartXSelection(value: $hoveredMinute)
            .chartXAxis {
                AxisMarks(values: .stride(by: .minute, count: 10)) { _ in
                    AxisGridLine().foregroundStyle(Palette.track)
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.track)
                    AxisValueLabel {
                        if let n = value.as(Int.self) { Text(Format.tokens(n)) }
                    }
                }
            }
            .frame(height: 150)
            Text("Codex activity may be partial for older history.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var outputByAgent: some View {
        let ranked = Array(sessions.sorted { $0.usage.combined.output > $1.usage.combined.output }.prefix(10))
        let maxOutput = max(ranked.first?.usage.combined.output ?? 1, 1)
        return VStack(alignment: .leading, spacing: 8) {
            Text(sessions.count > 10 ? "Top 10 chats by output tokens" : "Output tokens by chat, session totals").font(.headline)
            ForEach(ranked) { s in
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        ProviderBadge(provider: s.provider)
                        Text(s.displayTitle).lineLimit(1)
                    }
                    .frame(width: 240, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Palette.blue)
                            .frame(width: max(3, geo.size.width * CGFloat(s.usage.combined.output) / CGFloat(maxOutput)))
                    }
                    .frame(height: 10)
                    Text(Format.tokens(s.usage.combined.output))
                        .monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }
                .font(.callout)
                .help("\(s.usage.combined.output.formatted()) output tokens over \(s.usage.combined.messages) replies")
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct AgentCard: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StatusDot(state: session.state)
                Text(session.displayTitle).font(.headline).lineLimit(1)
                Spacer(minLength: 4)
                RemoteControlBadge(session: session, compact: false)
                ModelBadge(model: session.info.model, pending: store.pendingModel[session.id])
                Menu {
                    AgentActions(session: session)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            HStack(spacing: 12) {
                ContextRing(session: session)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(session.state.label).foregroundStyle(session.state.color)
                        Text("·")
                        Text(session.statusUpdatedAt.wholeSecond, style: .relative)
                    }
                    if session.info.contextTokens != nil, session.contextWindow > 0 {
                        Text("\(Format.tokens(session.info.contextTokens)) of \(session.contextWindowIsExact ? "" : "~")\(Format.tokens(session.contextWindow)) context")
                    } else if session.info.contextTokens != nil {
                        Text("\(Format.tokens(session.info.contextTokens)) context tokens")
                    } else {
                        Text("Context unavailable")
                    }
                    Text("\(Format.tokens(session.usage.combined.output)) out · \(session.usage.combined.messages) replies")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Sparkline(values: session.usage.perMinuteOutput)
                    .frame(width: 96, height: 40)
            }
            Text(session.info.currentActivity ?? "No activity yet")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
            HStack(spacing: 6) {
                switch session.provider {
                case .claude:
                    Button("Compact") { store.compact(session) }
                    Button("Clear") { store.confirmation = .init(kind: .clear, session: session) }
                case .codex, .lmStudio:
                    EmptyView()
                }
                Button("Terminal") { store.focus(session) }
                Spacer()
                Button("Activity") { store.selection = session.id }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .acceptsSessionDrops(for: session, selectOnDrop: true)
        .contextMenu { AgentActions(session: session) }
    }
}

/// Your plan limits at the top of the Overview: 5-hour, weekly, and any model cap (Fable).
struct PlanUsageCard: View {
    @Environment(SessionStore.self) private var store

    private struct Meter: Identifiable {
        let id: String
        let title: String
        let percent: Double
        let resetsAt: Date?
    }

    /// Anthropic's own numbers when available; otherwise what Claude Code reports locally.
    private var meters: [Meter] {
        if let report = store.planLimits, !report.limits.isEmpty {
            return report.limits.map { Meter(id: $0.id, title: $0.title, percent: $0.percent, resetsAt: $0.resetsAt) }
        }
        guard let plan = store.planUsage else { return [] }
        return [plan.fiveHour.map { Meter(id: "5h", title: "5-hour limit", percent: $0.usedPercent, resetsAt: $0.resetsAt) },
                plan.sevenDay.map { Meter(id: "7d", title: "Weekly, all models", percent: $0.usedPercent, resetsAt: $0.resetsAt) }]
            .compactMap { $0 }
    }

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Claude plan usage").font(.headline)
                Spacer()
                if let report = store.planLimits {
                    Text("updated \(report.fetched.wholeSecond, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                } else if let plan = store.planUsage {
                    Text("updated \(plan.updated.wholeSecond, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    store.refreshPlanLimits(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Refresh now")
                .disabled(!store.fetchPlanLimits)
                Toggle("Model caps from Anthropic", isOn: $store.fetchPlanLimits)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Reads your Claude Code login from the keychain and asks Anthropic for your limits every five minutes. Free; it does not use plan allowance. Needed for the Fable cap.")
            }
            if !meters.isEmpty {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(meters) { meter($0) }
                }
                if let rows = store.planLimits?.breakdown, !rows.isEmpty {
                    Text("Weekly limit used by: " + rows.map { "\($0.name) \(Int($0.percentOfLimit.rounded()))%" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                switch store.hookState {
                case .installed:
                    Text("Waiting for numbers. They appear after the next reply in any Claude session.")
                        .font(.callout).foregroundStyle(.secondary)
                case .otherStatusLine:
                    Text("You already have a custom status line in settings.json, so AgentDeck did not replace it.")
                        .font(.callout).foregroundStyle(.secondary)
                case .notInstalled:
                    Text("Turn on \"Model caps from Anthropic\" above, or install the local status line script, which adds one statusLine entry to ~/.claude/settings.json and makes no network calls.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Install Status Line Script") { store.installUsageHook() }
                }
            }
            if let error = store.planLimitsError {
                Label(error + (store.planUsage != nil ? " Showing Claude Code's local numbers, without model caps." : ""),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func meter(_ m: Meter) -> some View {
        let fraction = min(1, max(0, m.percent / 100))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let model = Format.modelCapColor(m.title) {
                    Circle().fill(model).frame(width: 7, height: 7)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                }
                Text(m.title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(m.percent.rounded()))%").font(.title2.weight(.semibold).monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(PlanUsage.color(m.percent))
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 8)
            if let reset = m.resetsAt {
                Text("resets in \(Format.countdown(to: reset)) · \(reset.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Codex quota belongs to its own plan, independently of Claude's limits.
struct CodexPlanUsageCard: View {
    @Environment(SessionStore.self) private var store

    private var windows: [(title: String, window: LimitWindow)] {
        guard let usage = store.codexPlanUsage else { return [] }
        var result: [(String, LimitWindow)] = []
        if let window = usage.fiveHour { result.append(("5-hour limit", window)) }
        if let window = usage.sevenDay { result.append(("Weekly limit", window)) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Codex plan usage").font(.headline)
                Spacer()
                if let usage = store.codexPlanUsage {
                    Text("updated \(usage.updated.wholeSecond, style: .relative) ago")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if windows.isEmpty {
                Text("No current Codex plan limits available. Chat activity and token totals are shown below.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(windows, id: \.title) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.title).font(.callout).foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(item.window.usedPercent.rounded()))%")
                                    .font(.title2.weight(.semibold).monospacedDigit())
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Palette.track)
                                    Capsule().fill(PlanUsage.color(item.window.usedPercent))
                                        .frame(width: max(4, geo.size.width * min(1, max(0, item.window.usedPercent / 100))))
                                }
                            }
                            .frame(height: 8)
                            Text("resets in \(Format.countdown(to: item.window.resetsAt))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// LM Studio's local server, which LM Studio chats need: its state, what is loaded, and start or stop.
struct LMStudioCard: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        let status = store.lmStudio
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("LM Studio").font(.headline)
                Spacer()
                if store.lmStudioBusy {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Working")
                }
                Button {
                    store.refreshLMStudio(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Check again now")
                if status.installed {
                    if status.serverRunning {
                        Button("Stop Server") { store.stopLMStudioServer() }
                            .help("Stops LM Studio's local server. The app and any loaded model stay as they are.")
                    } else {
                        Button("Start") { store.startLMStudio() }
                            .help(status.appRunning ? "Starts LM Studio's local server" : "Opens LM Studio and starts its local server")
                    }
                }
            }
            .controlSize(.small)
            .disabled(store.lmStudioBusy)
            HStack(spacing: 6) {
                Circle()
                    .fill(status.serverRunning ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(status.summary)
            }
            .font(.callout)
            if status.appRunning || status.serverRunning {
                if status.loadedModels.isEmpty {
                    Text("No model loaded. opencode loads one on first use.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        Text("Loaded").font(.caption).foregroundStyle(.secondary)
                        ForEach(status.loadedModels, id: \.self) { ModelBadge(model: $0).help($0) }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
