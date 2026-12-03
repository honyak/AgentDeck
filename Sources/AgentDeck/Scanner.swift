import Foundation
import Darwin

/// Reads Claude Code's on-disk state: the live session registry in ~/.claude/sessions
/// and each session's transcript in ~/.claude/projects. Read-only. Use from one queue.
final class SessionScanner {
    private let fm = FileManager.default
    private let claudeDir = NSHomeDirectory() + "/.claude"
    private var transcriptPathCache: [String: String] = [:]
    /// Each live transcript's parser, kept between scans so only what was appended is read.
    private var tails: [String: TranscriptTail] = [:]
    private var accumulators: [String: UsageAccumulator] = [:]
    private var touched = Set<String>()

    private let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func scan() -> [AgentSession] {
        let dir = claudeDir + "/sessions"
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var result: [AgentSession] = []
        touched.removeAll()
        for file in files where file.hasSuffix(".json") {
            guard let data = fm.contents(atPath: dir + "/" + file),
                  let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pidNum = d["pid"] as? Int,
                  let sessionId = d["sessionId"] as? String else { continue }
            // A record whose pid now belongs to some other process is a leftover from a crash.
            let startedAt = date(ms: d["startedAt"]) ?? Date()
            guard let pid = Int32(exactly: pidNum), isAlive(pid),
                  TerminalControl.isRecordedProcess(pid: pid, recordedAt: startedAt) else { continue }

            let cwd = d["cwd"] as? String ?? ""
            let transcript = transcriptPath(sessionId: sessionId, cwd: cwd)
            let info = transcript.map(readInfo) ?? TranscriptInfo()
            let subagents = transcript.map(readSubagents) ?? []

            result.append(AgentSession(
                pid: pid,
                sessionId: sessionId,
                cwd: cwd,
                name: d["name"] as? String ?? "claude \(pid)",
                status: d["status"] as? String ?? "",
                kind: d["kind"] as? String ?? "",
                version: d["version"] as? String ?? "",
                startedAt: startedAt,
                statusUpdatedAt: date(ms: d["statusUpdatedAt"]) ?? date(ms: d["updatedAt"]) ?? Date(),
                tty: ttyPath(for: pid),
                transcriptPath: transcript,
                info: info,
                subagents: subagents,
                usage: transcript.map(readUsage) ?? UsageSnapshot(),
                reported: readStatus(sessionId: sessionId),
                remoteControlId: (d["bridgeSessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                nameIsCustom: d["nameSource"] as? String == "user"
            ))
        }
        let live = Set(result.compactMap(\.transcriptPath))
        tails = tails.filter { live.contains($0.key) }
        accumulators = accumulators.filter { touched.contains($0.key) }
        return result.sorted { $0.startedAt < $1.startedAt }
    }

    // MARK: process helpers

    private func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private func ttyPath(for pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        return TerminalControl.ttyPath(device: kp.kp_eproc.e_tdev)
    }

    private func date(ms: Any?) -> Date? {
        guard let n = ms as? Double else { return nil }
        return Date(timeIntervalSince1970: n / 1000)
    }

    // MARK: transcript lookup

    private func transcriptPath(sessionId: String, cwd: String) -> String? {
        if let cached = transcriptPathCache[sessionId], fm.fileExists(atPath: cached) { return cached }
        let projects = claudeDir + "/projects"
        let slug = String(cwd.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let guess = "\(projects)/\(slug)/\(sessionId).jsonl"
        if fm.fileExists(atPath: guess) {
            transcriptPathCache[sessionId] = guess
            return guess
        }
        for dir in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] {
            let candidate = "\(projects)/\(dir)/\(sessionId).jsonl"
            if fm.fileExists(atPath: candidate) {
                transcriptPathCache[sessionId] = candidate
                return candidate
            }
        }
        return nil
    }

    // MARK: transcript parsing

    func readInfo(_ path: String) -> TranscriptInfo {
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return TranscriptInfo() }
        let file = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        // A transcript only grows, so after the first read only the new part is parsed.
        // A file that shrank was rewritten: start again.
        if var tail = tails[path], size >= tail.offset, tail.file == file {
            if size > tail.offset { append(path: path, to: &tail, size: size) }
            tails[path] = tail
            return tail.result
        }
        // Transcripts reach tens of MB, so the first read takes only the tail. Widen once if the
        // tail held no model.
        guard var tail = start(path: path, size: size, window: 4 << 20) else { return TranscriptInfo() }
        if tail.info.model == nil, size > 4 << 20, let wider = start(path: path, size: size, window: 16 << 20) {
            tail = wider
        }
        tail.file = file
        tails[path] = tail
        return tail.result
    }

    /// Parses the last `window` bytes of a transcript, as one read.
    /// A last line with no newline is taken as unfinished and left out, as it is for a live file.
    func parse(path: String, size: UInt64, window: UInt64) -> TranscriptInfo {
        start(path: path, size: size, window: window)?.result ?? TranscriptInfo()
    }

    /// Reads the tail of a transcript and returns the parser, ready to take what is appended.
    /// Nil if the file could not be read, so the next scan tries the tail again rather than the whole file.
    private func start(path: String, size: UInt64, window: UInt64) -> TranscriptTail? {
        var tail = TranscriptTail()
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let offset = size > window ? size - window : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd() else { return nil }
        tail.offset = offset + UInt64(data.count)
        var start = data.startIndex
        if offset > 0 {                                   // the first line is cut: skip to the next
            guard let newline = data.firstIndex(of: 0x0A) else { return tail }
            start = data.index(after: newline)
        }
        take(lines: data[start...], into: &tail)
        return tail
    }

    /// Reads what was appended since the last read.
    private func append(path: String, to tail: inout TranscriptTail, size: UInt64) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: tail.offset)
        guard let data = try? handle.read(upToCount: Int(min(size - tail.offset, 64 << 20))), !data.isEmpty else { return }
        tail.offset += UInt64(data.count)
        take(lines: tail.carry + data, into: &tail)
    }

    /// Parses every whole line, keeping an unfinished last line for next time.
    private func take(lines data: Data, into tail: inout TranscriptTail) {
        var start = data.startIndex
        while let newline = data[start...].firstIndex(of: 0x0A) {
            take(line: data[start..<newline], into: &tail)
            start = data.index(after: newline)
        }
        tail.carry = Data(data[start...])
        if tail.carry.count > 16 << 20 { tail.carry = Data() }   // a line this big is skipped anyway
    }

    private static let skipPrefixes = ["{\"type\":\"api-request", "{\"type\":\"data-flow", "{\"type\":\"file-history"]
        .map { Data($0.utf8) }

    private func take(line: Data, into tail: inout TranscriptTail) {
        tail.lineIndex += 1
        let index = tail.lineIndex
        // Oversized lines are tool results carrying screenshots; nothing shown comes from them.
        if line.isEmpty || line.count > 256 * 1024 || Self.skipPrefixes.contains(where: { line.starts(with: $0) }) { return }
        guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = d["type"] as? String else { return }
        // Take the values out of `tail` while working on them, so appending does not copy the feed.
        var info = tail.info
        var feed = tail.feed; tail.feed = []
        var toolRows = tail.toolRows; tail.toolRows = [:]
        var boundaryNoted = tail.boundaryNoted
        defer {
            // Keep the feed bounded: the view shows the last 160.
            if feed.count > 320 {
                let drop = feed.count - 160
                feed.removeFirst(drop)
                toolRows = toolRows.compactMapValues { $0 >= drop ? $0 - drop : nil }
            }
            tail.info = info
            tail.feed = feed
            tail.toolRows = toolRows
            tail.boundaryNoted = boundaryNoted
        }
        switch type {
            case "ai-title":
                if let t = d["aiTitle"] as? String, !t.isEmpty { info.title = t }
            case "last-prompt":
                if let p = d["lastPrompt"] as? String { info.lastPrompt = p }
            case "permission-mode":
                if let m = d["permissionMode"] as? String { info.permissionMode = m }
            case "assistant":
                if d["isSidechain"] as? Bool == true { return }
                guard let msg = d["message"] as? [String: Any] else { return }
                if let m = msg["model"] as? String, !m.hasPrefix("<") { info.model = m }
                if let e = d["effort"] as? String { info.effort = e }
                if let u = msg["usage"] as? [String: Any] {
                    let total = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                        .compactMap { u[$0] as? Int }.reduce(0, +)
                    if total > 0 { info.contextTokens = total }
                }
                let time = (d["timestamp"] as? String).flatMap(isoFractional.date)
                if let time { info.lastReplyAt = time }
                for (b, block) in ((msg["content"] as? [[String: Any]]) ?? []).enumerated() {
                    let id = "\(d["uuid"] as? String ?? "\(index)")-\(b)"
                    switch block["type"] as? String {
                    case "text":
                        let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            feed.append(FeedItem(id: id, kind: .assistant, title: "", text: clip(text, 20_000), time: time))
                        }
                    case "tool_use":
                        let name = block["name"] as? String ?? "tool"
                        if name == "AskUserQuestion", let toolId = block["id"] as? String {
                            info.question = question(toolId, block["input"] as? [String: Any] ?? [:])
                        }
                        let summary = toolSummary(block["input"] as? [String: Any] ?? [:])
                        if let toolId = block["id"] as? String { toolRows[toolId] = feed.count }
                        feed.append(FeedItem(id: id, kind: .tool, title: shortToolName(name), text: summary, time: time))
                    default:
                        break
                    }
                }
            case "attachment":
                // A message typed while the agent was mid-turn is recorded as a queued command,
                // not as a user record. (No transcript checked recorded one both ways.)
                guard d["isSidechain"] as? Bool != true, let a = d["attachment"] as? [String: Any],
                      a["type"] as? String == "queued_command",
                      (a["origin"] as? [String: Any])?["kind"] as? String == "human" else { return }
                var raw = a["prompt"] as? String ?? ""
                if raw.isEmpty, let blocks = a["prompt"] as? [[String: Any]] {
                    raw = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
                }
                let time = (d["timestamp"] as? String).flatMap(isoFractional.date)
                if let shown = TranscriptText.user(raw) {
                    feed.append(FeedItem(id: "\(d["uuid"] as? String ?? "\(index)")-queued", kind: shown.kind, title: "",
                                         text: clip(shown.text, 4000), time: time))
                }
            case "system":
                guard d["subtype"] as? String == "compact_boundary", d["isSidechain"] as? Bool != true else { return }
                let meta = d["compactMetadata"] as? [String: Any] ?? [:]
                let time = (d["timestamp"] as? String).flatMap(isoFractional.date)
                let idle = time.flatMap { at in info.lastReplyAt.map { at.timeIntervalSince($0) } }
                feed.append(FeedItem(id: "\(d["uuid"] as? String ?? "\(index)")-compact", kind: .note, title: "",
                                     text: TranscriptText.compaction(trigger: meta["trigger"] as? String,
                                                                     before: meta["preTokens"] as? Int,
                                                                     after: meta["postTokens"] as? Int, idle: idle),
                                     time: time))
                boundaryNoted = true
            case "user":
                if d["isSidechain"] as? Bool == true || d["isMeta"] as? Bool == true { return }
                if let b = d["gitBranch"] as? String, !b.isEmpty { info.gitBranch = b }
                guard let msg = d["message"] as? [String: Any] else { return }
                let time = (d["timestamp"] as? String).flatMap(isoFractional.date)
                if d["isCompactSummary"] as? Bool == true {
                    if boundaryNoted { boundaryNoted = false; return }
                    feed.append(FeedItem(id: "\(d["uuid"] as? String ?? "\(index)")-compact", kind: .note, title: "",
                                         text: "Conversation compacted", time: time))
                    return
                }
                var texts: [String] = []
                if let s = msg["content"] as? String {
                    texts = [s]
                } else if let blocks = msg["content"] as? [[String: Any]] {
                    // A result for the open question means it has been answered or dismissed.
                    if let open = info.question,
                       blocks.contains(where: { $0["tool_use_id"] as? String == open.toolUseId }) {
                        info.question = nil
                    }
                    for block in blocks where block["is_error"] as? Bool == true {
                        if let row = (block["tool_use_id"] as? String).flatMap({ toolRows[$0] }) { feed[row].failed = true }
                    }
                    texts = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                }
                for (b, raw) in texts.enumerated() {
                    guard let shown = TranscriptText.user(raw) else { continue }
                    let id = "\(d["uuid"] as? String ?? "\(index)")-u\(b)"
                    feed.append(FeedItem(id: id, kind: shown.kind, title: "", text: clip(shown.text, 20_000), time: time))
                }
            default:
                break
            }
    }

    private func question(_ toolId: String, _ input: [String: Any]) -> PendingQuestion? {
        let items = (input["questions"] as? [[String: Any]] ?? []).enumerated().map { index, q in
            PendingQuestion.Item(
                id: index,
                header: q["header"] as? String ?? "",
                question: q["question"] as? String ?? "",
                multiSelect: q["multiSelect"] as? Bool ?? false,
                options: (q["options"] as? [[String: Any]] ?? []).enumerated().map { i, o in
                    PendingQuestion.Option(id: i + 1, label: o["label"] as? String ?? "Option \(i + 1)",
                                           detail: o["description"] as? String ?? "")
                })
        }
        return items.isEmpty ? nil : PendingQuestion(toolUseId: toolId, items: items)
    }

    private func clip(_ s: String, _ max: Int) -> String {
        s.count > max ? String(s.prefix(max)) + "…" : s
    }

    private func shortToolName(_ name: String) -> String {
        // mcp__claude-in-chrome__navigate -> claude-in-chrome · navigate
        guard name.hasPrefix("mcp__") else { return name }
        let parts = name.dropFirst(5).components(separatedBy: "__")
        return parts.count >= 2 ? "\(parts[0]) · \(parts[1...].joined(separator: " "))" : name
    }

    private func toolSummary(_ input: [String: Any]) -> String {
        for key in ["description", "command", "file_path", "pattern", "query", "prompt", "url", "skill", "path"] {
            if let v = input[key] as? String, !v.isEmpty {
                if key == "file_path" || key == "path", v.hasPrefix("/") { return Format.shortPath(v) }
                return clip(v.replacingOccurrences(of: "\n", with: " "), 200)
            }
        }
        if let first = input.values.compactMap({ $0 as? String }).first {
            return clip(first.replacingOccurrences(of: "\n", with: " "), 200)
        }
        return ""
    }

    // MARK: status line payloads

    private func readStatus(sessionId: String) -> StatusPayload? {
        let path = "\(UsageHook.statusDirectory)/\(sessionId).json"
        guard let data = fm.contents(atPath: path),
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var status = StatusPayload()
        status.updated = ((try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
        let context = d["context_window"] as? [String: Any]
        status.contextWindowSize = (context?["context_window_size"] as? NSNumber)?.intValue
        let cost = d["cost"] as? [String: Any]
        status.costUSD = (cost?["total_cost_usd"] as? NSNumber)?.doubleValue
        status.linesAdded = (cost?["total_lines_added"] as? NSNumber)?.intValue
        status.linesRemoved = (cost?["total_lines_removed"] as? NSNumber)?.intValue
        status.cacheHitRatio = ((d["prompt_cache"] as? [String: Any])?["hit_ratio"] as? NSNumber)?.doubleValue
        let limits = d["rate_limits"] as? [String: Any]
        status.fiveHour = window(limits?["five_hour"])
        status.sevenDay = window(limits?["seven_day"])
        return status
    }

    /// A window that has already reset is stale, so it is dropped rather than shown.
    private func window(_ value: Any?) -> LimitWindow? {
        guard let w = value as? [String: Any],
              let used = (w["used_percentage"] as? NSNumber)?.doubleValue,
              let reset = (w["resets_at"] as? NSNumber)?.doubleValue else { return nil }
        let date = Date(timeIntervalSince1970: reset)
        return date > Date() ? LimitWindow(usedPercent: used, resetsAt: date) : nil
    }

    // MARK: usage

    private func accumulator(_ path: String) -> UsageAccumulator {
        touched.insert(path)
        if let a = accumulators[path] { return a }
        let a = UsageAccumulator(path: path)
        accumulators[path] = a
        return a
    }

    private func readUsage(_ transcript: String) -> UsageSnapshot {
        let main = accumulator(transcript)
        main.update()
        var snapshot = UsageSnapshot()
        snapshot.main = main.totals
        snapshot.tools = main.tools.map { ToolCount(name: shortToolName($0.key), count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }

        let nowMinute = Int(Date().timeIntervalSince1970 / 60)
        var minutes = main.minutes
        for dir in subagentFolders(transcript) {
        for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".jsonl") {
            let sub = accumulator("\(dir)/\(file)")
            sub.update()
            snapshot.subagents = snapshot.subagents + sub.totals
            for (minute, tokens) in sub.minutes where minute > nowMinute - 60 {
                minutes[minute, default: 0] += tokens
            }
        }
        }
        snapshot.perMinuteOutput = ((nowMinute - 59)...nowMinute).map { minutes[$0] ?? 0 }
        return snapshot
    }

    // MARK: subagents

    /// Subagent folders for a session: the Agent tool's own, plus one per workflow run.
    private func subagentFolders(_ transcript: String) -> [String] {
        let dir = String(transcript.dropLast(".jsonl".count)) + "/subagents"
        let workflows = ((try? fm.contentsOfDirectory(atPath: dir + "/workflows")) ?? []).map { "\(dir)/workflows/\($0)" }
        return [dir] + workflows
    }

    private func readSubagents(_ transcript: String) -> [Subagent] {
        var out: [Subagent] = []
        let now = Date()
        for dir in subagentFolders(transcript) {
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".meta.json") {
                let base = String(file.dropLast(".meta.json".count))
                guard let data = fm.contents(atPath: "\(dir)/\(file)"),
                      let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                let mtime = (try? fm.attributesOfItem(atPath: "\(dir)/\(base).jsonl"))?[.modificationDate] as? Date
                let counter = accumulator("\(dir)/\(base).jsonl")
                counter.update()
                // Agent-tool subagents record `finished`. Workflow agents never do, so for them
                // the transcript decides: a final reply means done, and one that has been
                // silent for half an hour is treated as stopped rather than running forever.
                let finished = d["finished"] as? Bool
                    ?? (counter.endedTurn || now.timeIntervalSince(mtime ?? .distantPast) > 30 * 60)
                var type = d["agentType"] as? String ?? ""
                if let phase = d["workflowPhase"] as? String, !phase.isEmpty { type = "workflow · \(phase)" }
                var sub = Subagent(id: base, description: d["description"] as? String ?? base, agentType: type,
                                   model: d["model"] as? String ?? "", finished: finished, lastActivity: mtime)
                sub.startedAt = counter.firstTime
                sub.usage = counter.totals
                sub.contextTokens = counter.contextTokens
                sub.toolCalls = counter.tools.values.reduce(0, +)
                sub.lastTool = counter.lastTool.map(shortToolName)
                out.append(sub)
            }
        }
        // Running first, then most recent. Capped so a long session stays cheap to render.
        out.sort {
            if $0.finished != $1.finished { return !$0.finished }
            return ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast)
        }
        return Array(out.prefix(60))
    }
}

/// Running token totals for one transcript file. Reads only the bytes appended since the
/// last update, so a long session costs one full pass and then almost nothing.
final class UsageAccumulator {
    let path: String
    private(set) var totals = TokenUsage()
    private(set) var tools: [String: Int] = [:]
    /// Output tokens keyed by minute since the epoch, kept for the last three hours.
    private(set) var minutes: [Int: Int] = [:]
    private(set) var firstTime: Date?
    private(set) var lastTool: String?
    /// True when the latest reply closed the turn rather than calling another tool.
    private(set) var endedTurn = false
    /// Input side of the most recent request: how much context the agent is carrying.
    var contextTokens: Int { current.input + current.cacheRead + current.cacheWrite }

    private var offset: UInt64 = 0
    private var carry = Data()
    // A message is written as several lines that repeat its usage; count each id once.
    private var currentId: String?
    private var current = TokenUsage()

    private static let needle = Data("\"type\":\"assistant\"".utf8)
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(path: String) { self.path = path }

    func update() {
        guard let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value
        else { return }
        if size < offset { reset() }
        guard size > offset, let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            offset += UInt64(chunk.count)
            carry.append(chunk)
            guard let lastNewline = carry.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            let complete = carry[carry.startIndex..<lastNewline]
            for line in complete.split(separator: UInt8(ascii: "\n")) { process(line) }
            carry = Data(carry[carry.index(after: lastNewline)...])
        }
        let cutoff = Int(Date().timeIntervalSince1970 / 60) - 180
        if minutes.count > 240 { minutes = minutes.filter { $0.key >= cutoff } }
    }

    private func reset() {
        offset = 0
        carry = Data()
        totals = TokenUsage()
        tools = [:]
        minutes = [:]
        firstTime = nil
        lastTool = nil
        endedTurn = false
        currentId = nil
        current = TokenUsage()
    }

    private func process(_ line: Data) {
        guard line.count < 512 * 1024, line.range(of: Self.needle) != nil,
              let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              d["type"] as? String == "assistant",
              let msg = d["message"] as? [String: Any] else { return }

        var lastToolInMessage: String?
        for block in (msg["content"] as? [[String: Any]]) ?? [] where block["type"] as? String == "tool_use" {
            let name = block["name"] as? String ?? "tool"
            tools[name, default: 0] += 1
            lastTool = name
            lastToolInMessage = name
        }
        if firstTime == nil { firstTime = (d["timestamp"] as? String).flatMap(Self.iso.date) }
        // A workflow agent hands back its result through a StructuredOutput call, so that
        // counts as finishing just like a plain closing reply.
        endedTurn = msg["stop_reason"] as? String == "end_turn" || lastToolInMessage == "StructuredOutput"

        guard let u = msg["usage"] as? [String: Any] else { return }
        let usage = TokenUsage(
            input: u["input_tokens"] as? Int ?? 0,
            output: u["output_tokens"] as? Int ?? 0,
            cacheRead: u["cache_read_input_tokens"] as? Int ?? 0,
            cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0,
            messages: 1
        )
        let id = msg["id"] as? String
        let previous = (id != nil && id == currentId) ? current : TokenUsage()
        totals = totals + usage - previous
        if let stamp = (d["timestamp"] as? String).flatMap(Self.iso.date) {
            minutes[Int(stamp.timeIntervalSince1970 / 60), default: 0] += usage.output - previous.output
        }
        currentId = id
        current = usage
    }
}

/// One transcript's parser state, kept between scans so each scan reads only what was appended.
struct TranscriptTail {
    var info = TranscriptInfo()
    var feed: [FeedItem] = []
    /// Tool call id -> its place in `feed`.
    var toolRows: [String: Int] = [:]
    /// The compaction about to be summarised is already in the feed.
    var boundaryNoted = false
    /// Lines seen, for ids of records that carry no uuid.
    var lineIndex = 0
    /// Bytes of the file read so far.
    var offset: UInt64 = 0
    /// The file's number on disk: a different one at the same path is a new file.
    var file: UInt64?
    /// The start of a line not yet finished.
    var carry = Data()

    var result: TranscriptInfo {
        var shown = info
        shown.feed = Array(feed.suffix(160))
        return shown
    }
}
