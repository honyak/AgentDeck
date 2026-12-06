import Foundation
import SwiftUI

enum AgentProvider: String, CaseIterable, Identifiable {
    case claude
    case codex
    /// An opencode terminal session whose model is served by LM Studio's local server.
    case lmStudio

    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .lmStudio: "LM Studio"
        }
    }
    /// The command-line agent that runs in the terminal for this provider.
    var cliName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .lmStudio: "opencode"
        }
    }
}

enum AgentState: Equatable {
    case working
    case idle
    case needsYou
    case other(String)

    init(raw: String) {
        let s = raw.lowercased()
        if s == "busy" || s == "working" || s == "running" || s == "shell" {
            self = .working
        } else if s == "idle" || s == "ready" {
            self = .idle
        } else if s.contains("wait") || s.contains("block") || s.contains("permission") || s.contains("input") {
            self = .needsYou
        } else {
            self = .other(raw)
        }
    }

    var label: String {
        switch self {
        case .working: return "Working"
        case .idle: return "Idle"
        case .needsYou: return "Needs you"
        case .other(let s): return s.isEmpty ? "Unknown" : s.capitalized
        }
    }

    var color: Color {
        switch self {
        case .working: return .blue
        case .idle: return .green
        case .needsYou: return .orange
        case .other: return .gray
        }
    }
}

struct FeedItem: Identifiable, Equatable {
    /// `.note` is something that happened to the conversation: compacted, interrupted.
    enum Kind: Equatable { case user, assistant, tool, note }
    let id: String
    let kind: Kind
    let title: String      // tool name for .tool, empty otherwise
    let text: String
    let time: Date?
    /// A tool call whose result came back as an error, or was turned down.
    var failed = false
}

/// The feed as a conversation reads: messages, with each run of tool calls folded into one entry.
enum ChatEntry: Identifiable, Equatable {
    case message(FeedItem)
    case steps([FeedItem])

    var id: String {
        switch self {
        case .message(let item): return item.id
        case .steps(let items): return "steps-\(items.first?.id ?? "")"
        }
    }

    static func entries(_ feed: [FeedItem]) -> [ChatEntry] {
        var out: [ChatEntry] = []
        for item in feed {
            if item.kind == .tool, case .steps(let run)? = out.last {
                out[out.count - 1] = .steps(run + [item])
            } else {
                out.append(item.kind == .tool ? .steps([item]) : .message(item))
            }
        }
        return out
    }

    /// "Bash 3 · Edit 2", most used first.
    static func tally(_ steps: [FeedItem]) -> String {
        var counts: [(name: String, count: Int)] = []
        for step in steps {
            if let i = counts.firstIndex(where: { $0.name == step.title }) { counts[i].count += 1 }
            else { counts.append((step.title, 1)) }
        }
        return counts.sorted { $0.count > $1.count }.prefix(4)
            .map { $0.count > 1 ? "\($0.name) \($0.count)" : $0.name }.joined(separator: " · ")
    }
}

/// Turns the "user" records of a Claude transcript into what a person would call their
/// own messages: slash commands read as typed, harness chatter is dropped.
enum TranscriptText {
    static func user(_ raw: String) -> (kind: FeedItem.Kind, text: String)? {
        let text = removing("system-reminder", from: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        for prefix in ["<local-command", "<task-notification", "<bash-stdout", "<bash-stderr"] where text.hasPrefix(prefix) {
            return nil
        }
        if let name = inner("command-name", in: text) {
            let args = inner("command-args", in: text) ?? ""
            return (.user, (name.hasPrefix("/") ? name : "/" + name) + (args.isEmpty ? "" : " " + args))
        }
        if let command = inner("bash-input", in: text) { return (.user, "! " + command) }
        if text.hasPrefix("[Request interrupted") { return (.note, "Interrupted") }
        return (.user, text)
    }

    /// Claude Code compacts a large chat that has sat idle for this long, just before its
    /// cached context would expire. Observed in transcripts (2.1.311–2.1.332), not documented.
    static let idleCompactAfter: TimeInterval = 55 * 60
    /// The smallest chat seen compacting for idleness was just over this size.
    static let idleCompactMinimumTokens = 200_000

    /// "Compacted after 55m idle · 384k → 20k"
    static func compaction(trigger: String?, before: Int?, after: Int?, idle: TimeInterval?) -> String {
        var why = "Conversation compacted"
        if trigger == "manual" {
            why = "Compacted by you"
        } else if trigger == "auto", let idle {
            // Only the 55-minute mark means idleness. A longer gap is a chat picked up again
            // later, and with no reply in view the reason is not known.
            if abs(idle - idleCompactAfter) <= 180 {
                why = "Compacted after \(Int((idle / 60).rounded()))m idle"
            } else if idle < idleCompactAfter {
                why = "Compacted, context was full"
            }
        }
        guard let before, before > 0 else { return why }
        return "\(why) · \(Format.tokens(before)) → \(after.map { Format.tokens($0) } ?? "?")"
    }

    private static func inner(_ tag: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>"),
              let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
        return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removing(_ tag: String, from text: String) -> String {
        var out = text
        while let open = out.range(of: "<\(tag)>") {
            let end = out.range(of: "</\(tag)>", range: open.upperBound..<out.endIndex)?.upperBound ?? out.endIndex
            out.removeSubrange(open.lowerBound..<end)
        }
        return out
    }
}

struct Subagent: Identifiable, Equatable {
    let id: String
    var description: String
    var agentType: String
    let model: String
    let finished: Bool
    let lastActivity: Date?
    // Counted from the subagent's own transcript.
    var startedAt: Date? = nil
    var usage = TokenUsage()
    var contextTokens = 0
    var toolCalls = 0
    var lastTool: String? = nil

    /// How long it has run, or ran before finishing.
    var duration: TimeInterval? {
        guard let startedAt else { return nil }
        return max(0, ((finished ? lastActivity : nil) ?? Date()).timeIntervalSince(startedAt))
    }
}

/// A multiple-choice question an agent has asked and is still waiting on.
struct PendingQuestion: Equatable {
    struct Option: Equatable, Identifiable {
        let id: Int            // 1-based, the number key that picks it in the terminal
        let label: String
        let detail: String
    }
    struct Item: Equatable, Identifiable {
        let id: Int
        let header: String
        let question: String
        let multiSelect: Bool
        let options: [Option]
    }
    let toolUseId: String
    let items: [Item]

    /// One single-choice question can be answered with one key press. Anything more
    /// involved (several questions, multi-select) is left to the terminal.
    var answerableHere: Bool { items.count == 1 && items[0].multiSelect == false }
}

struct TranscriptInfo: Equatable {
    var question: PendingQuestion?
    var title: String?
    var model: String?
    var effort: String?
    var permissionMode: String?
    var contextTokens: Int?
    var contextWindowTokens: Int?
    var lastPrompt: String?
    var gitBranch: String?
    /// When the agent last wrote anything, from the transcript.
    var lastReplyAt: Date?
    var feed: [FeedItem] = []

    /// The most recent thing the agent did, for the one-line summary in the list.
    var currentActivity: String? {
        guard let last = feed.last(where: { $0.kind == .assistant || $0.kind == .tool }) else { return nil }
        let line = last.kind == .tool ? (last.text.isEmpty ? last.title : "\(last.title): \(last.text)") : last.text
        return line.replacingOccurrences(of: "\n", with: " ")
    }
}

struct AgentSession: Identifiable, Equatable {
    var id: String {
        switch provider {
        case .claude: sessionId
        case .codex: "codex:\(sessionId)"
        case .lmStudio: "lmstudio:\(sessionId)"
        }
    }
    let pid: Int32
    let sessionId: String
    let cwd: String
    var name: String
    let status: String
    let kind: String
    let version: String
    let startedAt: Date
    let statusUpdatedAt: Date
    let tty: String?
    let transcriptPath: String?
    var info: TranscriptInfo
    var subagents: [Subagent]
    var usage = UsageSnapshot()
    var reported: StatusPayload?
    /// Set while Remote Control is on for this session (the id of its claude.ai/code page).
    var remoteControlId: String?
    /// True when the name was chosen by a person (`--name` or `/rename`) rather than made up by Claude Code.
    var nameIsCustom = false
    /// An emoji picked in AgentDeck to tell chats apart. Kept by AgentDeck, not by Claude Code.
    var icon: String?
    var provider: AgentProvider = .claude

    var isLiveTerminal: Bool { pid > 1 && tty != nil }
    var supportsTerminalInput: Bool { isLiveTerminal }
    var supportsTerminalControl: Bool { isLiveTerminal }
    var supportsClaudeCommands: Bool { provider == .claude && isLiveTerminal }
    var codexURL: URL? {
        guard provider == .codex, UUID(uuidString: sessionId) != nil else { return nil }
        return URL(string: "codex://threads/\(sessionId)")
    }

    var remoteControlOn: Bool { remoteControlId != nil }
    var remoteControlURL: URL? { remoteControlId.flatMap { URL(string: "https://claude.ai/code/\($0)") } }

    var state: AgentState { AgentState(raw: status) }
    /// A name the user chose wins over the title Claude Code writes for the chat.
    var plainTitle: String { nameIsCustom ? name : (info.title ?? name) }
    var displayTitle: String { icon.map { "\($0) \(plainTitle)" } ?? plainTitle }
    /// Set in privacy mode so the real folder name stays off screen.
    var cwdLabel: String?
    var shortCwd: String { cwdLabel ?? Format.abbreviatePath(cwd) }
    var runningSubagents: Int { subagents.filter { !$0.finished }.count }

    /// What a working agent is doing right now, for the line at the foot of both conversation
    /// views: "Running Bash", "Writing" or "Thinking". Nil unless it is working.
    var doingNow: String? {
        guard state == .working else { return nil }
        let last = info.feed.last { $0.kind != .note }
        switch last?.kind {
        case .tool: return "Running \(last?.title ?? "a tool")"
        case .assistant: return "Writing"
        default: return "Thinking"
        }
    }

    /// The part of the idle-compaction test that does not depend on the clock, so a view can
    /// decide to keep watching the time.
    var mayIdleCompact: Bool {
        provider == .claude && state == .idle && info.lastReplyAt != nil
            && (info.contextTokens ?? 0) >= TranscriptText.idleCompactMinimumTokens
    }

    /// Minutes until an idle chat of this size has usually been compacted for sitting unused.
    /// Nil when that is not near: a reply resets the clock.
    func idleCompactMinutes(now: Date = Date()) -> Int? {
        guard mayIdleCompact, let last = info.lastReplyAt else { return nil }
        let left = TranscriptText.idleCompactAfter - now.timeIntervalSince(last)
        return left > 0 && left <= 25 * 60 ? max(1, Int((left / 60).rounded(.up))) : nil
    }
}

enum Format {
    static func abbreviatePath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// "claude-fable-5-2" -> "Fable 5.2", "claude-sonnet-4-5-20250929" -> "Sonnet 4.5",
    /// "qwen/qwen3-coder-next" -> "qwen3-coder-next"
    static func modelName(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "—" }
        if isLocalModel(id) { return String(id.split(separator: "/").last ?? Substring(id)) }
        if id.hasPrefix("gpt-") {
            let parts = id.dropFirst(4).split(separator: "-")
            guard let version = parts.first else { return id }
            let suffix = parts.dropFirst().map { $0.capitalized }.joined(separator: " ")
            return "GPT-\(version)" + (suffix.isEmpty ? "" : " \(suffix)")
        }
        if id.hasPrefix("o"), id.dropFirst().first?.isNumber == true { return id }
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        parts.removeAll { $0.count == 8 && Int($0) != nil }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
    }

    /// "/Users/me/repo/Sources/App/View.swift" -> "App/View.swift"
    static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count > 2 ? parts.suffix(2).joined(separator: "/") : abbreviatePath(path)
    }

    /// "now", "4m", "1h 12m"
    static func elapsed(since date: Date, now: Date = Date()) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date))) / 60
        return minutes < 1 ? "now" : minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }

    static func tokens(_ n: Int?) -> String {
        guard let n else { return "—" }
        if n >= 1_000_000_000 { return String(format: "%.2fB", Double(n) / 1_000_000_000) }
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000).replacingOccurrences(of: ".0M", with: "M") }
        if n >= 10_000 { return "\(n / 1_000)k" }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }

    /// A model served on this Mac (by LM Studio): ids carry a publisher prefix such as
    /// "qwen/", and OpenAI's open-weight "gpt-oss" is local, not a Codex model.
    static func isLocalModel(_ id: String) -> Bool {
        id.contains("/") || id.lowercased().hasPrefix("gpt-oss")
    }

    static func modelColor(_ id: String?) -> Color {
        let s = (id ?? "").lowercased()
        if isLocalModel(s) { return .indigo }
        if s.hasPrefix("gpt-") || s.hasPrefix("o3") || s.hasPrefix("o4") { return .teal }
        if s.contains("fable") || s.contains("mythos") { return .purple }
        if s.contains("opus") { return .orange }
        if s.contains("sonnet") { return .blue }
        if s.contains("haiku") { return .teal }
        return .gray
    }

    /// The colour of the model a plan limit is for ("Weekly, Fable"), or nil for a limit on
    /// every model.
    static func modelCapColor(_ title: String) -> Color? {
        let s = title.lowercased()
        return ["fable", "mythos", "opus", "sonnet", "haiku"].first(where: s.contains).map { modelColor($0) }
    }
}

enum Choices {
    static let models = ["fable", "opus", "sonnet", "haiku"]
    static let efforts = ["low", "medium", "high", "xhigh", "max"]
    static let permissionModes = ["auto", "acceptEdits", "plan", "manual"]
}
