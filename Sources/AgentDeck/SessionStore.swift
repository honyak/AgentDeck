import Foundation
import Observation
import SwiftUI
import UserNotifications
import AppKit

@Observable
final class SessionStore {
    static let overview = "overview"
    static let deck = "deck"
    static let history = "history"
    static let usage = "usage"

    struct Confirmation: Identifiable {
        enum Kind { case clear, stop }
        let id = UUID()
        let kind: Kind
        let session: AgentSession
    }

    var sessions: [AgentSession] = []
    var historySessions: [AgentSession] = []
    var loadingHistory = false
    var resumingSessions = Set<String>()
    var selection: String? = CommandLine.arguments.contains("--deck") ? SessionStore.deck : SessionStore.overview {
        didSet { if let selection { unread.remove(selection) } }
    }
    /// Chats that finished a turn you have not opened since. The Deck leaves a letter on their desk.
    var unread = Set<String>()
    /// The chat open in The Deck's side panel; its replies are read as they arrive.
    @ObservationIgnored var deckViewing: String?
    var confirmation: Confirmation?
    var errorMessage: String?
    /// Model alias the user asked for, shown until the transcript confirms it.
    var pendingModel: [String: String] = [:]
    var notifyWhenDone: Bool = UserDefaults.standard.object(forKey: "notifyWhenDone") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifyWhenDone, forKey: "notifyWhenDone") }
    }

    @ObservationIgnored private let scanner = SessionScanner()
    @ObservationIgnored private let codexScanner = CodexSessionScanner()
    @ObservationIgnored private let claudeHistoryScanner = ClaudeHistoryScanner()
    @ObservationIgnored private let codexHistoryScanner = CodexSessionScanner()
    @ObservationIgnored private let openCodeScanner = OpenCodeSessionScanner()
    @ObservationIgnored private let openCodeHistoryScanner = OpenCodeSessionScanner()
    @ObservationIgnored private let historyQueue = DispatchQueue(label: "agentdeck.history", qos: .utility)
    @ObservationIgnored private var pendingResumeTerminals: [String: String] = [:]
    @ObservationIgnored private var rawHistorySessions: [AgentSession] = []
    @ObservationIgnored private var historyGeneration = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "agentdeck.scan", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var openedDetail = false

    var hookState = UsageHook.state

    /// Limits from Anthropic's usage endpoint, including model caps such as Fable's.
    var planLimits: PlanLimitsReport?
    var planLimitsError: String?
    /// Off until the user turns it on: the fetch reads Claude Code's login token from the keychain.
    var fetchPlanLimits: Bool = UserDefaults.standard.object(forKey: "fetchPlanLimits") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(fetchPlanLimits, forKey: "fetchPlanLimits")
            if fetchPlanLimits { refreshPlanLimits(force: true) } else { planLimits = nil; planLimitsError = nil }
        }
    }
    @ObservationIgnored private var lastLimitsFetch = Date.distantPast
    @ObservationIgnored private var fetchingLimits = false

    /// At most once every five minutes; the endpoint is itself rate limited.
    func refreshPlanLimits(force: Bool = false) {
        guard !CommandLine.arguments.contains("--local-only"), fetchPlanLimits, !fetchingLimits,
              force || Date().timeIntervalSince(lastLimitsFetch) > 300 else { return }
        fetchingLimits = true
        lastLimitsFetch = Date()
        Task { @MainActor in
            do {
                planLimits = try await PlanLimitsFetcher.fetch()
                planLimitsError = nil
            } catch {
                planLimitsError = error.localizedDescription
            }
            fetchingLimits = false
        }
    }

    /// Each provider has its own account limits. Never mix the two accounts' reports.
    var planUsage: PlanUsage? { planUsage(for: .claude) }
    var codexPlanUsage: PlanUsage? { planUsage(for: .codex) }

    private func planUsage(for provider: AgentProvider) -> PlanUsage? {
        let now = Date()
        let reports = sessions(for: provider).compactMap(\.reported).map { report in
            var report = report
            if let w = report.fiveHour, w.resetsAt <= now { report.fiveHour = nil }
            if let w = report.sevenDay, w.resetsAt <= now { report.sevenDay = nil }
            return report
        }.filter { $0.fiveHour != nil || $0.sevenDay != nil }
        guard let latest = reports.max(by: { $0.updated < $1.updated }) else { return nil }
        return PlanUsage(fiveHour: latest.fiveHour, sevenDay: latest.sevenDay, updated: latest.updated)
    }

    func installUsageHook() {
        attempt { try UsageHook.install() }
        hookState = UsageHook.state
    }

    var selected: AgentSession? { sessions.first { $0.id == selection } }
    var workingCount: Int { sessions.filter { $0.state == .working }.count }
    func sessions(for provider: AgentProvider) -> [AgentSession] { sessions.filter { $0.provider == provider } }

    func start() {
        guard !started else { return }
        started = true
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    @ObservationIgnored private var lastCleanup = Date.distantPast

    func refresh() {
        if Date().timeIntervalSince(lastCleanup) > 6 * 3_600 {
            lastCleanup = Date()
            DispatchQueue.global(qos: .utility).async { DropSupport.cleanup() }
        }
        if hookState != .installed { hookState = UsageHook.state }
        refreshPlanLimits()
        guard !scanning else { return }
        scanning = true
        refreshLMStudio()
        queue.async { [scanner, codexScanner, openCodeScanner] in
            // Claude sessions come from Claude Code's own registry of running processes, so
            // they stay visible even without a foreground terminal (headless, suspended, or
            // started by another app); those are watch-only because every input path checks
            // terminal ownership. Codex rows have no such registry and must own a terminal.
            let ownsTerminal: (AgentSession) -> Bool = { session in
                guard let tty = session.tty else { return false }
                return TerminalControl.ownsTerminal(pid: session.pid, tty: tty)
            }
            let result = scanner.scan() + codexScanner.scan().filter(ownsTerminal)
                + openCodeScanner.scan().filter(ownsTerminal)
            DispatchQueue.main.async {
                self.scanning = false
                self.take(result)
            }
        }
    }

    // MARK: background pacing

    /// Each update redraws the whole window (charts, cards, feed). When no AgentDeck window
    /// can be seen (hidden, minimised, or covered by other windows) and AgentDeck is not the
    /// app in use, a scan is shown at once only when something worth noticing changed: a chat
    /// started, stopped, changed state, asked a question, was renamed or moved terminal.
    /// Token counts, charts and activity text catch up every `backgroundInterval`, and at once
    /// when a window comes into view or AgentDeck comes to the front. A window left visible
    /// beside the terminal stays live.
    static let backgroundInterval: TimeInterval = 10
    @ObservationIgnored private var lastApplied = Date.distantPast
    @ObservationIgnored private var lastAppliedKey: [String] = []
    @ObservationIgnored private var held: [AgentSession]?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// What, if changed, is shown straight away even in the background.
    static func noticeKey(_ sessions: [AgentSession]) -> [String] {
        sessions.map { "\($0.id)|\($0.status)|\($0.info.question?.toolUseId ?? "")|\($0.name)|\($0.info.title ?? "")|\($0.runningSubagents)|\($0.pid)|\($0.tty ?? "")" }
    }

    /// Whether a scan in the background may wait for the next catch-up.
    static func mayHold(key: [String], lastKey: [String], since: TimeInterval, seen: Bool) -> Bool {
        !seen && key == lastKey && since < backgroundInterval
    }

    /// AgentDeck is in use, or one of its windows is at least partly on screen.
    private var seen: Bool {
        guard let app = NSApp else { return true }
        return app.isActive || app.windows.contains {
            $0.isVisible && $0.occlusionState.contains(.visible) && !$0.isKind(of: NSPanel.self) && $0.canBecomeMain
        }
    }

    private func take(_ result: [AgentSession]) {
        let key = Self.noticeKey(result)
        if Self.mayHold(key: key, lastKey: lastAppliedKey, since: Date().timeIntervalSince(lastApplied),
                        seen: seen) {
            held = result
            if observers.isEmpty {
                for name in [NSApplication.didBecomeActiveNotification, NSWindow.didChangeOcclusionStateNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, let held = self.held, self.seen else { return }
                            self.take(held)
                        }
                    })
                }
            }
            return
        }
        held = nil
        lastApplied = Date()
        lastAppliedKey = key
        apply(result)
    }

    /// Privacy mode hides what your chats are about (titles, messages, folders) so the
    /// window can be screenshotted and shared. Numbers, models and states stay visible.
    var privacyMode = CommandLine.arguments.contains("--privacy") {
        didSet { publish() }
    }
    @ObservationIgnored private var rawSessions: [AgentSession] = []

    private func publish() {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Chats the user has placed come first in their chosen order; the rest follow by start time.
        let list = rawSessions.enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? Int.max, rb = rank[b.element.id] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map { item -> AgentSession in
            var s = item.element
            s.icon = icons[s.id]
            if let pending = pendingName[s.id] {
                s.name = pending.name
                s.nameIsCustom = true
            }
            return s
        }
        let shown = privacyMode ? list.enumerated().map { Self.masked($0.element, number: $0.offset + 1) } : list
        if shown != sessions { sessions = shown }
        publishHistory()
    }

    private func publishHistory() {
        let list = rawHistorySessions.map { saved in rawSessions.first(where: { $0.id == saved.id }) ?? saved }
        let shown = privacyMode ? list.enumerated().map { Self.masked($0.element, number: $0.offset + 1) } : list
        if shown != historySessions { historySessions = shown }
    }

    /// History is loaded on demand; it never adds saved chats to the live monitor.
    func refreshHistory(all: Bool = false) {
        historyGeneration += 1
        let generation = historyGeneration
        loadingHistory = true
        historyQueue.async { [claudeHistoryScanner, codexHistoryScanner, openCodeHistoryScanner] in
            let limit: Int? = all ? nil : 500
            var saved = claudeHistoryScanner.history(limit: limit) + codexHistoryScanner.history(limit: limit)
                + openCodeHistoryScanner.history(limit: limit)
            if !all {
                let cutoff = Date().addingTimeInterval(-7 * 86_400)
                saved = saved.filter { $0.statusUpdatedAt >= cutoff }
            }
            saved.sort { $0.statusUpdatedAt > $1.statusUpdatedAt }
            DispatchQueue.main.async {
                guard generation == self.historyGeneration else { return }
                self.rawHistorySessions = saved
                self.loadingHistory = false
                self.publishHistory()
            }
        }
    }

    private static func dots(_ text: String) -> String {
        String(text.prefix(160).map { $0.isWhitespace ? " " : "•" })
    }

    static func masked(_ session: AgentSession, number: Int) -> AgentSession {
        var s = session
        s.info.title = "Agent \(number)"
        s.icon = nil
        s.name = "agent-\(number)"
        s.nameIsCustom = false
        s.info.lastPrompt = nil
        if let q = s.info.question {
            s.info.question = PendingQuestion(toolUseId: q.toolUseId, items: q.items.map { item in
                PendingQuestion.Item(id: item.id, header: "Question", question: dots(item.question), multiSelect: item.multiSelect,
                                     options: item.options.map { .init(id: $0.id, label: "Option \($0.id)", detail: "") })
            })
        }
        s.info.gitBranch = nil
        s.cwdLabel = "~/project-\(number)"
        s.info.feed = s.info.feed.map {
            FeedItem(id: $0.id, kind: $0.kind, title: $0.title, text: $0.kind == .note ? $0.text : dots($0.text),
                     time: $0.time, failed: $0.failed)
        }
        s.subagents = s.subagents.enumerated().map { i, sub in
            var masked = sub
            masked.description = "Subagent \(i + 1)"
            // A workflow phase and a custom agent's name are text the user wrote.
            if masked.agentType.hasPrefix("workflow") { masked.agentType = "workflow" }
            else if !["Explore", "Plan", "general-purpose", "claude", ""].contains(masked.agentType) { masked.agentType = "custom agent" }
            return masked
        }
        return s
    }

    private func apply(_ new: [AgentSession]) {
        for s in new where s.isLiveTerminal {
            resumingSessions.remove(s.id)
            pendingResumeTerminals[s.id] = nil
        }
        let before = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })
        for s in new where before[s.id] == .working && (s.state == .idle || s.state == .needsYou) {
            notify(s)
        }
        for s in new {
            if before[s.id] == .working, s.state == .idle, selection != s.id, deckViewing != s.id { unread.insert(s.id) }
            if s.state == .working { unread.remove(s.id) }
        }
        unread.formIntersection(new.map(\.id))
        for s in new {
            if let alias = pendingModel[s.id], (s.info.model ?? "").lowercased().contains(alias) {
                pendingModel[s.id] = nil
            }
        }
        for (id, pending) in pendingName {
            let live = new.first { $0.id == id }
            if live == nil || live?.name == pending.name || Date().timeIntervalSince(pending.since) > 120 {
                pendingName[id] = nil
            }
        }
        // /clear gives the same process a new session id; carry its icon and place across.
        for s in new where s.isLiveTerminal {
            guard let old = sessionByPid[s.pid], old != s.id else { continue }
            if let icon = icons[old] {
                icons[old] = nil
                icons[s.id] = icon
            }
            if let i = order.firstIndex(of: old) { setOrder(order.enumerated().map { $0.offset == i ? s.id : $0.element }) }
            if selection == old { selection = s.id }
        }
        sessionByPid = Dictionary(new.filter(\.isLiveTerminal).map { ($0.pid, $0.id) },
                                  uniquingKeysWith: { first, _ in first })
        rawSessions = new
        publish()
        // `--detail` opens straight onto the first agent; used when checking layouts.
        // `--edit` opens the rename sheet for the first agent; used when checking its layout.
        if !openedDetail, CommandLine.arguments.contains("--edit"), let first = new.first { beginEdit(first) }
        if !openedDetail, CommandLine.arguments.contains("--detail") || CommandLine.arguments.contains("--environment")
            || CommandLine.arguments.contains("--edit"),
           let first = new.first {
            openedDetail = true
            selection = first.id
        }
        if selection == nil || (selection != Self.overview && selection != Self.deck && selection != Self.history && selection != Self.usage
                               && !new.contains(where: { $0.id == selection })) {
            selection = Self.overview
        }
    }

    private func notify(_ s: AgentSession) {
        guard notifyWhenDone, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        // The banner appears over whatever is on screen, so Privacy Mode keeps names out of it.
        content.title = privacyMode ? "\(s.provider.title) agent" : "\(s.provider.title) · \(s.displayTitle)"
        content.body = s.state == .needsYou ? "Needs your input"
            : privacyMode ? "Finished its turn" : "Finished its turn (\(s.shortCwd))"
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: actions

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func tty(_ s: AgentSession) throws -> String {
        guard s.supportsTerminalInput, let tty = s.tty else {
            throw ControlError(message: "\(s.displayTitle) has no terminal attached, so it can only be watched.")
        }
        guard TerminalControl.ownsTerminal(s) else {
            throw ControlError(message: "This agent no longer owns the foreground terminal. Refresh the monitor or resume the conversation before sending input.")
        }
        return tty
    }

    /// Watches a freshly opened tab for Claude's trust prompt for `folder` and says yes for
    /// the user, who chose that folder. Stops once answered, once the session's own prompt is
    /// up or its tab is gone, or after about thirty seconds, which covers iTerm and the shell
    /// starting cold. An AppleScript error (iTerm busy launching) is only a reason to look again.
    /// A dialog that stays up without matching the one this app knows is reported, so the tab
    /// is not left waiting unnoticed.
    private func answerTrust(tty: String, folder: String, attemptsLeft: Int = 30, unsureLooks: Int = 0) {
        guard attemptsLeft > 0, tty.hasPrefix("/dev/") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let check = (try? TerminalControl.checkTrustPrompt(tty: tty, folder: folder)) ?? .wait
            switch Self.trustWatchStep(check, unsureLooks: unsureLooks) {
            case .finish:
                return
            case .report:
                self.errorMessage = Self.trustPromptNotAnswered
            case .lookAgain(let unsure):
                // A dialog that shows up late still gets its five looks.
                let left = unsure > 0 ? max(attemptsLeft - 1, 5 - unsure) : attemptsLeft - 1
                self.answerTrust(tty: tty, folder: folder, attemptsLeft: left, unsureLooks: unsure)
            }
        }
    }

    enum TrustWatchStep: Equatable {
        case finish
        case report
        case lookAgain(unsureLooks: Int)
    }

    /// Names no folder, so it reads the same in Privacy Mode.
    static let trustPromptNotAnswered = "Claude Code is asking whether to trust the folder, and the prompt does not match the one AgentDeck knows, so it was not answered. Answer it in its terminal tab."

    /// What the watcher does after one look. A dialog still being drawn can look wrong for a
    /// moment, so only five looks in a row that find the options but not the known dialog
    /// are reported.
    static func trustWatchStep(_ check: TerminalControl.TrustPromptCheck, unsureLooks: Int) -> TrustWatchStep {
        switch check {
        case .answer, .stop: return .finish
        case .wait: return .lookAgain(unsureLooks: 0)
        case .unsure: return unsureLooks + 1 >= 5 ? .report : .lookAgain(unsureLooks: unsureLooks + 1)
        }
    }

    /// The trust prompt is answered on resume only in the home folder, which Claude Code
    /// asks about every time. Any other folder was either trusted already or never was.
    static func answersTrustOnResume(cwd: String, enabled: Bool, home: String = NSHomeDirectory()) -> Bool {
        guard enabled else { return false }
        let folder = cwd.isEmpty ? home : cwd
        return URL(fileURLWithPath: folder).standardizedFileURL.path == URL(fileURLWithPath: home).standardizedFileURL.path
    }

    // MARK: names, icons and order

    struct EditRequest: Identifiable {
        let id: String          // session id
        let name: String
        let icon: String
        var provider: AgentProvider = .claude
    }

    struct PendingName: Equatable {
        let name: String
        let since: Date
    }

    /// The chat whose name and icon are being edited, if any.
    var editRequest: EditRequest?
    /// Name the user asked for, shown until Claude Code's session file confirms it.
    var pendingName: [String: PendingName] = [:]
    /// Emoji per session id. AgentDeck's own; Claude Code has no such field.
    var icons: [String: String] = UserDefaults.standard.dictionary(forKey: "agentIcons") as? [String: String] ?? [:] {
        didSet {
            UserDefaults.standard.set(icons, forKey: "agentIcons")
            publish()
        }
    }
    @ObservationIgnored private var order: [String] = UserDefaults.standard.stringArray(forKey: "agentOrder") ?? []
    @ObservationIgnored private var sessionByPid: [Int32: String] = [:]

    func beginEdit(_ s: AgentSession) {
        guard s.supportsTerminalControl else { return }
        let live = rawSessions.first { $0.id == s.id }
        // In privacy mode the real name stays off screen, so the field starts empty.
        let name = privacyMode ? "" : (pendingName[s.id]?.name ?? live?.plainTitle ?? "")
        editRequest = EditRequest(id: s.id, name: name, icon: icons[s.id] ?? "", provider: s.provider)
    }

    /// Renames the chat by sending `/rename`, so Claude Code itself records the name and
    /// retitles the terminal tab. Editing its files directly would be overwritten.
    /// opencode's `/rename` has not been checked, so nothing is typed into its terminal.
    func rename(_ s: AgentSession, to raw: String) {
        guard s.supportsTerminalControl else { return }
        let name = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let live = rawSessions.first(where: { $0.id == s.id }) else { return }
        do {
            try TerminalControl.checkTypable(name, "The name")
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        switch s.provider {
        case .claude, .codex: break
        case .lmStudio:
            errorMessage = "LM Studio chats are renamed in their terminal; AgentDeck kept the icon only."
            return
        }
        // While a question or permission prompt is up, typed text would land in that prompt.
        guard live.state != .needsYou else {
            errorMessage = "This agent is waiting on you. Answer it first, then rename it."
            return
        }
        guard readyForCommand(live, for: "rename it") else { return }
        attempt {
            try TerminalControl.send(tty: try tty(live), text: "/rename \(name)")
            pendingName[s.id] = PendingName(name: name, since: Date())
        }
        publish()
    }

    func setIcon(_ icon: String, for sessionId: String) {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, icons[sessionId] != trimmed {
            recentIcons = Array(([trimmed] + recentIcons.filter { $0 != trimmed }).prefix(12))
        }
        icons[sessionId] = trimmed.isEmpty ? nil : trimmed
    }

    /// Emoji picked before, most recent first.
    var recentIcons: [String] = UserDefaults.standard.stringArray(forKey: "recentIcons") ?? [] {
        didSet { UserDefaults.standard.set(recentIcons, forKey: "recentIcons") }
    }

    /// One-click choices: your recent picks, topped up with a few starters until you have enough.
    var quickIcons: [String] {
        let starters = ["🚀", "🐛", "🧪", "🔥", "⭐️", "🎯", "📦", "🔒", "🎨", "📝", "💰", "🧠"]
        return Array((recentIcons + starters.filter { !recentIcons.contains($0) }).prefix(11))
    }

    private func setOrder(_ ids: [String]) {
        order = ids
        UserDefaults.standard.set(ids, forKey: "agentOrder")
        publish()
    }

    /// Drag-to-reorder in the sidebar.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var ids = sessions.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        setOrder(ids)
    }

    /// Section move offsets refer to that provider's chats, not the complete list.
    func move(fromOffsets source: IndexSet, toOffset destination: Int, provider: AgentProvider) {
        var group = sessions(for: provider).map(\.id)
        guard source.allSatisfy({ group.indices.contains($0) }), (0...group.count).contains(destination) else { return }
        group.move(fromOffsets: source, toOffset: destination)
        var index = 0
        let ids = sessions.map { session -> String in
            guard session.provider == provider else { return session.id }
            defer { index += 1 }
            return group[index]
        }
        setOrder(ids)
    }

    func canMove(_ s: AgentSession, by delta: Int) -> Bool {
        let group = sessions(for: s.provider)
        guard let i = group.firstIndex(where: { $0.id == s.id }) else { return false }
        return group.indices.contains(i + delta)
    }

    func move(_ s: AgentSession, by delta: Int) {
        let group = sessions(for: s.provider)
        guard let i = group.firstIndex(where: { $0.id == s.id }), group.indices.contains(i + delta) else { return }
        move(fromOffsets: IndexSet(integer: i), toOffset: delta > 0 ? i + delta + 1 : i + delta, provider: s.provider)
    }

    /// Carries a chat to another's place in the order (dragging crew between desks on The Deck).
    func place(_ id: String, at targetId: String) {
        var ids = sessions.map(\.id)
        guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: targetId), from != to else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
        setOrder(ids)
    }

    /// The same message to every idle agent that has a terminal.
    /// Returns how many agents received it and how many sends failed.
    @discardableResult
    func sendToIdle(_ text: String) -> (sent: Int, failed: Int) {
        var sent = 0, failures: [String] = []
        for s in sessions where s.supportsClaudeCommands && s.state == .idle && s.tty != nil {
            send(text, to: s)
            if let error = errorMessage { failures.append("\(s.displayTitle): \(error)") } else { sent += 1 }
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
        return (sent, failures.count)
    }

    // MARK: drafts and attachments

    /// Unsent message per agent, kept here so files can be dropped onto any view of it.
    var drafts: [String: String] = [:]

    func attach(_ paths: [String], to sessionId: String) {
        guard !paths.isEmpty, sessions.first(where: { $0.id == sessionId })?.supportsTerminalInput == true else { return }
        let (safe, refused) = DropSupport.typable(paths)
        if refused > 0 { errorMessage = DropSupport.refusedMessage(refused) }
        guard !safe.isEmpty else { return }
        let addition = safe.map(DropSupport.escaped).joined(separator: " ")
        let current = drafts[sessionId] ?? ""
        drafts[sessionId] = current.isEmpty ? addition + " " : current + (current.hasSuffix(" ") ? "" : " ") + addition + " "
    }

    /// Free text is only typed at the agent's own prompt. While it is showing a permission
    /// or approval prompt the same keys would answer that instead: a message starting with
    /// "2" picks option 2.
    func send(_ text: String, to s: AgentSession) {
        if rawSessions.first(where: { $0.id == s.id })?.state == .needsYou {
            errorMessage = "\(s.displayTitle) is waiting on a prompt. Answer it in its terminal first; your message is kept."
            return
        }
        // opencode's permission prompts are only guessed at, and Return at one approves it. So a
        // message is typed only at its idle prompt, as slash commands are.
        if s.provider == .lmStudio, !readyForCommand(s, for: "send a message") { return }
        attempt { try TerminalControl.send(tty: try tty(s), text: text) }
    }

    /// Picks a numbered option in the question the agent is showing. Only acts while the
    /// agent is actually waiting on that question, so a stale click cannot type a stray digit.
    func answer(_ option: PendingQuestion.Option, for s: AgentSession) {
        guard s.supportsTerminalControl, let live = rawSessions.first(where: { $0.id == s.id }), live.state == .needsYou,
              let question = live.info.question, question.answerableHere, option.id <= 9 else {
            errorMessage = "That question is no longer waiting for an answer."
            return
        }
        attempt { try TerminalControl.press(tty: try tty(s), key: String(option.id)) }
        refresh()
    }

    func setModel(_ alias: String, for s: AgentSession) {
        guard s.supportsClaudeCommands else { return }
        attempt {
            try TerminalControl.send(tty: try tty(s), text: "/model \(alias)")
            pendingModel[s.id] = alias
        }
    }

    /// Codex and opencode only run a slash command from their idle prompt. Mid-turn or at an
    /// approval prompt the same keystrokes would be queued as a message or answer the prompt,
    /// and AgentDeck cannot always see those prompts, so anything but idle is refused.
    /// Claude Code queues commands safely and is always ready.
    private func readyForCommand(_ s: AgentSession, for action: String) -> Bool {
        switch s.provider {
        case .claude: return true
        case .codex, .lmStudio: break
        }
        let state = rawSessions.first(where: { $0.id == s.id })?.state ?? s.state
        guard state == .idle else {
            errorMessage = "\(s.provider.title) is busy or its state is unknown. Wait until it is idle to \(action), or do it in the terminal."
            return false
        }
        return true
    }

    /// Compacts the conversation to free up context.
    func compact(_ s: AgentSession) {
        guard s.supportsTerminalControl, readyForCommand(s, for: "compact it") else { return }
        send("/compact", to: s)
    }

    /// Wipes the conversation and starts fresh in the same session.
    func clear(_ s: AgentSession) {
        guard s.supportsTerminalControl, readyForCommand(s, for: "start a new conversation") else { return }
        switch s.provider {
        case .claude: send("/clear", to: s)
        case .codex, .lmStudio: send("/new", to: s)
        }
    }

    func compactIdle() {
        for s in sessions where s.supportsClaudeCommands && s.state == .idle { compact(s) }
    }

    func setModelForAll(_ alias: String) {
        for s in sessions where s.supportsClaudeCommands && s.tty != nil { setModel(alias, for: s) }
    }

    func setEffortForAll(_ level: String) {
        for s in sessions where s.supportsClaudeCommands && s.tty != nil { setEffort(level, for: s) }
    }

    func setEffort(_ level: String, for s: AgentSession) {
        guard s.supportsClaudeCommands else { return }
        attempt { try TerminalControl.send(tty: try tty(s), text: "/effort \(level)") }
    }

    /// Let the installed CLI choose supported models and effort levels for its account:
    /// Codex's `/model`, or opencode's `/models` picker. The picker is left open in the
    /// terminal, which is brought to the front.
    func chooseCodexModel(_ s: AgentSession) {
        let command: String
        switch s.provider {
        case .claude: return
        case .codex: command = "/model"
        case .lmStudio: command = "/models"
        }
        guard s.supportsTerminalControl, readyForCommand(s, for: "change its model") else { return }
        send(command, to: s)
        if errorMessage == nil { focus(s) }
    }

    /// opencode takes two Escapes to abort a turn, and only while it is working: at its idle
    /// prompt Escape does something else, and at a permission prompt it rejects the request.
    func interrupt(_ s: AgentSession) {
        switch s.provider {
        case .claude, .codex:
            attempt { try TerminalControl.interrupt(tty: try tty(s)) }
        case .lmStudio:
            guard rawSessions.first(where: { $0.id == s.id })?.state == .working else {
                errorMessage = "\(s.provider.title) is not working on a turn, so there is nothing to interrupt."
                return
            }
            attempt { try TerminalControl.interrupt(tty: try tty(s), presses: 2) }
        }
    }

    func focus(_ s: AgentSession) {
        guard s.isLiveTerminal else { resume(s); return }
        attempt { try TerminalControl.focus(tty: try tty(s)) }
    }

    func openInCodex(_ s: AgentSession) {
        guard let url = s.codexURL, NSWorkspace.shared.open(url) else {
            errorMessage = "Could not open this chat in Codex. Check that Codex is installed."
            return
        }
        errorMessage = nil
    }

    /// Saved chats resume in a fresh terminal tab, while live ones simply focus their tab.
    func resume(_ s: AgentSession) {
        if let live = rawSessions.first(where: { $0.id == s.id && $0.isLiveTerminal }) {
            focus(live)
            return
        }
        // A chat that is still running without a terminal must not get a second process.
        if let running = rawSessions.first(where: { $0.id == s.id && $0.pid > 1 }) {
            errorMessage = "\(s.displayTitle) is still running outside a terminal (pid \(running.pid)), so it can only be watched. Stop that process before resuming it here."
            return
        }
        if let tty = pendingResumeTerminals[s.id] {
            // Only while this chat's own resume is still starting up. After that the tab may
            // hold a different conversation, which must not be mistaken for this one.
            if resumingSessions.contains(s.id) {
                do {
                    try TerminalControl.focus(tty: tty)
                    errorMessage = nil
                    return
                } catch { /* A closed tab can be replaced below. */ }
            }
            pendingResumeTerminals[s.id] = nil
            resumingSessions.remove(s.id)
        }
        guard !resumingSessions.contains(s.id) else { return }
        resumingSessions.insert(s.id)
        var openedTTY: String?
        attempt {
            openedTTY = try TerminalControl.resume(directory: s.cwd, provider: s.provider, sessionId: s.sessionId)
        }
        guard let openedTTY else { resumingSessions.remove(s.id); return }
        pendingResumeTerminals[s.id] = openedTTY
        // Claude Code asks "do you trust this folder" on every resume in the home folder.
        // Answer it there, under the same New Session setting; never elsewhere.
        if s.provider == .claude,
           Self.answersTrustOnResume(cwd: s.cwd, enabled: UserDefaults.standard.object(forKey: "launchTrustFolder") as? Bool ?? false) {
            answerTrust(tty: openedTTY, folder: s.cwd.isEmpty ? NSHomeDirectory() : s.cwd)
        }
        // A trust prompt may delay startup. Later clicks focus the tab already
        // opened instead of spawning a second process for the same conversation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            self.resumingSessions.remove(s.id)
            if self.pendingResumeTerminals[s.id] == openedTTY { self.pendingResumeTerminals[s.id] = nil }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refresh() }
    }

    func stop(_ s: AgentSession) {
        guard s.supportsTerminalControl, TerminalControl.ownsTerminal(s) else { return }
        TerminalControl.terminate(pid: s.pid)
        refresh()
    }

    func launch(tasks: [String], directory: String, model: String?, effort: String?,
                permissionMode: String?, namePrefix: String, continueLast: Bool = false, trustFolder: Bool = false) {
        attempt {
            for (i, task) in tasks.enumerated() {
                let name = namePrefix.isEmpty ? nil : (tasks.count > 1 ? "\(namePrefix)-\(i + 1)" : namePrefix)
                let tty = try TerminalControl.launch(directory: directory, prompt: task, model: model, effort: effort,
                                                     permissionMode: permissionMode, name: name, continueLast: continueLast)
                if trustFolder { answerTrust(tty: tty, folder: directory.isEmpty ? NSHomeDirectory() : directory) }
            }
        }
    }

    // MARK: LM Studio

    /// Whether LM Studio and its local server are up, and what is loaded. Refreshed off the
    /// main thread at most every ten seconds, from the two-second scan.
    var lmStudio = LMStudioStatus()
    /// True while a start or stop is in flight, so the buttons can show progress.
    var lmStudioBusy = false
    /// Model ids opencode is set up to use through LM Studio, for the launcher. Read from
    /// opencode's config with each status check, not on every view update.
    private(set) var lmStudioModels: [String] = []
    @ObservationIgnored private var lastLMStudioCheck = Date.distantPast
    @ObservationIgnored private var checkingLMStudio = false
    @ObservationIgnored private let lmStudioQueue = DispatchQueue(label: "agentdeck.lmstudio", qos: .utility)

    func refreshLMStudio(force: Bool = false) {
        // `lms` is a whole program to start: every ten seconds while an LM Studio session is
        // open, once a minute otherwise. Views that show the status ask for it when they appear.
        let interval: TimeInterval = sessions.contains { $0.provider == .lmStudio } ? 10 : 60
        guard !checkingLMStudio, !lmStudioBusy, force || Date().timeIntervalSince(lastLMStudioCheck) > interval else { return }
        checkingLMStudio = true
        lastLMStudioCheck = Date()
        lmStudioQueue.async {
            let status = LMStudioControl.status()
            let models = LMStudioControl.configuredModels()
            DispatchQueue.main.async {
                self.checkingLMStudio = false
                self.show(status, models: models)
            }
        }
    }

    private func show(_ status: LMStudioStatus, models: [String]) {
        if lmStudio != status { lmStudio = status }
        if lmStudioModels != models { lmStudioModels = models }
    }

    /// Opens LM Studio if it is not running and starts its local server. The server takes a
    /// moment to come up, so its status is checked a few times, for up to about fifteen seconds.
    func startLMStudio() {
        runLMStudio(until: { $0.serverRunning }) { try LMStudioControl.start() }
    }

    /// Stops the local server; the app and any loaded model are left alone.
    func stopLMStudioServer() {
        runLMStudio(until: { !$0.serverRunning }) { try LMStudioControl.stopServer() }
    }

    private func runLMStudio(until done: @escaping (LMStudioStatus) -> Bool, _ work: @escaping () throws -> Void) {
        guard !lmStudioBusy else { return }
        lmStudioBusy = true
        lmStudioQueue.async {
            var message: String?
            do { try work() } catch { message = error.localizedDescription }
            var status = LMStudioControl.status()
            if message == nil {
                for _ in 0..<5 where !done(status) {
                    Thread.sleep(forTimeInterval: 3)
                    status = LMStudioControl.status()
                }
            }
            let models = LMStudioControl.configuredModels()
            DispatchQueue.main.async {
                self.lmStudioBusy = false
                self.lastLMStudioCheck = Date()
                self.errorMessage = message
                self.show(status, models: models)
            }
        }
    }

    /// Opens one iTerm tab per task running opencode on an LM Studio model, or one tab with
    /// no prompt when every task is blank.
    func launchLMStudio(tasks: [String], directory: String, model: String?) {
        let prompts = tasks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // Never left to opencode's own default, which may be a paid provider rather than LM Studio.
        guard let model = model ?? lmStudioModels.first else {
            errorMessage = "opencode has no LM Studio models in its config, so there is nothing to start. Add them under provider.lmstudio in opencode.json."
            return
        }
        attempt {
            for prompt in prompts.isEmpty ? [""] : prompts {
                try TerminalControl.launchOpenCode(directory: directory, prompt: prompt, model: model)
            }
        }
    }
}
