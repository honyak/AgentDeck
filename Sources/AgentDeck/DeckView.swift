import SwiftUI
import AppKit

/// Keep stations readable and on screen as the recent-chat list grows.
enum DeckCrew {
    static func sessions(_ sessions: [AgentSession], selected: String? = nil, size: CGSize) -> [AgentSession] {
        guard !sessions.isEmpty else { return [] }
        var capacity = min(16, sessions.count)
        while capacity > 1 {
            let layout = DeckLayout(size: size, ids: Array(sessions.prefix(capacity)).map(\.id))
            if CGFloat(layout.hullBottom + 8) * layout.scale <= size.height,
               CGFloat(layout.hullR + DeckLayout.bowLen + 6) * layout.scale <= size.width { break }
            capacity -= 1
        }
        func priority(_ session: AgentSession) -> Int {
            switch session.state {
            case .needsYou: return 0
            case .working: return 1
            default: return 2
            }
        }
        let ranked = sessions.enumerated().sorted { a, b in
            let pa = priority(a.element), pb = priority(b.element)
            if pa != pb { return pa < pb }
            if a.element.statusUpdatedAt != b.element.statusUpdatedAt {
                return a.element.statusUpdatedAt > b.element.statusUpdatedAt
            }
            return a.offset < b.offset
        }.map(\.element)
        var chosen = Array(ranked.prefix(capacity)).map(\.id)
        if let selected, sessions.contains(where: { $0.id == selected }), !chosen.contains(selected) {
            chosen[chosen.count - 1] = selected
        }
        let ids = Set(chosen)
        // Preserve the user's desk order inside the active/recent selection.
        return sessions.filter { ids.contains($0.id) }
    }

    /// Everyone waiting on you, in the order the bell calls them: those who need you, longest
    /// wait first, then finished turns you have not opened.
    static func waiting(_ sessions: [AgentSession], unread: Set<String>) -> [AgentSession] {
        sessions.filter { $0.state == .needsYou }.sorted { $0.statusUpdatedAt < $1.statusUpdatedAt }
            + sessions.filter { $0.state != .needsYou && unread.contains($0.id) }
    }

    /// Who the bell calls next. Opening an unread reply takes it off the list, so "next" is
    /// judged against the list as it stood at the last ring: whoever came after the last one
    /// called and is still waiting, or else back to the top.
    static func nextWaiting(_ current: [String], previous: [String], last: String?) -> String? {
        if let last, let at = previous.firstIndex(of: last),
           let next = previous[(at + 1)...].first(where: { current.contains($0) }) {
            return next
        }
        return current.first { $0 != last } ?? current.first
    }

    /// How many of each provider are aboard, for the top bar. Claude and Codex always show;
    /// LM Studio only once one of its sessions is aboard.
    static func providerCounts(_ sessions: [AgentSession]) -> String {
        AgentProvider.allCases.compactMap { provider in
            let count = sessions.filter { $0.provider == provider }.count
            switch provider {
            case .claude, .codex: return "\(count) \(provider.title.uppercased())"
            case .lmStudio: return count > 0 ? "\(count) LM STUDIO" : nil
            }
        }.joined(separator: " · ")
    }

    /// Whoever has been waiting on you longest; the ship's cat keeps them company.
    static func longestWaiting(_ sessions: [AgentSession]) -> String? {
        sessions.filter { $0.state == .needsYou }.min { $0.statusUpdatedAt < $1.statusUpdatedAt }?.id
    }
}

/// The Deck: your agents as the crew of a small pixel ship. Working hands sit at their
/// desks and the ship makes way; idle ones stroll or doze; anyone who needs you waves.
struct DeckView: View {
    @Environment(SessionStore.self) private var store
    @AppStorage("deckPalette") private var paletteId = "classic"
    @State private var selected: String?
    @State private var hovered: String?
    @State private var helmOpen = false
    @State private var helmHovered = false
    @State private var lifted: (id: String, at: CGPoint)?
    @State private var meowUntil = Date.distantPast
    @State private var motion = DeckMotion()
    @State private var legendOpen = false
    @State private var rungAt = Date.distantPast
    @State private var splashAt = Date.distantPast
    @State private var ripples: [DeckRipple] = []
    /// Who the bell called last, and the waiting list as it stood then.
    @State private var lastRung: String?
    @State private var rungOrder: [String] = []
    /// Set on the bridge. Weather off keeps the sea fair whatever the limits say.
    @AppStorage("deckWeather") private var weather = true
    @AppStorage("deckActivityLine") private var activityLine = true
    @AppStorage("deckSound") private var sound = true
    @AppStorage("deckMotion") private var motionSetting = "full"
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.controlActiveState) private var activeState

    /// Use Midnight whenever the Mac is in Dark Mode, whatever colours are chosen for the day.
    @AppStorage("deckDarkWithSystem") private var darkWithSystem = false
    @Environment(\.colorScheme) private var systemScheme
    private var palette: DeckPalette {
        DeckPalette.showing(chosen: paletteId, followSystem: darkWithSystem, systemDark: systemScheme == .dark)
    }
    /// The system's Reduce Motion, or "Still" chosen on the bridge.
    private var reduceMotion: Bool { systemReduceMotion || motionSetting == "still" }
    private var selectedSession: AgentSession? { store.sessions.first { $0.id == selected } }
    private var hoveredSession: AgentSession? { store.sessions.first { $0.id == hovered } }

    var body: some View {
        let pal = palette
        VStack(spacing: 0) {
            hud(pal)
            GeometryReader { geo in
                // The chat sits beside the ship when there is room, below it when there is not.
                let beside = geo.size.width >= 760
                let panelOpen = selectedSession != nil || helmOpen
                if beside {
                    HStack(spacing: 0) {
                        sea(pal)
                        if panelOpen { panel(pal).frame(width: min(460, max(340, geo.size.width * 0.42))) }
                    }
                } else {
                    VStack(spacing: 0) {
                        sea(pal)
                        if panelOpen { panel(pal).frame(height: min(420, max(260, geo.size.height * 0.5))) }
                    }
                }
            }
            if selectedSession == nil, !helmOpen {
                Text("Click a crew member to talk  ·  Wheel: the bridge  ·  Bell: who needs you  ·  Drag to reorder  ·  Drop files to attach  ·  KEY explains the deck")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(pal[2])
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .background(pal[0])
            }
        }
        .background(pal.sea)
        .navigationTitle("The Deck")
        // `--deck-talk` opens with the first crew member's chat showing; used when checking layouts.
        .onChange(of: selected, initial: true) {
            store.deckViewing = selected
            if let selected { store.unread.remove(selected) }
        }
        .onDisappear { store.deckViewing = nil }
        .onChange(of: store.sessions.first?.id, initial: true) {
            if selected == nil, CommandLine.arguments.contains("--deck-talk") { selected = store.sessions.first?.id }
        }
    }

    @ViewBuilder
    private func panel(_ pal: DeckPalette) -> some View {
        if let session = selectedSession {
            DeckChat(session: session, pal: pal.ui, close: { selected = nil }, cycle: cycle)
        } else {
            DeckBridge(pal: pal.ui, close: { helmOpen = false }) { id in
                helmOpen = false
                selected = id
            }
        }
    }

    private func sea(_ pal: DeckPalette) -> some View {
        GeometryReader { geo in
            let seaSize = CGSize(width: geo.size.width, height: max(1, geo.size.height - 28))
            let crew = DeckCrew.sessions(store.sessions, selected: selected, size: seaSize)
            let layout = DeckLayout(size: seaSize, ids: crew.map(\.id))
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Showing \(crew.count) of \(store.sessions.count) terminals")
                    Text("· Active + recent").foregroundStyle(pal[2])
                    Spacer(minLength: 4)
                    Button("All terminals") { selected = nil; helmOpen = true }
                        .buttonStyle(.plain)
                        .help("Browse every live terminal")
                }
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(pal[3])
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(pal[0])
                // Every display frame while there is fast motion to show and AgentDeck is in front;
                // half that at anchor in fair weather, or beside another app. With Reduce Motion
                // on nothing travels, and the scene only keeps up with what the crew are doing.
                let lively = store.workingCount > 0 || storm > 0
                let calm = activeState == .inactive || !lively || motionSetting == "calm"
                TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : calm ? 1.0 / 30 : 1.0 / 60)) { timeline in
                    DeckCanvas(sessions: crew, layout: layout, palette: pal, date: timeline.date,
                               motion: motion, selected: selected, hovered: hovered, lifted: lifted,
                               storm: storm, meow: timeline.date < meowUntil, helmHovered: helmHovered || helmOpen,
                               pace: pace, rations: shownMeters.map(\.percent), unread: store.unread, still: reduceMotion,
                               activityLine: activityLine, rungAt: rungAt, splashAt: splashAt, ripples: ripples)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        hovered = layout.cell(at: point)
                        helmHovered = layout.hitsHelm(point)
                    case .ended:
                        hovered = nil
                        helmHovered = false
                    }
                }
                .gesture(DragGesture(minimumDistance: 8)
                    .onChanged { drag in
                        if lifted == nil {
                            guard let id = layout.cell(at: drag.startLocation) else { return }
                            lifted = (id, drag.location)
                        } else {
                            lifted?.at = drag.location
                        }
                        hovered = layout.cell(at: drag.location)
                    }
                    .onEnded { drag in
                        if let id = lifted?.id, let target = layout.cell(at: drag.location), target != id {
                            store.place(id, at: target)
                        }
                        lifted = nil
                    })
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in click(tap.location, layout, crew) })
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                    if let id = layout.cell(at: tap.location), let session = store.sessions.first(where: { $0.id == id }) {
                        store.focus(session)
                    }
                })
                .contextMenu {
                    if let session = hoveredSession { AgentActions(session: session) }
                }
                .onDrop(of: DropSupport.types, delegate: DeckDropDelegate(layout: layout, store: store, hovered: $hovered, selected: $selected))
            }
        }
    }

    private func click(_ point: CGPoint, _ layout: DeckLayout, _ crew: [AgentSession]) {
        if layout.hitsCat(point, t: reduceMotion ? 0 : Date().timeIntervalSinceReferenceDate, keeping: DeckCrew.longestWaiting(crew)) {
            meowUntil = Date().addingTimeInterval(2.5)
            return
        }
        if layout.hitsHelm(point) {
            selected = nil
            helmOpen.toggle()
            return
        }
        if layout.hitsBell(point) {
            ringBell()
            return
        }
        if layout.hitsWhale(point, t: Date().timeIntervalSinceReferenceDate), !reduceMotion {
            splashAt = Date()
            return
        }
        // A touch on open water leaves a ring. (It also puts the chat away, below.)
        if layout.isWater(point), layout.cell(at: point) == nil {
            let now = Date()
            ripples = ripples.filter { now.timeIntervalSince($0.began) < DeckRipple.life } + [DeckRipple(at: point, began: now)]
        }
        // Clicking open water puts the chat away.
        selected = layout.cell(at: point)
        helmOpen = false
    }

    /// The bell calls up whoever is waiting: first those who need you, longest wait first, then
    /// replies you have not opened. Rung again, it moves on to the next.
    private func ringBell() {
        rungAt = Date()
        if sound { NSSound(named: "Glass")?.play() }
        let waiting = DeckCrew.waiting(store.sessions, unread: store.unread).map(\.id)
        guard let next = DeckCrew.nextWaiting(waiting, previous: rungOrder, last: lastRung) else {
            lastRung = nil
            return
        }
        rungOrder = waiting
        lastRung = next
        helmOpen = false
        selected = next
    }

    private func cycle(_ step: Int) {
        let ids = store.sessions.map(\.id)
        guard !ids.isEmpty else { return }
        let i = selected.flatMap { ids.firstIndex(of: $0) } ?? 0
        selected = ids[(i + step + ids.count) % ids.count]
    }

    /// Output tokens across every chat in the last full minute; the current one is still filling.
    private var pace: Int {
        store.sessions.reduce(0) { $0 + ($1.usage.perMinuteOutput.suffix(2).first ?? 0) }
    }

    /// How close the nearest plan limit is: fair below 80% used, a full storm at 100%.
    private var storm: Double {
        guard weather else { return 0 }
        let worst = shownMeters.map(\.percent).max() ?? 0
        return min(1, max(0, (worst - 80) / 20))
    }

    private func hud(_ pal: DeckPalette) -> some View {
        let working = store.workingCount
        let needy = store.sessions.filter { $0.state == .needsYou }.count
        let providers = DeckCrew.providerCounts(store.sessions)
        let status = store.sessions.isEmpty ? "IN PORT"
            : working > 0 ? "UNDER WAY · \(working)/\(store.sessions.count) AT WORK · \(Format.tokens(pace).uppercased()) TOK/MIN"
            : "AT ANCHOR · NO ACTIVE TURNS"
        return HStack(spacing: 14) {
            Text("S.S. AGENTDECK").font(.system(size: 12, weight: .heavy, design: .monospaced)).foregroundStyle(pal[3])
            Text(status).foregroundStyle(pal[2])
                .help(providers)
            Text(providers).foregroundStyle(pal[2])
            if needy > 0 {
                Text("! \(needy) NEED\(needy == 1 ? "S" : "") YOU")
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .foregroundStyle(pal[0]).background(pal[3])
            }
            if storm > 0 {
                Text("STORM: LIMIT NEARLY SPENT").foregroundStyle(pal[3])
                    .help("It rains on The Deck once a plan limit passes 80% used.")
            }
            Spacer(minLength: 8)
            ForEach(shownMeters, id: \.title) { meter in
                HStack(spacing: 5) {
                    Text(meter.title).foregroundStyle(pal[2])
                    HStack(spacing: 1) {
                        ForEach(0..<10, id: \.self) { i in
                            Rectangle().fill(Double(i) * 10 < meter.percent ? pal[3] : pal[1]).frame(width: 4, height: 9)
                        }
                    }
                    Text("\(Int(meter.percent))%").foregroundStyle(pal[3])
                }
            }
            Button("KEY") { legendOpen.toggle() }
                .buttonStyle(.plain)
                .foregroundStyle(pal[3])
                .help("What everything on deck means")
                .popover(isPresented: $legendOpen, arrowEdge: .bottom) { DeckLegend(pal: pal.ui) }
            Menu {
                ForEach(DeckPalette.all) { option in
                    Button(option.name + (option.id == paletteId ? "  ✓" : "")) { paletteId = option.id }
                }
            } label: {
                Image(systemName: "paintpalette")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Screen colours")
        }
        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(pal[0])
    }

    /// There is room for three bars and three casks. With more limits than that, the three
    /// nearest to spent are shown, so the rain always has a bar and a cask to explain it.
    private var shownMeters: [(title: String, percent: Double)] {
        let all = meters
        guard all.count > 3 else { return all }
        let keep = Set(all.enumerated().sorted { $0.element.percent > $1.element.percent }.prefix(3).map(\.offset))
        return all.enumerated().filter { keep.contains($0.offset) }.map(\.element)
    }

    private var meters: [(title: String, percent: Double)] {
        if let report = store.planLimits, !report.limits.isEmpty {
            var out = report.limits.map { ("CLAUDE " + $0.title.uppercased(), $0.percent) }
            if let w = store.codexPlanUsage?.fiveHour { out.append(("CODEX 5-HOUR", w.usedPercent)) }
            if let w = store.codexPlanUsage?.sevenDay { out.append(("CODEX WEEKLY", w.usedPercent)) }
            return out
        }
        var out: [(String, Double)] = []
        if let w = store.planUsage?.fiveHour { out.append(("CLAUDE 5-HOUR", w.usedPercent)) }
        if let w = store.planUsage?.sevenDay { out.append(("CLAUDE WEEKLY", w.usedPercent)) }
        if let w = store.codexPlanUsage?.fiveHour { out.append(("CODEX 5-HOUR", w.usedPercent)) }
        if let w = store.codexPlanUsage?.sevenDay { out.append(("CODEX WEEKLY", w.usedPercent)) }
        return out
    }
}

/// Files dragged from Finder land on whichever crew member is under the pointer.
struct DeckDropDelegate: DropDelegate {
    let layout: DeckLayout
    let store: SessionStore
    @Binding var hovered: String?
    @Binding var selected: String?

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: DropSupport.types) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        hovered = layout.cell(at: info.location)
        let canAttach = store.sessions.first { $0.id == hovered }?.isLiveTerminal == true
        return DropProposal(operation: canAttach ? .copy : .forbidden)
    }

    func dropExited(info: DropInfo) { hovered = nil }

    func performDrop(info: DropInfo) -> Bool {
        guard let id = layout.cell(at: info.location),
              store.sessions.first(where: { $0.id == id })?.isLiveTerminal == true else { return false }
        DropSupport.paths(from: info.itemProviders(for: DropSupport.types)) { paths in
            store.attach(paths, to: id)
        }
        selected = id
        return true
    }
}

/// Where the end of the Deck's conversation sits: its distance down the scroll view, and
/// down the content. Together they tell scrolling apart from the conversation growing.
struct ChatEnd: Equatable {
    var offset: CGFloat = 0
    var length: CGFloat = 0
}

extension ChatEnd: PreferenceKey {
    static let defaultValue = ChatEnd()
    static func reduce(value: inout ChatEnd, nextValue: () -> ChatEnd) { value = nextValue() }
}

/// The frame every Deck panel shares: light paper, double dark border.
struct DeckFrame: ViewModifier {
    let pal: DeckPalette

    func body(content: Content) -> some View {
        content
            .foregroundStyle(pal[0])
            .tint(pal[0])
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(pal[3])
            .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5).padding(5))
            .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 3))
            .environment(\.colorScheme, pal.dark ? .dark : .light)
    }
}

enum DeckFont {
    static let label = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let title = Font.system(size: 15, weight: .heavy, design: .monospaced)
    static let body = Font.system(size: 13.5)
    /// `body` for AppKit text.
    static let bodyNS = NSFont.systemFont(ofSize: 13.5)
}

/// Talking to one crew member: the recent conversation at a readable size, a message
/// box that is ready to type in, and the orders you can give.
struct DeckChat: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession
    let pal: DeckPalette
    let close: () -> Void
    let cycle: (Int) -> Void
    @State private var atEnd = true
    @State private var contentLength: CGFloat = 0
    @State private var settling = false

    private var summary: String {
        var parts = [session.provider.title, session.state.label, Format.modelName(session.info.model)]
        if let effort = session.info.effort { parts.append("effort \(effort)") }
        if session.info.contextTokens != nil, session.contextWindow > 0 {
            parts.append("context \(session.contextPercent) (\(Format.tokens(session.info.contextTokens)) of \(Format.tokens(session.contextWindow)))")
        } else if session.info.contextTokens != nil {
            parts.append("\(Format.tokens(session.info.contextTokens)) context tokens")
        }
        if session.runningSubagents > 0 { parts.append("\(session.runningSubagents) subagent\(session.runningSubagents == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.displayTitle).font(DeckFont.title).lineLimit(1)
                ProviderBadge(provider: session.provider)
                Spacer(minLength: 8)
                Button("✕", action: close).buttonStyle(.plain).font(DeckFont.title).help("Close (Esc)").accessibilityLabel("Close panel")
            }
            Text(summary).font(DeckFont.label).foregroundStyle(pal[1]).lineLimit(2)
            Rectangle().fill(pal[0]).frame(height: 1.5)

            conversation

            if session.provider == .claude, let question = session.info.question, session.state == .needsYou {
                ask(question)
            }

            if session.isLiveTerminal {
                DeckComposer(session: session, pal: pal, close: close, cycle: cycle)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    DeckCommand("TERMINAL", pal: pal) { store.focus(session) }
                    DeckCommand("COMPACT", pal: pal) { store.compact(session) }
                    if session.state == .working {
                        DeckCommand("INTERRUPT", pal: pal) { store.interrupt(session) }
                    }
                    // The sheet offers only the icon where the provider cannot be renamed from here.
                    DeckCommand(session.provider.canRename ? "RENAME" : "ICON", pal: pal) { store.beginEdit(session) }
                }
                HStack(spacing: 5) {
                    switch session.provider {
                    case .claude:
                        DeckMenu("MODEL", pal: pal) {
                            ForEach(Choices.models, id: \.self) { alias in
                                Button(alias.capitalized) { store.setModel(alias, for: session) }
                            }
                        }
                        DeckMenu("EFFORT", pal: pal) {
                            ForEach(Choices.efforts, id: \.self) { level in
                                Button(level) { store.setEffort(level, for: session) }
                            }
                        }
                    case .codex:
                        DeckCommand("MODEL / EFFORT", pal: pal) { store.chooseCodexModel(session) }
                    case .lmStudio:
                        // Opens opencode's own model picker in the terminal; there is no effort setting.
                        DeckCommand("MODEL", pal: pal) { store.chooseCodexModel(session) }
                            .help("Choose the model in the terminal, from those LM Studio serves")
                    }
                    DeckMenu("MORE", pal: pal) {
                        Button(session.provider == .claude ? "Clear Conversation…" : "New Conversation…") {
                            store.confirmation = .init(kind: .clear, session: session)
                        }
                        Button("Stop Agent…", role: .destructive) {
                            store.confirmation = .init(kind: .stop, session: session)
                        }
                    }
                    DeckCommand("FULL VIEW", pal: pal) { store.selection = session.id }
                    Spacer(minLength: 0)
                }
            }
        }
        .font(DeckFont.label)
        .modifier(DeckFrame(pal: pal))
    }

    private var conversation: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        DeckTranscript(session: session, pal: pal)
                        standing
                        // Reports where the end of the conversation is, in the scroll view and in the content.
                        Color.clear.frame(height: 1).id("end")
                            .background(GeometryReader { end in
                                Color.clear.preference(key: ChatEnd.self,
                                                       value: ChatEnd(offset: end.frame(in: .named("chat")).maxY,
                                                                      length: end.frame(in: .named("chatContent")).maxY))
                            })
                    }
                    .padding(.trailing, 6)
                    .coordinateSpace(name: "chatContent")
                }
                .coordinateSpace(name: "chat")
                .onPreferenceChange(ChatEnd.self) { end in
                    // Only scrolling moves the end without the content changing length. When the
                    // content grows, where the reader was beforehand is what counts, so the
                    // answer is left as it stood.
                    let resized = abs(end.length - contentLength) >= 0.5
                    if settling {
                        // Rows are measured as they scroll into view, which moves the end again.
                        // Keep going back to it until a pass leaves the length alone.
                        if resized { DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) } }
                        else { settling = false }
                    }
                    if !resized {
                        let now = end.offset <= viewport.size.height + 28
                        if now != atEnd { atEnd = now }
                    }
                    contentLength = end.length
                }
                .overlay(alignment: .bottom) {
                    if !atEnd {
                        DeckCommand("↓ LATEST", pal: pal) { atEnd = true; proxy.scrollTo("end", anchor: .bottom) }
                            .padding(.bottom, 4)
                    }
                }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                // New activity only pulls the view down if you were already at the bottom.
                .onChange(of: session.info.feed.last?.id) { follow(proxy) }
                .onChange(of: session.state) { follow(proxy) }
                .onChange(of: session.id) { atEnd = true; follow(proxy) }
                // Privacy Mode swaps every message for a shorter stand-in and back again. The
                // conversation changes length under the reader, so put them back at the end
                // if that is where they were.
                .onChange(of: store.privacyMode) { follow(proxy, settling: true) }
            }
        }
    }

    private func follow(_ proxy: ScrollViewProxy, settling: Bool = false) {
        guard atEnd else { return }
        // After this pass, so the new row has been laid out.
        DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) }
        // When every row changes height at once, one scroll lands on an estimate. The
        // measurements then drive further scrolls (see the preference handler) until the
        // length holds still; the timer only stops that if it somehow never does.
        if settling {
            self.settling = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.settling = false }
        }
    }

    /// What the agent is doing right now, at the foot of the conversation.
    @ViewBuilder
    private var standing: some View {
        if let doing = session.doingNow {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let dots = String(repeating: ".", count: Int(timeline.date.timeIntervalSinceReferenceDate) % 3 + 1)
                Text("● \(doing.uppercased()) · \(Format.elapsed(since: session.statusUpdatedAt, now: timeline.date).uppercased())\(dots)")
                    .font(DeckFont.label).foregroundStyle(pal[1])
            }
        } else if session.mayIdleCompact {
            TimelineView(.periodic(from: .now, by: 20)) { timeline in
                if let minutes = session.idleCompactMinutes(now: timeline.date) {
                    Text("◷ IDLE · LIKELY TO AUTO-COMPACT IN \(minutes)M")
                        .font(DeckFont.label).foregroundStyle(pal[1])
                        .help("Claude Code usually compacts a chat this large after 55 minutes without a reply. Sending a message resets the clock.")
                }
            }
        } else if session.state == .needsYou, session.info.question == nil || session.provider != .claude {
            HStack(spacing: 8) {
                Text("Waiting on you in the terminal, most likely a permission prompt.").font(DeckFont.body)
                Spacer(minLength: 4)
                DeckCommand("OPEN TERMINAL", pal: pal) { store.focus(session) }
            }
            .padding(8)
            .background(pal[2].opacity(0.45))
            .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5))
        }
    }

    @ViewBuilder
    private func ask(_ question: PendingQuestion) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if question.answerableHere, let item = question.items.first {
                Text(item.question).font(DeckFont.body.weight(.semibold)).lineLimit(4)
                ForEach(item.options) { option in
                    DeckCommand("\(option.id). \(option.label)", pal: pal) { store.answer(option, for: session) }
                        .help(option.detail)
                }
            } else {
                Text("This question has several parts. Answer it in the terminal.").font(DeckFont.body)
                DeckCommand("OPEN TERMINAL", pal: pal) { store.focus(session) }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(pal[2].opacity(0.45))
        .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5))
    }

}

/// The chat panel's message box. A view of its own, so that typing redraws the box and not
/// the conversation above it.
struct DeckComposer: View {
    @Environment(SessionStore.self) private var store
    let session: AgentSession
    let pal: DeckPalette
    let close: () -> Void
    let cycle: (Int) -> Void
    @FocusState private var typing: Bool

    private var draft: Binding<String> {
        Binding(get: { store.drafts[session.id] ?? "" }, set: { store.drafts[session.id] = $0 })
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Text("▶").font(DeckFont.body).foregroundStyle(pal[1]).padding(.bottom, 1)
            Group {
                // Privacy Mode hides what is being typed, and any file paths dropped in.
                if store.privacyMode {
                    SecureField("Message \(session.plainTitle)…", text: draft)
                        .textFieldStyle(.plain)
                        .font(DeckFont.body)
                        .focused($typing)
                        .onSubmit(send)
                        .onKeyPress(.escape) { close(); return .handled }
                        .onKeyPress(keys: [.tab]) { press in
                            cycle(press.modifiers.contains(.shift) ? -1 : 1)
                            return .handled
                        }
                } else {
                    // Clicking a crew member is enough to start typing: the box takes the cursor
                    // when the panel opens and when it moves to someone else.
                    MessageEditor(text: draft, placeholder: "Message \(session.plainTitle)…  ⏎ send · ⌥⏎ new line",
                                  font: DeckFont.bodyNS, color: NSColor(pal[0]), maxLines: 8, focus: session.id,
                                  onSubmit: send, onEscape: close, onTab: { cycle($0 ? -1 : 1) })
                }
            }
                .help("Return sends. Option-Return starts a new line. Hold Space to talk. Tab moves to the next crew member. Esc closes.")
                .dictation(key: "deck-\(session.id)", text: draft, tint: pal[1])
            DeckCommand("SEND", pal: pal, action: send)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5))
        .onAppear(perform: focus)
        .onChange(of: session.id) { focus() }
        .onChange(of: store.privacyMode) { focus() }
    }

    /// The masked field takes the cursor the same way the message box does.
    private func focus() {
        DispatchQueue.main.async { typing = store.privacyMode }
    }

    private func send() {
        let text = store.drafts[session.id] ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        VoiceInput.shared.stop("deck-\(session.id)")
        store.send(text, to: session)
        if store.errorMessage == nil { store.drafts[session.id] = "" }
    }
}

/// What each thing on deck stands for.
struct DeckLegend: View {
    let pal: DeckPalette

    private static let sections: [(String, [(String, String)])] = [
        ("THE CREW", [
            ("At the desk, typing", "Working. The bubble is what on: prompt for a shell command, pencil for an edit, magnifier for reading or searching, globe for the web, gull for a subagent, lines for writing a reply, dots for thinking, a cross when the last step failed."),
            ("Waving under a !", "Needs you. The ship's cat sits on the desk of whoever has waited longest."),
            ("Tick overhead", "Finished a turn in the last few seconds."),
            ("Letter on the desk", "Finished a turn you have not opened yet."),
            ("Strolling, or Zzz", "Idle. Asleep after ten minutes."),
            ("Headwear", "Captain's hat: Fable or Mythos. Bandana: Opus. Cap: Sonnet. Bare head: Haiku or another model. Headset: Codex. Headlamp with an indigo lens: LM Studio."),
        ]),
        ("THE STATION", [
            ("The card", "Name, state and how long it has been in it, model, and context used. Blue: working. Orange with a pulsing edge: needs you. Green: a reply you have not opened. The bar turns yellow at 60% and red at 85%."),
            ("Crates by the desk", "Context used, one crate for each fifth started. The top one flashes past 80%."),
            ("Gulls circling", "Subagents still running, one gull each up to six. The tag above them gives the count."),
            ("Lamp on the desk", "Remote Control is on."),
            ("Hourglass on the desk", "An idle chat over 200k tokens, within 25 minutes of the 55 idle minutes after which Claude Code usually compacts it. A message resets it."),
        ]),
        ("THE SHIP", [
            ("Speed and wake", "Output tokens a minute across every chat. At anchor when nobody is working."),
            ("Casks at the bow", "Plan limits, in the order of the bars above (the three nearest to spent, when there are more). Each drains as its limit is spent and flickers past 80%."),
            ("Rain", "A plan limit is past 80%. Heavier as it nears 100%."),
            ("The wheel", "Opens the bridge: who is waiting on you, one order for all idle Claude agents, LM Studio's server when it is installed, and the Deck's colours, motion, weather and sound."),
            ("The bell", "Click it to be taken to whoever is waiting: those who need you first, longest wait first, then unopened replies. It sways while anyone needs you."),
            ("The whale", "Is a whale. Poke it."),
            ("Open water", "Click it."),
        ]),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Self.sections, id: \.0) { title, rows in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(DeckFont.title)
                        Rectangle().fill(pal[0]).frame(height: 1.5)
                        ForEach(rows, id: \.0) { sign, meaning in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(sign.uppercased()).font(DeckFont.label).frame(width: 150, alignment: .leading)
                                Text(meaning).font(.system(size: 12.5)).foregroundStyle(pal[0])
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .modifier(DeckFrame(pal: pal))
        .frame(width: 520, height: 560)
    }
}

/// The bridge, behind the ship's wheel: who is waiting, orders for all hands, and how the
/// Deck itself looks and behaves.
struct DeckBridge: View {
    @Environment(SessionStore.self) private var store
    let pal: DeckPalette
    let close: () -> Void
    let talkTo: (String) -> Void
    /// A scroll view draws nothing in an offscreen render, so the render lays the sections out bare.
    var scrolls = true
    @State private var order = ""
    @State private var listOpen = false
    @AppStorage("deckPalette") private var paletteId = "classic"
    @AppStorage("deckWeather") private var weather = true
    @AppStorage("deckActivityLine") private var activityLine = true
    @AppStorage("deckSound") private var sound = true
    @AppStorage("deckMotion") private var motionSetting = "full"
    @AppStorage("deckDarkWithSystem") private var darkWithSystem = false
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        let idle = store.sessions.filter { $0.provider == .claude && $0.state == .idle && $0.tty != nil }
        let waiting = DeckCrew.waiting(store.sessions, unread: store.unread)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("THE BRIDGE").font(DeckFont.title)
                Spacer(minLength: 8)
                Button("✕", action: close).buttonStyle(.plain).font(DeckFont.title).help("Close (Esc)").accessibilityLabel("Close panel")
            }
            Rectangle().fill(pal[0]).frame(height: 1.5)

            if scrolls { ScrollView { sections(idle: idle, waiting: waiting) } } else { sections(idle: idle, waiting: waiting) }
        }
        .font(DeckFont.label)
        .modifier(DeckFrame(pal: pal))
        // Esc closes the panel wherever the focus is, not only from the order field.
        .onExitCommand(perform: close)
    }

    private func sections(idle: [AgentSession], waiting: [AgentSession]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            section("WAITING ON YOU") {
                if waiting.isEmpty {
                    Text("All quiet. Nobody needs you and every reply has been opened.").font(DeckFont.body).foregroundStyle(pal[1])
                }
                ForEach(waiting) { row($0) }
            }
            section("ALL HANDS") {
                HStack(alignment: .bottom, spacing: 6) {
                    Text("▶").font(DeckFont.body).foregroundStyle(pal[1]).padding(.bottom, 1)
                    Group {
                    // Typed orders are messages: hidden as they are typed in Privacy Mode.
                    if store.privacyMode {
                        SecureField("Order for \(idle.count) idle Claude agents…", text: $order)
                            .textFieldStyle(.plain)
                            .font(DeckFont.body)
                            .onSubmit(send)
                            .onKeyPress(.escape) { close(); return .handled }
                    } else {
                        MessageEditor(text: $order, placeholder: "Order for \(idle.count) idle Claude agents…",
                                      font: DeckFont.bodyNS, color: NSColor(pal[0]), maxLines: 6,
                                      onSubmit: send, onEscape: close)
                    }
                }
                .dictation(key: "all-hands", text: $order, tint: pal[1])
                DeckCommand("SEND TO \(idle.count)", pal: pal, action: send)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5))
                DeckCommand("COMPACT IDLE CLAUDE", pal: pal) { store.compactIdle() }
            }
            if store.lmStudio.installed { section("LM STUDIO") { lmStudio } }
            section("THE DECK") {
                Text("COLOURS").foregroundStyle(pal[1])
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(DeckPalette.all) { option in
                        Button { paletteId = option.id } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 0) {
                                    // Water, boards, and two of what stands on them.
                                    ForEach(Array([option.sea, option.deck, option.rail, option.mark].enumerated()), id: \.offset) { Rectangle().fill($0.element) }
                                }
                                .frame(height: 14)
                                Text(option.name.uppercased()).lineLimit(1)
                            }
                            .padding(4)
                            .overlay(Rectangle().strokeBorder(pal[0], lineWidth: option.id == paletteId ? 2.5 : 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.name)
                        .accessibilityAddTraits(option.id == paletteId ? .isSelected : [])
                    }
                }
                toggle("MIDNIGHT WHEN THE MAC IS IN DARK MODE", $darkWithSystem,
                       help: "Switches to the Midnight colours while macOS is in Dark Mode, and back to your choice by day.")
                if darkWithSystem, systemScheme == .dark, paletteId != DeckPalette.midnight.id {
                    Text("The Mac is in Dark Mode, so Midnight is showing. The colours marked above come back by day.")
                        .font(DeckFont.body).foregroundStyle(pal[1]).fixedSize(horizontal: false, vertical: true)
                }
                choice("MOTION", [("full", "FULL"), ("calm", "CALM"), ("still", "STILL")], $motionSetting,
                       help: "Calm draws half as often. Still stops the sea, the rain and the ship.")
                toggle("WEATHER FOLLOWS PLAN LIMITS", $weather, help: "Off keeps the sea fair. The casks and bars still show the limits.")
                toggle("WHAT EACH IS DOING, ON ITS CARD", $activityLine, help: "The third line on a working station's card.")
                toggle("BELL SOUND", $sound, help: "The bell by the wheel calls up whoever is waiting on you.")
            }
            section("ALL TERMINALS · \(store.sessions.count)") {
                DeckCommand(listOpen ? "▾ HIDE" : "▸ SHOW", pal: pal) { listOpen.toggle() }
                if listOpen {
                    ForEach(store.sessions) { row($0) }
                    if store.sessions.isEmpty {
                        Text("No crew aboard.").font(DeckFont.body).foregroundStyle(pal[1])
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What LM Studio's local server is doing, in a line, for the bridge.
    static func lmStudioState(_ status: LMStudioStatus) -> String {
        guard status.serverRunning else { return status.appRunning ? "SERVER OFF" : "APP CLOSED" }
        var words = ["SERVER ON"] + (status.port.map { ["\($0)"] } ?? [])
        if let model = status.loadedModels.first.map(Format.modelName) {
            words.append(status.loadedModels.count > 1 ? "\(model) +\(status.loadedModels.count - 1)" : model)
        }
        return words.joined(separator: " · ")
    }

    private var lmStudio: some View {
        HStack(spacing: 6) {
            Text(Self.lmStudioState(store.lmStudio))
                .lineLimit(1).truncationMode(.middle)
                .help(store.lmStudio.loadedModels.joined(separator: "\n"))
            Spacer(minLength: 4)
            if store.lmStudioBusy { ProgressView().controlSize(.small) }
            Group {
                if store.lmStudio.serverRunning {
                    DeckCommand("STOP SERVER", pal: pal) { store.stopLMStudioServer() }
                } else {
                    DeckCommand("START", pal: pal) { store.startLMStudio() }
                        .help(store.lmStudio.appRunning ? "Start LM Studio's local server" : "Open LM Studio and start its local server")
                }
            }
            .disabled(store.lmStudioBusy)
            .opacity(store.lmStudioBusy ? 0.5 : 1)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.heavy)
            content()
        }
    }

    private func row(_ session: AgentSession) -> some View {
        Button {
            talkTo(session.id)
        } label: {
            HStack(spacing: 8) {
                Text(session.state == .needsYou ? "!" : session.state == .working ? "▶" : store.unread.contains(session.id) ? "✉" : "·")
                    .font(DeckFont.title).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.displayTitle).font(DeckFont.body.weight(.semibold)).lineLimit(1)
                    Text("\(session.provider.title) · \(session.state.label) \(Format.elapsed(since: session.statusUpdatedAt)) · \(Format.modelName(session.info.model)) · \(Format.tokens(session.usage.outputLastHour)) out this hour")
                        .font(DeckFont.label).foregroundStyle(pal[1]).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ title: String, _ value: Binding<Bool>, help: String) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            HStack(spacing: 7) {
                Text(value.wrappedValue ? "■" : "□").font(DeckFont.title)
                Text(title)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityValue(value.wrappedValue ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    private func choice(_ title: String, _ options: [(id: String, name: String)], _ value: Binding<String>, help: String) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(pal[1])
            ForEach(options, id: \.id) { option in
                Button(option.name) { value.wrappedValue = option.id }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .foregroundStyle(value.wrappedValue == option.id ? pal[3] : pal[0])
                    .background(value.wrappedValue == option.id ? pal[0] : .clear)
                    .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1))
                    .accessibilityAddTraits(value.wrappedValue == option.id ? .isSelected : [])
            }
        }
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title.capitalized)
    }

    private func send() {
        let text = order.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        VoiceInput.shared.stop("all-hands")
        // Keep the text unless it actually went out to every idle agent.
        let result = store.sendToIdle(text)
        if result.sent > 0, result.failed == 0 { order = "" }
    }
}

/// A menu entry that inverts under the pointer.
struct DeckCommand: View {
    let title: String
    let pal: DeckPalette
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, pal: DeckPalette, action: @escaping () -> Void) {
        self.title = title
        self.pal = pal
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DeckFont.label)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(hovering ? pal[3] : pal[0])
                .background(hovering ? pal[0] : pal[3])
                .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A pull-down drawn like a `DeckCommand`.
struct DeckMenu<Content: View>: View {
    let title: String
    let pal: DeckPalette
    @ViewBuilder let content: () -> Content

    init(_ title: String, pal: DeckPalette, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.pal = pal
        self.content = content
    }

    var body: some View {
        Menu(content: content) {
            Text(title + " ▾")
                .font(DeckFont.label)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .foregroundStyle(pal[0])
                .overlay(Rectangle().strokeBorder(pal[0], lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
