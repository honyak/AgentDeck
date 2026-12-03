import SwiftUI

/// Saved conversations stay separate from the live terminal monitor.
struct HistoryView: View {
    @Environment(SessionStore.self) private var store
    @State private var query = ""
    @State private var provider: AgentProvider? = .claude
    @State private var scope = Scope.recent

    private enum Scope: String, CaseIterable {
        case recent = "Recent"
        case all = "All"
    }

    /// Every provider with a live section, plus any with saved chats.
    private var providers: [AgentProvider] {
        AgentProvider.allCases.filter { p in
            store.shownProviders.contains(p) || store.historySessions.contains { $0.provider == p }
        }
    }

    private var filtered: [AgentSession] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.historySessions.filter { session in
            (provider == nil || session.provider == provider)
                && (term.isEmpty || session.displayTitle.localizedCaseInsensitiveContains(term)
                    || session.shortCwd.localizedCaseInsensitiveContains(term))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.loadingHistory, store.historySessions.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading chat history…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                ContentUnavailableView {
                    Label(query.isEmpty ? "No saved chats" : "No matching chats", systemImage: query.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
                } description: {
                    Text(query.isEmpty
                         ? (scope == .recent ? "No conversations from the last 7 days. Choose All to browse older chats." : "Saved \(AgentProvider.spoken(providers, joinedBy: "and")) conversations will appear here.")
                         : "Try another title or folder, or change the provider filter.")
                } actions: {
                    if scope == .recent, query.isEmpty {
                        Button("Browse All History") { scope = .all }
                    }
                }
            } else {
                List {
                    ForEach(AgentProvider.allCases) { group in
                        let chats = filtered.filter { $0.provider == group }
                        if !chats.isEmpty {
                            Section {
                                ForEach(chats) { session in
                                    HistoryRow(session: session)
                                }
                            } header: {
                                HStack {
                                    Text(group.title).foregroundStyle(group.labelColor)
                                    Spacer()
                                    Text("\(chats.count)").monospacedDigit()
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Chat History")
        .task { store.refreshHistory(all: scope == .all) }
        .onChange(of: scope) { store.refreshHistory(all: scope == .all) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Chat History").font(.title2.weight(.semibold))
                    Text("Resume a \(AgentProvider.spoken(providers)) conversation in a new iTerm tab.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    store.refreshHistory(all: scope == .all)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(store.loadingHistory)
            }
            TextField("Search titles or folders", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search chat history by title or folder")
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    providerPill(nil)
                    ForEach(providers) { item in
                        providerPill(item)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Filter by provider")
                Picker("History scope", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Spacer(minLength: 0)
                if store.loadingHistory {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Refreshing history")
                }
            }
            HStack {
                Text(scope == .recent ? "Last 7 days · up to 500 chats per provider" : "All saved conversations")
                Spacer()
                Text("\(filtered.count) \(filtered.count == 1 ? "chat" : "chats")")
                    .monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
    }

    private func providerPill(_ item: AgentProvider?) -> some View {
        let selected = provider == item
        let accent = item?.color ?? Color.secondary
        return Button {
            provider = item
        } label: {
            Text(item?.title ?? "All")
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? (item?.labelColor ?? Color.primary) : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(selected ? accent.opacity(0.14) : Color.primary.opacity(0.04), in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? accent.opacity(0.65) : Color.primary.opacity(0.16), lineWidth: selected ? 1.25 : 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.map { "Show \($0.title) chat history" } ?? "Show history from every provider")
    }
}

private struct HistoryRow: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession

    private var live: AgentSession? {
        store.sessions.first { $0.id == session.id && $0.isLiveTerminal }
    }

    private var openingTerminal: Bool {
        live == nil && store.resumingSessions.contains(session.id)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(session.displayTitle).font(.headline).lineLimit(1)
                    if live != nil {
                        Text("Live terminal")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Label(session.shortCwd, systemImage: "folder")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text("Last activity")
                    Text(session.statusUpdatedAt.wholeSecond, style: .relative)
                    Text("ago")
                    if let model = session.info.model {
                        Text("·")
                        Text(Format.modelName(model))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
                .help(session.statusUpdatedAt.formatted(date: .abbreviated, time: .shortened))
            }
            Spacer(minLength: 4)
            Button {
                if let live { store.focus(live) } else { store.resume(session) }
            } label: {
                Label(live != nil ? "Show Terminal" : openingTerminal ? "Opening Terminal…" : "Resume", systemImage: "terminal")
            }
            .disabled(openingTerminal)
            .help(live != nil ? "Show this conversation's live terminal" : "Resume this conversation in a new iTerm tab")
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button(live != nil ? "Show Terminal" : openingTerminal ? "Opening Terminal…" : "Resume in Terminal", systemImage: "terminal") {
                if let live { store.focus(live) } else { store.resume(session) }
            }
            .disabled(openingTerminal)
            switch session.provider {
            case .codex:
                Button("Open in Codex", systemImage: "arrow.up.forward.app") { store.openInCodex(session) }
            case .claude, .lmStudio:
                EmptyView()
            }
        }
    }
}
