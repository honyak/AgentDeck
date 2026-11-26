import Foundation
import CSQLite

/// Reads Codex's local index and projections without connecting to its app server or API.
/// The database schema is private, so optional columns and missing projections are tolerated.
final class CodexSessionScanner {
    static let chatLimit = 100
    private let directory: URL
    private let terminalProcesses: () -> [CodexTerminalProcess]
    private var rolloutCache: [String: RolloutSnapshot] = [:]
    private var lastSessions: [AgentSession] = []
    private var lastSuccessfulScan = Date.distantPast
    private static let activityGrace: TimeInterval = 10 * 60

    init(codexDirectory: String = NSHomeDirectory() + "/.codex", terminalProcesses: @escaping () -> [CodexTerminalProcess] = CodexProcesses.live) {
        directory = URL(fileURLWithPath: codexDirectory, isDirectory: true)
        self.terminalProcesses = terminalProcesses
    }

    func scan() -> [AgentSession] {
        let detected = terminalProcesses()
        let byTTY = Dictionary(grouping: detected, by: \.tty)
        // Input is delivered to the terminal's foreground job. A shared TTY is
        // not a safe independent control target, even if UUIDs differ.
        let processes = detected.filter { byTTY[$0.tty]?.count == 1 }
        guard !processes.isEmpty else { lastSessions = []; return [] }
        let candidateIDs = Set(processes.flatMap(\.candidateSessionIDs))
        let roots = candidateIDs.isEmpty ? Set<String>() : Set(load(sessionIDs: candidateIDs, limit: nil, enrich: false).map(\.sessionId))
        var mapped = [String: [CodexTerminalProcess]]()
        for process in processes {
            let matches = process.candidateSessionIDs.intersection(roots)
            guard matches.count == 1, let id = matches.first else { continue }
            mapped[id, default: []].append(process)
        }
        let unique = mapped.compactMapValues { $0.count == 1 ? $0.first : nil }
        let mappedSessions = unique.isEmpty ? [] : load(sessionIDs: Set(unique.keys), limit: nil, enrich: true, terminals: unique)
            .filter { unique[$0.sessionId]?.pid == $0.pid && unique[$0.sessionId]?.tty == $0.tty }
        let mappedPIDs = Set(mappedSessions.map(\.pid))
        let unmapped = processes.filter { !mappedPIDs.contains($0.pid) }.map { process -> AgentSession in
            let folder = URL(fileURLWithPath: process.cwd).lastPathComponent
            let name = process.cwd.isEmpty || folder.isEmpty ? "Codex CLI" : "Codex · \(folder)"
            var session = AgentSession(pid: process.pid, sessionId: "terminal-\(process.pid)", cwd: process.cwd,
                name: name, status: "unknown", kind: "codex", version: "",
                startedAt: process.startedAt ?? Date(), statusUpdatedAt: process.startedAt ?? .distantPast,
                tty: process.tty, transcriptPath: nil, info: TranscriptInfo(), subagents: [])
            session.provider = .codex
            return session
        }
        return mappedSessions + unmapped
    }

    /// Lightweight history is deliberately separate from the live terminal monitor.
    /// Pass nil to load every indexed root chat; no transcripts are decoded here.
    func history(limit: Int? = 500) -> [AgentSession] {
        load(sessionIDs: nil, limit: limit, enrich: false)
    }

    private func load(sessionIDs: Set<String>?, limit: Int?, enrich: Bool,
                      terminals: [String: CodexTerminalProcess] = [:]) -> [AgentSession] {
        guard let path = database("state_"), let metadata = CodexDatabase(path: path) else { return recentSessions() }
        let columns = metadata.columns("threads")
        guard columns.contains("id"), columns.contains("cwd") else { return recentSessions() }
        func field(_ name: String, _ fallback: String = "NULL") -> String { columns.contains(name) ? name : fallback }
        let title = "COALESCE(NULLIF(TRIM(\(field("name"))), ''), NULLIF(TRIM(\(field("title"))), ''), 'Codex chat')"
        let updated = "COALESCE(\(field("updated_at_ms")), \(field("updated_at", "0")) * 1000)"
        let created = "COALESCE(\(field("created_at_ms")), \(field("created_at", "0")) * 1000)"
        let recency = "COALESCE(NULLIF(\(field("recency_at_ms", "0")), 0), \(updated))"
        var filters = [String]()
        if columns.contains("archived") { filters.append("archived = 0") }
        if columns.contains("agent_path") { filters.append("(agent_path IS NULL OR agent_path = '' OR agent_path = '/root')") }
        if columns.contains("attached_thread_parent_id") { filters.append("attached_thread_parent_id IS NULL") }
        if columns.contains("source") {
            filters.append("source IN ('cli', 'vscode', '{\"custom\":\"atlas\"}', '{\"custom\":\"chatgpt\"}')")
        }
        let selectedIDs = sessionIDs.map { $0.sorted() } ?? []
        if sessionIDs != nil {
            guard !selectedIDs.isEmpty else { return [] }
            filters.append("id IN (\(Array(repeating: "?", count: selectedIDs.count).joined(separator: ",")))")
        }
        let sql = """
            SELECT id, cwd, \(title) AS display_title, \(created) AS created_ms,
            \(updated) AS updated_ms, \(recency) AS recency_ms,
            \(field("rollout_path")) AS rollout_path, \(field("model")) AS model,
            \(field("reasoning_effort")) AS reasoning_effort, \(field("git_branch")) AS git_branch,
            \(field("cli_version", "''")) AS cli_version
            FROM threads \(filters.isEmpty ? "" : "WHERE " + filters.joined(separator: " AND "))
            ORDER BY recency_ms DESC \(limit.map { "LIMIT \(max(0, $0))" } ?? "")
            """
        let history = enrich ? database("thread_history_").flatMap { CodexDatabase(path: $0) } : nil
        let historyColumns = history?.columns("thread_items") ?? []
        let hasTurns = history?.columns("thread_turns").contains("thread_id") == true
        guard let rows = metadata.query(sql, bindings: selectedIDs) else { return recentSessions() }
        let now = Date()
        var retainedPaths = Set<String>()
        let sessions = rows.compactMap { row -> AgentSession? in
            guard let id = row["id"], !id.isEmpty, let cwd = row["cwd"] else { return nil }
            let path = row["rollout_path"]
            if let path { retainedPaths.insert(path) }
            let rollout = enrich ? (path.map(readRollout) ?? RolloutSnapshot()) : RolloutSnapshot()
            var info = TranscriptInfo()
            info.title = row["display_title"]
            info.model = nonempty(row["model"]) ?? rollout.model
            info.effort = nonempty(row["reasoning_effort"]) ?? rollout.effort
            info.gitBranch = nonempty(row["git_branch"])
            info.permissionMode = rollout.permissionMode
            info.contextTokens = rollout.contextTokens
            info.contextWindowTokens = rollout.contextWindow

            let turn = hasTurns ? history?.rows("SELECT status, started_at, completed_at FROM thread_turns WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1", bindings: [id]).first : nil
            var latestItemTime: Date?
            var messages = 0
            if historyColumns.isSuperset(of: ["thread_id", "item_json", "rollout_ordinal"]) {
                let timeField = historyColumns.contains("created_at_ms") ? "created_at_ms" : "NULL"
                latestItemTime = milliseconds(history?.rows("SELECT \(timeField) AS created_at_ms FROM thread_items WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 1", bindings: [id]).first?["created_at_ms"])
                // Bound both row count and decoded bytes. Images and tool results
                // can make even one projected record many megabytes large.
                let items = history?.rows("""
                    SELECT item_json, created_at_ms FROM (
                        SELECT item_json, \(timeField) AS created_at_ms, rollout_ordinal
                        FROM thread_items WHERE thread_id = ? ORDER BY rollout_ordinal DESC LIMIT 80
                    ) WHERE length(CAST(item_json AS BLOB)) <= 524288 ORDER BY rollout_ordinal DESC
                    """, bindings: [id]) ?? []
                info.feed = items.reversed().compactMap { itemRow in
                    let time = milliseconds(itemRow["created_at_ms"])
                    if let time, time > (latestItemTime ?? .distantPast) { latestItemTime = time }
                    guard let text = itemRow["item_json"], let item = json(text) else { return nil }
                    return feedItem(item, time: time)
                }
                if historyColumns.contains("item_type") {
                    messages = Int(history?.rows("SELECT COUNT(*) AS count FROM thread_items WHERE thread_id = ? AND item_type = 'agentMessage'", bindings: [id]).first?["count"] ?? "0") ?? 0
                }
            }
            if info.feed.isEmpty { info.feed = rollout.feed }
            if enrich, info.feed.isEmpty { info.feed = lastSessions.first(where: { $0.sessionId == id })?.info.feed ?? [] }
            info.lastPrompt = info.feed.last(where: { $0.kind == .user })?.text
            let updated = milliseconds(row["updated_ms"]) ?? milliseconds(row["recency_ms"]) ?? now
            let activity = max(updated, latestItemTime ?? .distantPast, rollout.lastActivity ?? .distantPast)
            let historyTime = (turn?["completed_at"] ?? turn?["started_at"]).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            let rolloutIsNewer = (rollout.turnStatusTime ?? .distantPast) > (historyTime ?? .distantPast)
            let turnStatus = rolloutIsNewer ? rollout.turnStatus : (turn?["status"] ?? rollout.turnStatus)
            // Renaming/importing a chat can refresh updated_at without running a
            // turn. Use actual turn/item/log events to establish recent work.
            let observedActivity = [historyTime, latestItemTime, rollout.lastActivity].compactMap { $0 }.max()
            let workingActivity = observedActivity ?? (turn == nil ? updated : .distantPast)
            let status: String
            if turnStatus == "inProgress" {
                // Interrupted processes can leave inProgress behind indefinitely. A stale
                // projection cannot establish that the agent is still working.
                // The exception is a turn that began after the live terminal process did: that
                // process is the one running it, and a long command can go well past the grace
                // period without writing a single event.
                let turnStart = rolloutIsNewer ? rollout.turnStatusTime
                    : turn?["started_at"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
                let startedByLiveProcess = terminals[id]?.startedAt.map { (turnStart ?? .distantPast) >= $0 } ?? false
                status = startedByLiveProcess || now.timeIntervalSince(workingActivity) < Self.activityGrace
                    ? "working" : "unknown"
            } else if ["completed", "interrupted", "failed"].contains(turnStatus ?? "") {
                status = "idle"
            } else {
                status = "unknown"
            }
            var usage = UsageSnapshot()
            usage.main = rollout.tokens
            usage.main.messages = messages
            let currentMinute = Int(now.timeIntervalSince1970 / 60)
            for (time, delta) in rollout.outputDeltas {
                let minutesAgo = currentMinute - Int(time.timeIntervalSince1970 / 60)
                if time <= now, minutesAgo >= 0, minutesAgo < 60 { usage.perMinuteOutput[59 - minutesAgo] += delta }
            }
            let terminal = terminals[id]
            var session = AgentSession(pid: terminal?.pid ?? 0, sessionId: id, cwd: cwd,
                name: info.title ?? "Codex chat", status: status, kind: "codex", version: row["cli_version"] ?? "",
                startedAt: terminal?.startedAt ?? milliseconds(row["created_ms"]) ?? updated, statusUpdatedAt: activity,
                tty: terminal?.tty, transcriptPath: path, info: info, subagents: [])
            session.provider = .codex
            session.usage = usage
            session.reported = rollout.reported
            return session
        }
        if enrich {
            rolloutCache = rolloutCache.filter { retainedPaths.contains($0.key) }
            lastSessions = sessions
            lastSuccessfulScan = now
        }
        return sessions
    }

    private func recentSessions() -> [AgentSession] {
        Date().timeIntervalSince(lastSuccessfulScan) < 30 ? lastSessions : []
    }

    /// Discover versions instead of assuming a particular Codex schema number.
    private func database(_ prefix: String) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> (Int, String)? in
            guard name.hasPrefix(prefix), name.hasSuffix(".sqlite"),
                  let version = Int(name.dropFirst(prefix.count).dropLast(7)) else { return nil }
            return (version, directory.appendingPathComponent(name).path)
        }.max(by: { $0.0 < $1.0 })?.1
    }

    private struct RolloutSnapshot {
        var size: UInt64 = 0
        var modified = Date.distantPast
        var model: String?
        var modelTime: Date?
        var effort: String?
        var permissionMode: String?
        var contextTokens: Int?
        var contextWindow: Int?
        var tokens = TokenUsage()
        var reported: StatusPayload?
        var turnStatus: String?
        var turnStatusTime: Date?
        var tokenTime: Date?
        var lastActivity: Date?
        var feed: [FeedItem] = []
        /// Only deltas observed between adjacent records in a continuous chunk.
        var outputDeltas: [Date: Int] = [:]
    }

    private func readRollout(_ path: String) -> RolloutSnapshot {
        // Only allow an indexed JSONL file inside Codex's own directory.
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let base = directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard url.path.hasPrefix(base), url.pathExtension == "jsonl" else { return RolloutSnapshot() }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let modified = attrs[.modificationDate] as? Date else { return rolloutCache[path] ?? RolloutSnapshot() }
        if let cached = rolloutCache[path], cached.size == size, cached.modified == modified { return cached }
        guard let file = try? FileHandle(forReadingFrom: url) else { return rolloutCache[path] ?? RolloutSnapshot() }
        defer { try? file.close() }
        var result = rolloutCache[path].flatMap { size >= $0.size ? $0 : nil } ?? RolloutSnapshot()
        result.size = size
        result.modified = modified
        result.feed = []
        result.outputDeltas = result.outputDeltas.filter { Date().timeIntervalSince($0.key) < 3600 }
        // A bounded prefix preserves session metadata; a bounded tail captures the
        // latest cumulative usage. Never sum cumulative snapshots across polls.
        let limit: UInt64 = 256 * 1024
        var chunks = [(Data, Bool)]()
        if size > limit {
            if let head = try? file.read(upToCount: 32 * 1024) { chunks.append((completeLines(head, dropFirst: false), false)) }
            try? file.seek(toOffset: size - limit)
        }
        if let tail = try? file.read(upToCount: Int(min(size, limit))) { chunks.append((completeLines(tail, dropFirst: size > limit), true)) }
        for (chunk, trackOutput) in chunks {
            var previousOutput: Int? = size <= limit && trackOutput ? 0 : nil
            for line in chunk.split(separator: 10) {
                guard let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let payload = record["payload"] as? [String: Any] else { continue }
                let time = isoDate(record["timestamp"] as? String)
                switch record["type"] as? String {
                case "session_meta":
                    result.contextWindow = result.contextWindow ?? integer(payload["context_window"])
                case "turn_context":
                    if (time ?? .distantPast) >= (result.modelTime ?? .distantPast) {
                        result.model = nonempty(payload["model"] as? String) ?? result.model
                        result.effort = nonempty(payload["effort"] as? String) ?? nonempty(payload["reasoning_effort"] as? String) ?? result.effort
                        result.permissionMode = nonempty(payload["approval_policy"] as? String) ?? result.permissionMode
                        result.modelTime = time
                    }
                case "event_msg":
                    if let time { result.lastActivity = max(time, result.lastActivity ?? .distantPast) }
                    switch payload["type"] as? String {
                    case "task_started", "task_complete", "turn_aborted":
                        if (time ?? .distantPast) >= (result.turnStatusTime ?? .distantPast) {
                            result.turnStatus = payload["type"] as? String == "task_started" ? "inProgress" :
                                (payload["type"] as? String == "task_complete" ? "completed" : "interrupted")
                            result.turnStatusTime = time
                        }
                    case "token_count":
                        if trackOutput, let time,
                           let info = payload["info"] as? [String: Any],
                           let total = info["total_token_usage"] as? [String: Any],
                           let output = integer(total["output_tokens"]) {
                            if let previous = previousOutput, output >= previous, Date().timeIntervalSince(time) < 3600 {
                                result.outputDeltas[time] = max(result.outputDeltas[time] ?? 0, output - previous)
                            }
                            previousOutput = output
                        }
                        guard (time ?? modified) >= (result.tokenTime ?? .distantPast) else { continue }
                        result.tokenTime = time ?? modified
                        if let info = payload["info"] as? [String: Any] {
                            if let total = info["total_token_usage"] as? [String: Any] {
                                let cached = integer(total["cached_input_tokens"]) ?? 0
                                result.tokens = TokenUsage(input: max(0, (integer(total["input_tokens"]) ?? 0) - cached),
                                    output: integer(total["output_tokens"]) ?? 0, cacheRead: cached,
                                    cacheWrite: integer(total["cache_write_input_tokens"]) ?? 0)
                            }
                            let last = info["last_token_usage"] as? [String: Any]
                            result.contextTokens = integer(last?["total_tokens"]) ?? result.contextTokens
                            result.contextWindow = integer(info["model_context_window"]) ?? result.contextWindow
                        }
                        var reported = result.reported ?? StatusPayload()
                        reported.contextWindowSize = result.contextWindow
                        if let limits = payload["rate_limits"] as? [String: Any] {
                            reported.updated = time ?? modified
                            reported.fiveHour = limitWindow(limits["primary"], minutes: 300)
                            reported.sevenDay = limitWindow(limits["secondary"], minutes: 10080)
                        }
                        result.reported = reported
                    case "item_completed":
                        // Feed rows come from the tail only; mixing in the head would put the
                        // chat's first messages directly above its latest ones.
                        if trackOutput, let item = payload["item"] as? [String: Any], let feed = feedItem(item, time: time) { result.feed.append(feed) }
                    case "user_message", "agent_message":
                        if trackOutput, let text = nonempty(payload["message"] as? String) {
                            // The id depends on the record alone, so it survives the tail window moving.
                            result.feed.append(FeedItem(id: "rollout-\(time?.timeIntervalSince1970 ?? 0)-\(text.count)",
                                kind: payload["type"] as? String == "user_message" ? .user : .assistant,
                                title: "", text: String(text.prefix(4000)), time: time))
                        }
                    default: break
                    }
                default: break
                }
            }
        }
        var seenIds = [String: Int]()
        result.feed = result.feed.suffix(80).map { item in
            let repeats = seenIds[item.id, default: 0]
            seenIds[item.id] = repeats + 1
            return repeats == 0 ? item
                : FeedItem(id: "\(item.id)#\(repeats)", kind: item.kind, title: item.title, text: item.text, time: item.time)
        }
        rolloutCache[path] = result
        return result
    }

    private func completeLines(_ data: Data, dropFirst: Bool) -> Data {
        var data = data
        if dropFirst {
            guard let newline = data.firstIndex(of: 10) else { return Data() }
            data = data.suffix(from: data.index(after: newline))
        }
        // The writer may still be appending the final JSON record.
        guard let newline = data.lastIndex(of: 10) else { return Data() }
        return Data(data.prefix(through: newline))
    }

    private func feedItem(_ item: [String: Any], time: Date?) -> FeedItem? {
        let type = item["type"] as? String ?? ""
        let id = item["id"] as? String ?? "\(type)-\(time?.timeIntervalSince1970 ?? 0)"
        let text: String
        let title: String
        let kind: FeedItem.Kind
        switch type {
        case "userMessage":
            kind = .user; title = ""
            text = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        case "agentMessage": kind = .assistant; title = ""; text = item["text"] as? String ?? ""
        case "commandExecution": kind = .tool; title = "Terminal"; text = item["command"] as? String ?? ""
        case "mcpToolCall", "dynamicToolCall":
            kind = .tool; title = item["tool"] as? String ?? "Tool"
            text = item["status"] as? String ?? ""
        case "fileChange": kind = .tool; title = "File changes"; text = item["status"] as? String ?? ""
        case "webSearch": kind = .tool; title = "Web search"; text = item["query"] as? String ?? ""
        default: return nil
        }
        guard !text.isEmpty || !title.isEmpty else { return nil }
        return FeedItem(id: id, kind: kind, title: title, text: String(text.prefix(4000)), time: time)
    }

    private func limitWindow(_ value: Any?, minutes: Int) -> LimitWindow? {
        guard let value = value as? [String: Any], integer(value["window_minutes"]) == minutes,
              let used = value["used_percent"] as? NSNumber, let reset = value["resets_at"] as? NSNumber else { return nil }
        return LimitWindow(usedPercent: used.doubleValue, resetsAt: Date(timeIntervalSince1970: reset.doubleValue))
    }

    private func nonempty(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
    private func integer(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }
    private func milliseconds(_ value: String?) -> Date? { value.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) } }
    private func json(_ value: String) -> [String: Any]? { try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] }
    private func isoDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return Self.fractionalDate.date(from: value) ?? Self.plainDate.date(from: value)
    }
    private static let fractionalDate: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return formatter
    }()
    private static let plainDate = ISO8601DateFormatter()
}

/// Read-only opens also preserve WAL visibility; immutable=1 would miss live WAL data.
private final class CodexDatabase {
    private var handle: OpaquePointer?
    init?(path: String) {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            // deinit still runs after a failed init, so clear the handle to avoid a second close.
            sqlite3_close(handle); handle = nil; return nil
        }
        sqlite3_busy_timeout(handle, 100)
    }
    deinit { sqlite3_close(handle) }
    func columns(_ table: String) -> Set<String> { Set(rows("PRAGMA table_info(\(table))").compactMap { $0["name"] }) }
    func rows(_ sql: String, bindings: [String] = []) -> [[String: String]] { query(sql, bindings: bindings) ?? [] }
    func query(_ sql: String, bindings: [String] = []) -> [[String: String]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            _ = value.withCString { sqlite3_bind_text(statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        }
        var result = [[String: String]]()
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            var row = [String: String]()
            for column in 0..<sqlite3_column_count(statement) {
                guard sqlite3_column_type(statement, column) != SQLITE_NULL,
                      let value = sqlite3_column_text(statement, column), let name = sqlite3_column_name(statement, column) else { continue }
                row[String(cString: name)] = String(cString: value)
            }
            result.append(row)
            code = sqlite3_step(statement)
        }
        return code == SQLITE_DONE ? result : nil
    }
}
