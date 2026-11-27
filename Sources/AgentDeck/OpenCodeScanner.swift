import Foundation

/// Live and saved opencode sessions that use LM Studio, from opencode's read-only SQLite store.
/// opencode's schema is private, so optional columns and odd rows are tolerated.
final class OpenCodeSessionScanner {
    private let dataDirectory: URL
    private let configDirectory: URL
    private let cacheDirectory: URL
    private let terminalProcesses: () -> [OpenCodeTerminalProcess]
    private var fingerprint: Fingerprint?
    private var built: [Built] = []
    private var lastSuccessfulScan = Date.distantPast
    private var log: OpenCodeLog?
    private var limits = ModelLimits()

    static let provider = "lmstudio"
    /// Parts and messages larger than this are tool output or attachments; nothing shown needs them.
    private static let maxRowBytes = 256 * 1024
    private static let messageWindow = 40
    private static let partWindow = 200
    private static let feedLimit = 160

    /// - Parameters:
    ///   - dataDirectory: holds `opencode.db` and `log/opencode.log`.
    ///   - configDirectory: holds `opencode.json`.
    ///   - cacheDirectory: holds `models.json`, opencode's copy of the model catalogue.
    init(dataDirectory: String = NSHomeDirectory() + "/.local/share/opencode",
         configDirectory: String = NSHomeDirectory() + "/.config/opencode",
         cacheDirectory: String = NSHomeDirectory() + "/.cache/opencode",
         terminalProcesses: @escaping () -> [OpenCodeTerminalProcess] = OpenCodeProcesses.live) {
        self.dataDirectory = URL(fileURLWithPath: dataDirectory)
        self.configDirectory = URL(fileURLWithPath: configDirectory)
        self.cacheDirectory = URL(fileURLWithPath: cacheDirectory)
        self.terminalProcesses = terminalProcesses
    }

    private var databasePath: String { dataDirectory.appendingPathComponent("opencode.db").path }

    /// Live opencode terminals on an LM Studio model. Called every two seconds on the scan queue.
    func scan() -> [AgentSession] {
        let detected = terminalProcesses()
        let byTTY = Dictionary(grouping: detected, by: \.tty)
        // Input goes to the terminal's foreground job, so a shared TTY is no safe target.
        let processes = detected.filter { byTTY[$0.tty]?.count == 1 }
        guard !processes.isEmpty else {
            fingerprint = nil; built = []; log = nil
            return []
        }
        let now = Date()
        let charting = built.contains { $0.usage.outputLastHour > 0 }
        let stamp = Fingerprint(database: FileStamp(databasePath), wal: FileStamp(databasePath + "-wal"),
                                processes: processes, minute: charting ? Int(now.timeIntervalSince1970 / 60) : nil)
        if stamp != fingerprint {
            if let fresh = load(processes, now: now) {
                built = fresh; fingerprint = stamp; lastSuccessfulScan = now
            } else if now.timeIntervalSince(lastSuccessfulScan) >= 30 {
                built = processes.map(placeholder); fingerprint = nil
            }
        }
        let tail = log ?? OpenCodeLog(path: dataDirectory.appendingPathComponent("log/opencode.log").path)
        log = tail
        tail.update()
        return overlay(built, log: tail, processCount: processes.count)
    }

    /// Saved LM Studio chats for Chat History, newest first. Never adds to the live monitor.
    func history(limit: Int?) -> [AgentSession] {
        if let limit, limit <= 0 { return [] }
        guard FileManager.default.fileExists(atPath: databasePath), let db = CodexDatabase(path: databasePath),
              let select = SessionSelect(db) else { return [] }
        var filters = ["provider = ?"]
        if select.columns.contains("parent_id") { filters.append("parent_id IS NULL") }
        if select.columns.contains("time_archived") { filters.append("time_archived IS NULL") }
        let sql = "SELECT * FROM (\(select.sql)) WHERE \(filters.joined(separator: " AND ")) ORDER BY updated_ms DESC, id"
            + (limit.map { " LIMIT \($0)" } ?? "")
        return (db.query(sql, bindings: [Self.provider]) ?? []).compactMap(Row.init).map { row in
            var info = TranscriptInfo()
            info.title = row.title
            info.model = row.model
            var session = AgentSession(pid: 0, sessionId: row.id, cwd: row.directory, name: row.title ?? "opencode chat",
                status: "saved", kind: "opencode", version: row.version, startedAt: row.created ?? row.updated,
                statusUpdatedAt: row.updated, tty: nil, transcriptPath: nil, info: info, subagents: [])
            session.provider = .lmStudio
            session.usage.main = row.tokens
            return session
        }
    }

    // MARK: matching

    private func load(_ processes: [OpenCodeTerminalProcess], now: Date) -> [Built]? {
        guard FileManager.default.fileExists(atPath: databasePath) else { return processes.map(placeholder) }
        guard let db = CodexDatabase(path: databasePath), let select = SessionSelect(db) else { return nil }
        let hints = Array(Set(processes.compactMap(\.sessionHint))).sorted()
        var hintRows = [String: Row]()
        if !hints.isEmpty {
            let marks = Array(repeating: "?", count: hints.count).joined(separator: ",")
            guard let rows = db.query("SELECT * FROM (\(select.sql)) WHERE id IN (\(marks))", bindings: hints) else { return nil }
            for row in rows.compactMap(Row.init) { hintRows[row.id] = row }
        }
        let folders = Array(Set(processes.flatMap { Self.pathVariants($0.cwd) })).sorted()
        guard !folders.isEmpty else {
            let assigned = Self.assign(processes, hintRows: hintRows, folderRows: [])
            return finish(processes, assigned: assigned, db: db, now: now)
        }
        var filters = ["directory IN (\(Array(repeating: "?", count: folders.count).joined(separator: ",")))"]
        if select.columns.contains("parent_id") { filters.append("parent_id IS NULL") }
        if select.columns.contains("time_archived") { filters.append("time_archived IS NULL") }
        guard let folderRows = db.query("SELECT * FROM (\(select.sql)) WHERE \(filters.joined(separator: " AND ")) ORDER BY updated_ms DESC, id LIMIT 100",
                                        bindings: folders)?.compactMap(Row.init) else { return nil }
        return finish(processes, assigned: Self.assign(processes, hintRows: hintRows, folderRows: folderRows), db: db, now: now)
    }

    private func finish(_ processes: [OpenCodeTerminalProcess], assigned: [Int32: Row], db: CodexDatabase, now: Date) -> [Built]? {
        var result = [Built]()
        for process in processes {
            guard let row = assigned[process.pid] else { result.append(placeholder(process)); continue }
            // A known other provider is not LM Studio's to show; an unknown one stays visible.
            if let provider = row.provider, provider != Self.provider { continue }
            guard let session = build(row, process: process, db: db, now: now) else { return nil }
            result.append(session)
        }
        return result
    }

    /// Which session each terminal has open. opencode records no pid, so this goes by time: a
    /// terminal owns a session created after it started, and the newest terminal chooses first, so
    /// two terminals in one folder are not handed each other's chat just because the other one
    /// wrote last. Only a terminal with nothing of its own falls back to a session it reopened.
    static func assign(_ processes: [OpenCodeTerminalProcess], hintRows: [String: Row], folderRows: [Row]) -> [Int32: Row] {
        var claimed = Set<String>()
        var result = [Int32: Row]()
        var keys = [String: String]()
        func key(_ path: String) -> String {
            if let known = keys[path] { return known }
            let value = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            keys[path] = value
            return value
        }
        func pool(_ process: OpenCodeTerminalProcess) -> [Row] {
            let folder = key(process.cwd)
            return folderRows.filter { !claimed.contains($0.id) && key($0.directory) == folder }
        }
        func claim(_ row: Row?, for process: OpenCodeTerminalProcess) {
            guard let row else { return }
            claimed.insert(row.id)
            result[process.pid] = row
        }
        /// Most recently used of the sessions this terminal could have created itself.
        func own(_ process: OpenCodeTerminalProcess) -> Row? {
            guard let start = process.startedAt else { return nil }
            return pool(process).first { ($0.created ?? .distantPast) >= start }
        }
        let ordered = processes.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
        for process in ordered {
            if let hint = process.sessionHint, let row = hintRows[hint], !claimed.contains(hint) {
                // `/new` in the TUI leaves the command line naming the old session.
                claim(own(process) ?? row, for: process)
            } else {
                claim(own(process), for: process)
            }
        }
        for process in ordered where result[process.pid] == nil {
            if process.continued {
                claim(pool(process).first, for: process)
            } else if let start = process.startedAt {
                claim(pool(process).first { $0.updated >= start }, for: process)
            }
        }
        return result
    }

    /// Spellings opencode may have stored for the folder a process reports.
    static func pathVariants(_ path: String) -> [String] {
        guard !path.isEmpty else { return [] }
        let url = URL(fileURLWithPath: path)
        var variants = [path, url.standardizedFileURL.path, url.standardizedFileURL.resolvingSymlinksInPath().path]
        if path.hasPrefix("/private/") { variants.append(String(path.dropFirst("/private".count))) }
        return Array(Set(variants))
    }

    private func placeholder(_ process: OpenCodeTerminalProcess) -> Built {
        let folder = URL(fileURLWithPath: process.cwd).lastPathComponent
        return Built(pid: process.pid, sessionId: "terminal-\(process.pid)", cwd: process.cwd, tty: process.tty,
                     name: process.cwd.isEmpty || folder.isEmpty ? "opencode" : "opencode · \(folder)",
                     status: "unknown", version: "", startedAt: process.startedAt ?? Date(),
                     statusUpdatedAt: process.startedAt ?? .distantPast, lastWrite: .distantPast,
                     info: TranscriptInfo(), subagents: [], usage: UsageSnapshot(), childIDs: [], placeholder: true)
    }

    // MARK: one session

    private func build(_ row: Row, process: OpenCodeTerminalProcess, db: CodexDatabase, now: Date) -> Built? {
        guard let messages = messages(row.id, db: db) else { return nil }
        let parts = parts(messages.map(\.id), db: db)
        let feed = Self.feed(messages: messages, parts: parts)
        let lastAssistant = messages.last { $0.role == "assistant" }
        var info = TranscriptInfo()
        info.title = row.title
        info.model = lastAssistant?.modelID ?? row.model
        info.effort = lastAssistant?.variant
        info.contextTokens = messages.last { $0.role == "assistant" && $0.completed != nil && $0.contextTokens > 0 }?.contextTokens
        info.contextWindowTokens = info.model.flatMap { limits.context(for: $0, config: configDirectory, cache: cacheDirectory) }
        info.lastReplyAt = lastAssistant.map { $0.completed ?? $0.created }
        info.feed = Array(feed.suffix(Self.feedLimit))
        info.lastPrompt = feed.last { $0.kind == .user }?.text
        let lastWrite = ([row.updated] + messages.map(\.updated) + parts.map(\.updated)).max() ?? row.updated

        var usage = UsageSnapshot()
        usage.main = row.tokens
        usage.main.messages = Int(db.rows("SELECT COUNT(*) AS count FROM message WHERE session_id = ? AND instr(data, '\"role\":\"assistant\"') > 0",
                                          bindings: [row.id]).first?["count"] ?? "") ?? messages.filter { $0.role == "assistant" }.count
        usage.tools = Self.toolCounts(db: db, session: row.id, window: 1000)
        var minutes = Self.outputMinutes(db: db, session: row.id, now: now)
        let children = subagents(of: row.id, process: process, db: db, now: now, minutes: &minutes)
        usage.subagents = children.reduce(TokenUsage()) { $0 + $1.usage }
        let nowMinute = Int(now.timeIntervalSince1970 / 60)
        usage.perMinuteOutput = ((nowMinute - 59)...nowMinute).map { minutes[$0] ?? 0 }

        let status = Self.status(messages: messages, parts: parts, processStart: process.startedAt)
        return Built(pid: process.pid, sessionId: row.id, cwd: row.directory, tty: process.tty,
                     name: row.title ?? "opencode chat", status: status, version: row.version,
                     startedAt: process.startedAt ?? row.created ?? row.updated, statusUpdatedAt: lastWrite,
                     lastWrite: max(lastWrite, children.compactMap(\.lastActivity).max() ?? .distantPast),
                     info: info, subagents: children, usage: usage,
                     childIDs: Set(children.map(\.id)), placeholder: false)
    }

    /// "working" while a reply is still being written or a tool call is due, "idle" once it ends.
    /// Unfinished work from before this process started belongs to a process that has gone.
    static func status(messages: [Message], parts: [Part], processStart: Date?) -> String {
        guard let last = messages.last else { return "idle" }
        let start = processStart ?? .distantPast
        let lastAssistant = messages.last { $0.role == "assistant" }
        if last.role == "user" {
            // A message queued during a reply that then failed is not picked up: opencode stops on errors.
            let failedAfter = lastAssistant.map { $0.errorName != nil && ($0.completed ?? .distantPast) >= last.created } ?? false
            return last.created >= start && !failedAfter ? "working" : "idle"
        }
        guard let lastAssistant, lastAssistant.created >= start else { return "idle" }
        if lastAssistant.errorName != nil { return "idle" }
        if lastAssistant.completed == nil || lastAssistant.finish == "tool-calls" { return "working" }
        let open = parts.contains { $0.messageID == lastAssistant.id && $0.type == "tool" && ["pending", "running"].contains($0.toolStatus ?? "") }
        return open ? "working" : "idle"
    }

    private func messages(_ session: String, db: CodexDatabase) -> [Message]? {
        let columns = db.columns("message")
        guard columns.isSuperset(of: ["id", "session_id", "data"]) else { return [] }
        let sql = """
            SELECT id, \(Self.timeColumns(columns)),
            CASE WHEN length(CAST(data AS BLOB)) <= \(Self.maxRowBytes) THEN data END AS data
            FROM message WHERE session_id = ? ORDER BY \(Self.newestFirst(columns)) LIMIT \(Self.messageWindow)
            """
        return db.query(sql, bindings: [session]).map { Array($0.compactMap(Message.init).reversed()) }
    }

    private static func timeColumns(_ columns: Set<String>) -> String {
        ["time_created", "time_updated"].map { columns.contains($0) ? $0 : "NULL AS \($0)" }.joined(separator: ", ")
    }

    private static func newestFirst(_ columns: Set<String>) -> String {
        columns.contains("time_created") ? "time_created DESC, id DESC" : "rowid DESC"
    }

    private func parts(_ messageIDs: [String], db: CodexDatabase) -> [Part] {
        let columns = db.columns("part")
        guard !messageIDs.isEmpty, columns.isSuperset(of: ["id", "message_id", "data"]) else { return [] }
        // Tool output and file bodies are cut in SQLite so they are never decoded here.
        let sql = """
            SELECT id, message_id, \(Self.timeColumns(columns)),
            CASE WHEN length(CAST(data AS BLOB)) <= \(Self.maxRowBytes) AND json_valid(data)
            THEN json_remove(data, '$.state.output', '$.state.metadata', '$.state.attachments', '$.state.input.content',
                '$.state.input.oldString', '$.state.input.newString', '$.state.input.patchText', '$.url', '$.source') END AS data
            FROM part WHERE message_id IN (\(Array(repeating: "?", count: messageIDs.count).joined(separator: ",")))
            ORDER BY \(Self.newestFirst(columns)) LIMIT \(Self.partWindow)
            """
        let order = Dictionary(messageIDs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return db.rows(sql, bindings: messageIDs).compactMap(Part.init).sorted {
            let a = order[$0.messageID] ?? 0, b = order[$1.messageID] ?? 0
            if a != b { return a < b }
            return $0.created != $1.created ? $0.created < $1.created : $0.id < $1.id
        }
    }

    /// Tool names from the newest parts. opencode writes `{"type":"tool","tool":…` first, so no JSON is decoded.
    static func toolCounts(db: CodexDatabase, session: String, window: Int) -> [ToolCount] {
        let rows = db.rows("""
            SELECT substr(head, instr(head, '"tool":"') + 8, 80) AS tool FROM (
                SELECT substr(data, 1, 300) AS head FROM part WHERE session_id = ? ORDER BY time_created DESC, id DESC LIMIT \(window)
            ) WHERE instr(head, '"type":"tool"') > 0 AND instr(head, '"tool":"') > 0
            """, bindings: [session])
        var counts = [String: Int]()
        for row in rows {
            guard let raw = row["tool"], let end = raw.firstIndex(of: "\"") else { continue }
            let name = String(raw[..<end])
            if !name.isEmpty { counts[toolName(name), default: 0] += 1 }
        }
        return counts.map { ToolCount(name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// Output (with reasoning) per minute since the epoch, from step-finish parts of the last hour.
    static func outputMinutes(db: CodexDatabase, session: String, now: Date) -> [Int: Int] {
        let cutoff = String(Int64((now.timeIntervalSince1970 - 3600) * 1000))
        let rows = db.rows("""
            SELECT time_created,
            CASE WHEN json_valid(data) THEN COALESCE(json_extract(data, '$.tokens.output'), 0) + COALESCE(json_extract(data, '$.tokens.reasoning'), 0) END AS output
            FROM part WHERE session_id = ? AND time_created >= ? AND length(CAST(data AS BLOB)) <= 4096
            AND instr(data, '"type":"step-finish"') > 0 LIMIT 2000
            """, bindings: [session, cutoff])
        var minutes = [Int: Int]()
        for row in rows {
            guard let time = milliseconds(row["time_created"]), let output = row["output"].flatMap(Double.init), output > 0 else { continue }
            minutes[Int(time.timeIntervalSince1970 / 60), default: 0] += Int(output)
        }
        return minutes
    }

    private func subagents(of session: String, process: OpenCodeTerminalProcess, db: CodexDatabase, now: Date,
                           minutes: inout [Int: Int]) -> [Subagent] {
        guard let select = SessionSelect(db), select.columns.contains("parent_id") else { return [] }
        let rows = db.rows("SELECT * FROM (\(select.sql)) WHERE parent_id = ? ORDER BY updated_ms DESC, id LIMIT 20",
                           bindings: [session]).compactMap(Row.init)
        let start = process.startedAt ?? .distantPast
        var out = rows.map { row -> Subagent in
            let last = Array((messages(row.id, db: db) ?? []).reversed())
            let unfinished = last.first.map { $0.role == "user" || ($0.completed == nil && $0.errorName == nil) } ?? false
            let running = unfinished && (row.created ?? row.updated) >= start && now.timeIntervalSince(row.updated) < 10 * 60
            if now.timeIntervalSince(row.updated) < 3600 {
                for (minute, output) in Self.outputMinutes(db: db, session: row.id, now: now) { minutes[minute, default: 0] += output }
            }
            let tools = Self.toolCounts(db: db, session: row.id, window: Self.partWindow)
            let lastTool = db.rows("""
                SELECT substr(head, instr(head, '"tool":"') + 8, 80) AS tool FROM (
                    SELECT substr(data, 1, 300) AS head FROM part WHERE session_id = ? ORDER BY time_created DESC, id DESC LIMIT 40
                ) WHERE instr(head, '"type":"tool"') > 0 AND instr(head, '"tool":"') > 0 LIMIT 1
                """, bindings: [row.id]).first?["tool"].flatMap { raw in raw.firstIndex(of: "\"").map { Self.toolName(String(raw[..<$0])) } }
            var sub = Subagent(id: row.id, description: row.title ?? "Subagent", agentType: row.agent ?? "",
                               model: last.first { $0.role == "assistant" }?.modelID ?? row.model ?? "",
                               finished: !running, lastActivity: row.updated)
            sub.startedAt = row.created
            sub.usage = row.tokens
            sub.contextTokens = last.first { $0.role == "assistant" && $0.contextTokens > 0 }?.contextTokens ?? 0
            sub.toolCalls = tools.reduce(0) { $0 + $1.count }
            sub.lastTool = lastTool
            return sub
        }
        out.sort {
            if $0.finished != $1.finished { return !$0.finished }
            return ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast)
        }
        return out
    }

    // MARK: feed

    static func feed(messages: [Message], parts: [Part]) -> [FeedItem] {
        let byMessage = Dictionary(grouping: parts, by: \.messageID)
        var feed = [FeedItem]()
        for message in messages {
            for part in byMessage[message.id] ?? [] {
                switch part.type {
                case "text":
                    guard !part.synthetic, let text = part.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                    feed.append(FeedItem(id: part.id, kind: message.role == "user" ? .user : .assistant, title: "",
                                         text: clip(text, 20_000), time: part.created))
                case "tool":
                    var item = FeedItem(id: part.id, kind: .tool, title: toolName(part.tool ?? "tool"),
                                        text: toolSummary(part.input, title: part.toolTitle), time: part.created)
                    item.failed = part.toolStatus == "error"
                    feed.append(item)
                default:
                    break
                }
            }
            if let error = message.errorName {
                // Notes are shown in Privacy Mode, so only the error's kind is kept: its message can
                // quote paths and prompt text.
                let text = error == "MessageAbortedError" ? "Interrupted"
                    : "Stopped: " + String(error.filter { $0.isLetter || $0.isNumber }.prefix(60))
                feed.append(FeedItem(id: "\(message.id)-error", kind: .note, title: "", text: text, time: message.completed ?? message.updated))
            }
        }
        return feed
    }

    /// opencode's own tools read like Claude Code's; MCP tools (`server_tool`) keep their names.
    static func toolName(_ raw: String) -> String {
        let known = ["bash": "Bash", "edit": "Edit", "write": "Write", "read": "Read", "grep": "Grep", "glob": "Glob",
                     "list": "List", "ls": "List", "patch": "Patch", "apply_patch": "Patch", "multiedit": "MultiEdit",
                     "task": "Task", "webfetch": "WebFetch", "websearch": "WebSearch", "codesearch": "CodeSearch",
                     "todowrite": "TodoWrite", "todoread": "TodoRead", "skill": "Skill", "question": "Question",
                     "lsp": "LSP", "invalid": "Invalid"]
        return known[raw] ?? raw
    }

    static func toolSummary(_ input: [String: Any], title: String?) -> String {
        for key in ["description", "command", "filePath", "file_path", "pattern", "query", "url", "name", "path", "prompt"] {
            guard let value = input[key] as? String, !value.isEmpty else { continue }
            if ["filePath", "file_path", "path"].contains(key), value.hasPrefix("/") { return Format.shortPath(value) }
            return clip(value.replacingOccurrences(of: "\n", with: " "), 200)
        }
        if let title, !title.isEmpty { return clip(title.replacingOccurrences(of: "\n", with: " "), 200) }
        let first = input.keys.sorted().lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty }
        return first.map { clip($0.replacingOccurrences(of: "\n", with: " "), 200) } ?? ""
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    // MARK: permission prompts

    /// Permission prompts are only in the log. One counts while it is newer than the session's last
    /// database write: answering it lets the tool run, which writes again.
    /// A prompt that cannot be tied to a session is only believed when one opencode terminal is open.
    private func overlay(_ built: [Built], log: OpenCodeLog, processCount: Int) -> [AgentSession] {
        built.map { item in
            guard item.status == "working" else { return item.session(status: item.status) }
            let asked = ([item.sessionId] + item.childIDs).compactMap { log.asking[$0] }.max()
                ?? (processCount == 1 ? log.unattributedAsking : nil)
            return item.session(status: (asked ?? .distantPast) > item.lastWrite ? "waiting" : "working")
        }
    }

    // MARK: rows

    private struct Fingerprint: Equatable {
        let database: FileStamp?
        let wal: FileStamp?
        let processes: [OpenCodeTerminalProcess]
        let minute: Int?
    }

    struct FileStamp: Equatable {
        let size: UInt64
        let modified: Date
        init?(_ path: String) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = (attributes[.size] as? NSNumber)?.uint64Value,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.size = size
            self.modified = modified
        }
    }

    /// A session as read from the database, before the log decides whether it is waiting.
    private struct Built {
        let pid: Int32
        let sessionId: String
        let cwd: String
        let tty: String
        let name: String
        let status: String
        let version: String
        let startedAt: Date
        let statusUpdatedAt: Date
        let lastWrite: Date
        let info: TranscriptInfo
        let subagents: [Subagent]
        let usage: UsageSnapshot
        let childIDs: Set<String>
        let placeholder: Bool

        func session(status: String) -> AgentSession {
            var session = AgentSession(pid: pid, sessionId: sessionId, cwd: cwd, name: name, status: status, kind: "opencode",
                version: version, startedAt: startedAt, statusUpdatedAt: statusUpdatedAt, tty: tty,
                transcriptPath: nil, info: info, subagents: subagents)
            session.usage = usage
            session.provider = .lmStudio
            return session
        }
    }

    /// The `session` columns this build of opencode has, with defaults for any it lacks.
    private struct SessionSelect {
        let columns: Set<String>
        let sql: String

        init?(_ db: CodexDatabase) {
            let columns = db.columns("session")
            guard columns.isSuperset(of: ["id", "directory"]) else { return nil }
            let message = db.columns("message")
            func field(_ name: String, _ fallback: String = "NULL") -> String { columns.contains(name) ? "s.\(name)" : fallback }
            func latest(_ paths: String) -> String {
                guard message.isSuperset(of: ["session_id", "data"]) else { return "NULL" }
                let order = message.contains("time_created") ? "m.time_created DESC, m.rowid DESC" : "m.rowid DESC"
                return "(SELECT CASE WHEN json_valid(m.data) THEN COALESCE(\(paths)) END FROM message m WHERE m.session_id = s.id ORDER BY \(order) LIMIT 1)"
            }
            let model = field("model")
            let provider = "COALESCE(CASE WHEN json_valid(\(model)) THEN json_extract(\(model), '$.providerID') END, "
                + latest("json_extract(m.data, '$.providerID'), json_extract(m.data, '$.model.providerID')") + ")"
            let modelID = "COALESCE(CASE WHEN json_valid(\(model)) THEN json_extract(\(model), '$.id') END, "
                + latest("json_extract(m.data, '$.modelID'), json_extract(m.data, '$.model.modelID')") + ")"
            let updated = field("time_updated", field("time_created", "0"))
            self.columns = columns
            sql = """
                SELECT s.id AS id, s.directory AS directory, \(field("parent_id")) AS parent_id, \(field("time_archived")) AS time_archived,
                \(field("title")) AS title, \(field("version", "''")) AS version, \(field("agent")) AS agent,
                \(field("time_created")) AS created_ms, \(updated) AS updated_ms,
                \(field("tokens_input", "0")) AS tokens_input, \(field("tokens_output", "0")) AS tokens_output,
                \(field("tokens_reasoning", "0")) AS tokens_reasoning, \(field("tokens_cache_read", "0")) AS tokens_cache_read,
                \(field("tokens_cache_write", "0")) AS tokens_cache_write,
                \(provider) AS provider, \(modelID) AS model_id
                FROM session s
                """
        }
    }

    struct Row {
        let id: String
        let directory: String
        let title: String?
        let version: String
        let agent: String?
        let model: String?
        let provider: String?
        let created: Date?
        let updated: Date
        let tokens: TokenUsage

        init?(_ row: [String: String]) {
            guard let id = row["id"], !id.isEmpty, let directory = row["directory"], directory.hasPrefix("/") else { return nil }
            self.id = id
            self.directory = directory
            title = row["title"].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            version = row["version"] ?? ""
            agent = row["agent"]
            model = row["model_id"].flatMap { $0.isEmpty ? nil : $0 }
            provider = row["provider"].flatMap { $0.isEmpty ? nil : $0 }
            created = milliseconds(row["created_ms"])
            updated = milliseconds(row["updated_ms"]) ?? created ?? .distantPast
            func count(_ key: String) -> Int { row[key].flatMap(Double.init).map { max(0, Int($0)) } ?? 0 }
            // opencode counts reasoning apart from output; both are tokens the model wrote.
            tokens = TokenUsage(input: count("tokens_input"), output: count("tokens_output") + count("tokens_reasoning"),
                                cacheRead: count("tokens_cache_read"), cacheWrite: count("tokens_cache_write"))
        }
    }

    struct Message {
        let id: String
        let created: Date
        let updated: Date
        let role: String
        let completed: Date?
        let finish: String?
        let errorName: String?
        let errorMessage: String?
        let modelID: String?
        let variant: String?
        /// What opencode shows as context: everything the last request read and wrote.
        let contextTokens: Int

        init?(_ row: [String: String]) {
            guard let id = row["id"], let text = row["data"],
                  let data = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let role = data["role"] as? String else { return nil }
            let time = data["time"] as? [String: Any]
            self.id = id
            self.role = role
            created = milliseconds(row["time_created"]) ?? number(time?["created"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? .distantPast
            updated = milliseconds(row["time_updated"]) ?? created
            completed = number(time?["completed"]).map { Date(timeIntervalSince1970: $0 / 1000) }
            finish = data["finish"] as? String
            let error = data["error"] as? [String: Any]
            errorName = error.map { $0["name"] as? String ?? "Error" }
            errorMessage = (error?["data"] as? [String: Any])?["message"] as? String
            modelID = data["modelID"] as? String ?? (data["model"] as? [String: Any])?["modelID"] as? String
            variant = data["variant"] as? String
            let tokens = data["tokens"] as? [String: Any] ?? [:]
            let cache = tokens["cache"] as? [String: Any] ?? [:]
            let sum = ["input", "output", "reasoning"].compactMap { number(tokens[$0]) }.reduce(0, +)
                + ["read", "write"].compactMap { number(cache[$0]) }.reduce(0, +)
            contextTokens = Int(number(tokens["total"]) ?? sum)
        }
    }

    struct Part {
        let id: String
        let messageID: String
        let created: Date
        let updated: Date
        let type: String
        let text: String?
        let synthetic: Bool
        let tool: String?
        let toolStatus: String?
        let toolTitle: String?
        let input: [String: Any]

        init?(_ row: [String: String]) {
            guard let id = row["id"], let messageID = row["message_id"], let text = row["data"],
                  let data = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let type = data["type"] as? String else { return nil }
            self.id = id
            self.messageID = messageID
            self.type = type
            created = milliseconds(row["time_created"]) ?? .distantPast
            updated = milliseconds(row["time_updated"]) ?? created
            self.text = data["text"] as? String
            synthetic = data["synthetic"] as? Bool == true || data["ignored"] as? Bool == true
            tool = data["tool"] as? String
            let state = data["state"] as? [String: Any]
            toolStatus = state?["status"] as? String
            toolTitle = state?["title"] as? String
            input = state?["input"] as? [String: Any] ?? [:]
        }
    }

    /// Context sizes for LM Studio models from opencode's config, then its model catalogue.
    private struct ModelLimits {
        private var configStamp: FileStamp?
        private var cacheStamp: FileStamp?
        private var configLimits: [String: Int] = [:]
        private var cacheLimits: [String: Int] = [:]

        mutating func context(for model: String, config: URL, cache: URL) -> Int? {
            let configPath = config.appendingPathComponent("opencode.json").path
            let cachePath = cache.appendingPathComponent("models.json").path
            let configNow = FileStamp(configPath), cacheNow = FileStamp(cachePath)
            if configNow != configStamp {
                configStamp = configNow
                configLimits = Self.limits(configPath, maxBytes: 1 << 20) { ($0["provider"] as? [String: Any])?[OpenCodeSessionScanner.provider] }
            }
            if cacheNow != cacheStamp {
                cacheStamp = cacheNow
                cacheLimits = Self.limits(cachePath, maxBytes: 32 << 20) { $0[OpenCodeSessionScanner.provider] }
            }
            return configLimits[model] ?? cacheLimits[model]
        }

        private static func limits(_ path: String, maxBytes: UInt64, provider: ([String: Any]) -> Any?) -> [String: Int] {
            guard let stamp = FileStamp(path), stamp.size <= maxBytes,
                  let data = FileManager.default.contents(atPath: path),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = (provider(root) as? [String: Any])?["models"] as? [String: Any] else { return [:] }
            var out = [String: Int]()
            for (id, value) in models {
                if let context = number(((value as? [String: Any])?["limit"] as? [String: Any])?["context"]), context > 0 {
                    out[id] = Int(context)
                }
            }
            return out
        }
    }
}

/// Tails opencode's shared log for permission prompts, which the database does not record.
/// A prompt line names no session, but every line carries the process's `run=` id and the
/// lines around it name the session that process is working on.
final class OpenCodeLog {
    let path: String
    /// Newest permission prompt per session id.
    private(set) var asking: [String: Date] = [:]
    /// Newest prompt from a process whose session has not been seen yet.
    private(set) var unattributedAsking: Date?
    private var offset: UInt64?
    private var carry = Data()
    private var dropPartialLine = false
    private var sessionByRun: [String: String] = [:]
    static let startWindow: UInt64 = 256 * 1024
    private static let maxRead: UInt64 = 4 << 20

    init(path: String) { self.path = path }

    func update() {
        guard let stamp = OpenCodeSessionScanner.FileStamp(path) else { return }
        let size = stamp.size
        if let offset, size < offset { reset() }
        // Start near the end, and jump there again rather than replay a large backlog.
        if offset == nil || size - (offset ?? 0) > Self.maxRead {
            offset = size > Self.startWindow ? size - Self.startWindow : 0
            carry = Data()
            dropPartialLine = (offset ?? 0) > 0
        }
        guard let start = offset, size > start, let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: start)
        guard let chunk = try? handle.read(upToCount: Int(size - start)), !chunk.isEmpty else { return }
        offset = start + UInt64(chunk.count)
        carry.append(chunk)
        guard let lastNewline = carry.lastIndex(of: 10) else { return }
        var lines = carry[carry.startIndex..<lastNewline].split(separator: 10, omittingEmptySubsequences: false)
        if dropPartialLine, !lines.isEmpty { lines.removeFirst(); dropPartialLine = false }
        for line in lines { process(line) }
        carry = Data(carry[carry.index(after: lastNewline)...])
        if carry.count > 1 << 20 { carry = Data() }
        if sessionByRun.count > 256 { sessionByRun = [:] }
        if asking.count > 256 { asking = asking.filter { Date().timeIntervalSince($0.value) < 3600 } }
    }

    private func reset() {
        offset = nil
        carry = Data()
        dropPartialLine = false
        sessionByRun = [:]
        asking = [:]
        unattributedAsking = nil
    }

    private static let sessionKeys = [Data("session.id=".utf8), Data("sessionID=".utf8)]
    private static let askingKey = Data("message=asking ".utf8)

    private func process(_ line: Data) {
        guard line.count < 64 * 1024 else { return }
        let isAsking = line.range(of: Self.askingKey) != nil
        guard isAsking || Self.sessionKeys.contains(where: { line.range(of: $0) != nil }) else { return }
        let fields = Self.fields(String(decoding: line, as: UTF8.self))
        guard let run = fields["run"] else { return }
        if let session = fields["session.id"] ?? fields["sessionID"], OpenCodeProcesses.isSessionID(session) {
            sessionByRun[run] = session
        }
        guard isAsking, fields["message"] == "asking", let time = fields["timestamp"].flatMap(Self.date) else { return }
        if let session = sessionByRun[run] {
            asking[session] = max(asking[session] ?? .distantPast, time)
        } else {
            unattributedAsking = max(unattributedAsking ?? .distantPast, time)
        }
    }

    /// logfmt: `key=value` or `key="quoted value"`, separated by spaces.
    static func fields(_ line: String) -> [String: String] {
        var out = [String: String]()
        var index = line.startIndex
        while index < line.endIndex {
            while index < line.endIndex, line[index] == " " { index = line.index(after: index) }
            guard let equals = line[index...].firstIndex(where: { $0 == "=" || $0 == " " }), line[equals] == "=" else {
                index = line[index...].firstIndex(of: " ") ?? line.endIndex
                continue
            }
            let key = String(line[index..<equals])
            var cursor = line.index(after: equals)
            var value = ""
            if cursor < line.endIndex, line[cursor] == "\"" {
                cursor = line.index(after: cursor)
                while cursor < line.endIndex, line[cursor] != "\"" {
                    if line[cursor] == "\\", line.index(after: cursor) < line.endIndex { cursor = line.index(after: cursor) }
                    value.append(line[cursor])
                    cursor = line.index(after: cursor)
                }
                if cursor < line.endIndex { cursor = line.index(after: cursor) }
            } else {
                let end = line[cursor...].firstIndex(of: " ") ?? line.endIndex
                value = String(line[cursor..<end])
                cursor = end
            }
            if out[key] == nil { out[key] = value }
            index = cursor
        }
        return out
    }

    private static func date(_ value: String) -> Date? { fractional.date(from: value) ?? plain.date(from: value) }
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return formatter
    }()
    private static let plain = ISO8601DateFormatter()
}

private func number(_ value: Any?) -> Double? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
    return value.doubleValue
}

private func milliseconds(_ value: String?) -> Date? {
    value.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) }
}
