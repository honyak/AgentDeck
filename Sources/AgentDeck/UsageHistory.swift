import Foundation

/// Token counts as kept in the history file.
struct HistoryCounts: Codable, Equatable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var replies = 0

    /// Everything that was not read back from the cache: what was newly sent or written.
    var fresh: Int { input + cacheWrite }
    var isEmpty: Bool { input + output + cacheRead + cacheWrite == 0 }

    static func + (a: HistoryCounts, b: HistoryCounts) -> HistoryCounts {
        HistoryCounts(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead,
                      cacheWrite: a.cacheWrite + b.cacheWrite, replies: a.replies + b.replies)
    }
    static func += (a: inout HistoryCounts, b: HistoryCounts) { a = a + b }
}

/// What one transcript file has contributed so far, and how far into it the reader has got.
/// Transcripts only grow, so a later pass reads just the bytes added since.
struct HistoryFile: Codable, Equatable {
    var offset: UInt64 = 0
    var project = ""
    var subagent = false
    /// "2026-11-26|claude-fable-5-2" -> counts. Days are local.
    var buckets: [String: HistoryCounts] = [:]
    /// A reply is written as several lines repeating its usage. The newest is held here
    /// until a different reply follows, so each is counted once, with its final figures.
    var pendingId: String?
    var pendingKey: String?
    var pending = HistoryCounts()
    var lastReply: Double?
    var replies = 0
    /// Requests that wrote a whole large context to the cache again: day -> [count, tokens].
    var rewrites: [String: [Int]] = [:]
    /// Requests carrying over half a million tokens of context: day -> [count, cache-read tokens].
    var heavy: [String: [Int]] = [:]
    /// Compactions by day: [idle, context full, by you, unknown].
    var compactions: [String: [Int]] = [:]
    /// Calls by group ("mcp:posthog", "plugin:posthog", "skill:review").
    var calls: [String: Int] = [:]
    /// What the chat had available, by the same groups: [items, characters of listing].
    var loaded: [String: [Int]] = [:]
    var lastDay = ""
    /// The recorded request, with its tool definitions, has been read.
    var shapeSeen = false
}

struct HistoryStoreFile: Codable {
    var version = UsageHistory.version
    var files: [String: HistoryFile] = [:]
}

/// One line of a breakdown.
struct UsageRow: Identifiable, Equatable {
    var id: String { name }
    let name: String
    var counts: HistoryCounts
}

struct UsageDay: Identifiable, Equatable {
    var id: String { day }
    let day: String
    var models: [String: HistoryCounts]
    var total: HistoryCounts { models.values.reduce(HistoryCounts(), +) }
}

/// Something in the figures worth acting on.
struct UsageFinding: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    /// Names the user chose (their own skills), kept apart so Privacy Mode can leave them out.
    var names = ""
    /// Tokens this accounts for, when that can be said. Used to order the list.
    let tokens: Int
}

struct UsageReport: Equatable {
    var days: [UsageDay] = []
    var projects: [UsageRow] = []
    var models: [UsageRow] = []
    var main = HistoryCounts()
    var subagents = HistoryCounts()
    var findings: [UsageFinding] = []
    var chats = 0
    /// The local days the range covers, and the earliest day there is any record of.
    var firstDay = ""
    var lastDay = ""
    var historyStarts: String?
    var total: HistoryCounts { main + subagents }
}

enum UsageHistory {
    /// Bumped when what is stored per file changes; an older file is read again from the start.
    static let version = 2
    static let storePath = NSHomeDirectory() + "/.agentdeck/usage-history.json"
    static let projectsRoot = NSHomeDirectory() + "/.claude/projects"
    static let heavyContext = 500_000
    static let rewriteMinimum = 50_000

    // MARK: reading

    /// Every transcript under the projects folder, chats and their subagents.
    static func transcripts(root: String = projectsRoot) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        var out: [String] = []
        for case let path as String in walker {
            if path.hasSuffix("/tool-results") { walker.skipDescendants(); continue }   // saved tool output, not transcripts
            if path.hasSuffix(".jsonl") { out.append(root + "/" + path) }
        }
        return out
    }

    /// Brings the store up to date with the files on disk. Returns true if anything changed.
    @discardableResult
    static func refresh(_ store: inout HistoryStoreFile, paths: [String], progress: ((Int, Int) -> Void)? = nil) -> Bool {
        var changed = false
        if store.version != version { store = HistoryStoreFile(); changed = true }
        // A transcript deleted since keeps its history: the tokens were still spent.
        for (index, path) in paths.enumerated() {
            progress?(index, paths.count)
            guard let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value
            else { continue }
            var file = store.files[path] ?? HistoryFile()
            if size < file.offset { file = HistoryFile() }               // rewritten: start again
            guard size > file.offset else { continue }
            if file.offset == 0 { file.subagent = path.contains("/subagents/") }
            read(path, into: &file)
            store.files[path] = file
            changed = true
        }
        progress?(paths.count, paths.count)
        return changed
    }

    private static let needles = ["\"type\":\"assistant\"", "compact_boundary", "skill_listing", "deferred_tools_delta"]
        .map { Data($0.utf8) }
    private static let shapePrefix = Array("{\"type\":\"api-request-shape\"".utf8)
    private static let skippedPrefixes = ["{\"type\":\"api-request-blob", "{\"type\":\"data-flow", "{\"type\":\"file-history",
                                          "{\"type\":\"api-request\","].map { Array($0.utf8) }

    static func read(_ path: String, into file: inout HistoryFile) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: file.offset)
        var pending = Data()
        while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                take(pending[start..<newline], into: &file)
                file.offset += UInt64(newline - start + 1)
                start = pending.index(after: newline)
            }
            pending = Data(pending[start...])                           // an unfinished line waits for the next pass
        }
    }

    /// One transcript line. Only a few kinds of record are decoded; the rest are passed over by their bytes.
    static func take(_ line: Data, into file: inout HistoryFile) {
        if line.count > 512 * 1024 { return }
        let isShape = line.starts(with: shapePrefix)
        if !isShape {
            if skippedPrefixes.contains(where: { line.starts(with: $0) }) { return }
            guard needles.contains(where: { line.range(of: $0) != nil }) else { return }
        } else if file.shapeSeen {
            return                                                      // the first recorded request is enough
        }
        guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if file.project.isEmpty, let cwd = d["cwd"] as? String { file.project = cwd }
        switch d["type"] as? String {
        case "assistant":
            assistant(d, into: &file)
        case "system":
            guard d["subtype"] as? String == "compact_boundary", d["isSidechain"] as? Bool != true,
                  let at = (d["timestamp"] as? String).flatMap(seconds) else { return }
            let meta = d["compactMetadata"] as? [String: Any] ?? [:]
            let idle = file.lastReply.map { at - $0 }
            var kind = 3
            if meta["trigger"] as? String == "manual" { kind = 2 }
            else if let idle, abs(idle - TranscriptText.idleCompactAfter) <= 180 { kind = 0 }
            else if let idle, idle < TranscriptText.idleCompactAfter { kind = 1 }
            var counts = file.compactions[day(at)] ?? [0, 0, 0, 0]
            counts[kind] += 1
            file.compactions[day(at)] = counts
        case "attachment":
            guard let a = d["attachment"] as? [String: Any] else { return }
            if a["type"] as? String == "skill_listing" {
                listSkills(a["content"] as? String ?? "", names: a["names"] as? [String] ?? [], into: &file)
            } else if a["type"] as? String == "deferred_tools_delta" {
                for name in a["addedNames"] as? [String] ?? [] { load(toolGroup(name), items: 1, characters: 0, into: &file) }
            }
        case "api-request-shape":
            file.shapeSeen = true
            for tool in (d["shape"] as? [String: Any])?["tools"] as? [[String: Any]] ?? [] {
                let name = tool["name"] as? String ?? ""
                let size = (try? JSONSerialization.data(withJSONObject: tool))?.count ?? 0
                load(toolGroup(name), items: 1, characters: size, into: &file)
            }
        default:
            break
        }
    }

    private static func assistant(_ d: [String: Any], into file: inout HistoryFile) {
        guard let msg = d["message"] as? [String: Any], let at = (d["timestamp"] as? String).flatMap(seconds) else { return }
        let model = msg["model"] as? String ?? ""
        if model.hasPrefix("<") { return }                              // a made-up reply for a failed request
        let id = msg["id"] as? String ?? d["uuid"] as? String ?? ""
        let today = day(at)
        file.lastDay = max(file.lastDay, today)

        for block in (msg["content"] as? [[String: Any]]) ?? [] where block["type"] as? String == "tool_use" {
            let name = block["name"] as? String ?? ""
            if name == "Skill", let skill = (block["input"] as? [String: Any])?["skill"] as? String {
                file.calls[skillGroup(skill), default: 0] += 1
            } else {
                file.calls[toolGroup(name), default: 0] += 1
            }
        }
        guard let u = msg["usage"] as? [String: Any] else { return }
        let counts = HistoryCounts(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                                   cacheRead: u["cache_read_input_tokens"] as? Int ?? 0,
                                   cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0, replies: 1)
        if id == file.pendingId {
            file.pending = counts                                       // the same reply, further along
            return
        }
        commit(&file)
        // A new request. Judged once, on its first line: the input side does not change after that.
        let context = counts.input + counts.cacheRead + counts.cacheWrite
        if context >= heavyContext {
            var row = file.heavy[today] ?? [0, 0]
            row[0] += 1; row[1] += counts.cacheRead
            file.heavy[today] = row
        }
        if file.replies > 0, counts.cacheWrite >= rewriteMinimum, counts.cacheRead < counts.cacheWrite / 4 {
            var row = file.rewrites[today] ?? [0, 0]
            row[0] += 1; row[1] += counts.cacheWrite
            file.rewrites[today] = row
        }
        file.replies += 1
        file.lastReply = at
        file.pendingId = id
        file.pendingKey = "\(today)|\(model)"
        file.pending = counts
    }

    private static func commit(_ file: inout HistoryFile) {
        guard let key = file.pendingKey else { return }
        file.buckets[key, default: HistoryCounts()] += file.pending
        file.pendingKey = nil
        file.pendingId = nil
        file.pending = HistoryCounts()
    }

    private static func load(_ group: String, items: Int, characters: Int, into file: inout HistoryFile) {
        var row = file.loaded[group] ?? [0, 0]
        row[0] += items; row[1] += characters
        file.loaded[group] = row
    }

    /// The skills list is "- name: description" entries. Each is charged to its plugin, or to itself.
    private static func listSkills(_ content: String, names: [String], into file: inout HistoryFile) {
        if file.loaded.keys.contains(where: { $0.hasPrefix("plugin:") || $0.hasPrefix("skill:") }) { return }
        let known = Set(names)
        var current: String?
        for line in content.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("- ") {
                let rest = line.dropFirst(2)
                // The name runs to the ": " that follows it; plugin skills have a colon of their own.
                // An entry may also be a bare name with no description.
                var name: String? = known.contains(String(rest)) ? String(rest) : nil
                var search = name == nil ? rest.startIndex : rest.endIndex
                while let colon = rest[search...].firstIndex(of: ":") {
                    let candidate = String(rest[..<colon])
                    if known.isEmpty || known.contains(candidate) { name = candidate; break }
                    search = rest.index(after: colon)
                }
                if let name {
                    current = skillGroup(name)
                    load(current!, items: 1, characters: 0, into: &file)
                }
            }
            if let current { load(current, items: 0, characters: line.count + 1, into: &file) }
        }
    }

    static func skillGroup(_ skill: String) -> String {
        if let colon = skill.firstIndex(of: ":") { return "plugin:" + skill[..<colon] }
        return "skill:" + skill
    }

    static func toolGroup(_ name: String) -> String {
        let pieces = name.components(separatedBy: "__")
        if pieces.count >= 3, pieces[0] == "mcp" { return "mcp:" + pieces[1] }
        return "tools:" + name
    }

    // MARK: time

    /// "2026-11-26T17:32:07.123Z" -> seconds since 1970, without a date formatter (this runs per line).
    static func seconds(_ stamp: String) -> Double? {
        let u = Array(stamp.utf8)
        guard u.count >= 19 else { return nil }
        func number(_ from: Int, _ length: Int) -> Int? {
            var value = 0
            for i in from..<(from + length) {
                guard u[i] >= 48, u[i] <= 57 else { return nil }
                value = value * 10 + Int(u[i] - 48)
            }
            return value
        }
        guard let year = number(0, 4), let month = number(5, 2), let dayOfMonth = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2) else { return nil }
        var parts = tm()
        parts.tm_year = Int32(year - 1900); parts.tm_mon = Int32(month - 1); parts.tm_mday = Int32(dayOfMonth)
        parts.tm_hour = Int32(hour); parts.tm_min = Int32(minute); parts.tm_sec = Int32(second)
        return Double(timegm(&parts))
    }

    /// The local calendar day, "2026-11-26".
    static func day(_ seconds: Double) -> String {
        var time = time_t(seconds), parts = tm()
        localtime_r(&time, &parts)
        return String(format: "%04d-%02d-%02d", Int(parts.tm_year) + 1900, Int(parts.tm_mon) + 1, Int(parts.tm_mday))
    }

    // MARK: store file

    static func load(path: String = storePath) -> HistoryStoreFile {
        guard let data = FileManager.default.contents(atPath: path),
              let store = try? JSONDecoder().decode(HistoryStoreFile.self, from: data), store.version == version
        else { return HistoryStoreFile() }
        return store
    }

    static func save(_ store: HistoryStoreFile, path: String = storePath) {
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        // Folder paths are in here; keep it to the user, as Claude Code keeps its transcripts.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    // MARK: report

    /// The last `days` local days, today included.
    static func report(_ store: HistoryStoreFile, days: Int, now: Date = Date()) -> UsageReport {
        let start = Calendar.current.date(byAdding: .day, value: -(max(1, days) - 1), to: now) ?? now
        let first = day(start.timeIntervalSince1970)
        var report = UsageReport()
        report.firstDay = first
        report.lastDay = day(now.timeIntervalSince1970)
        var byDay: [String: [String: HistoryCounts]] = [:]
        var byProject: [String: HistoryCounts] = [:]
        var byModel: [String: HistoryCounts] = [:]
        var rewrites = [0, 0], subRewrites = [0, 0], heavy = [0, 0], compactions = [0, 0, 0, 0]
        var earliest: String?
        var loaded: [String: (chats: Int, items: Int, characters: Int)] = [:]
        var calls: [String: Int] = [:]

        for file in store.files.values {
            var buckets = file.buckets
            if let key = file.pendingKey { buckets[key, default: HistoryCounts()] += file.pending }
            var inRange = false
            for (key, counts) in buckets {
                let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, String(parts[0]) >= first else { continue }
                inRange = true
                let model = String(parts[1])
                byDay[String(parts[0]), default: [:]][model, default: HistoryCounts()] += counts
                byProject[folder(file.project), default: HistoryCounts()] += counts
                byModel[model, default: HistoryCounts()] += counts
                if file.subagent { report.subagents += counts } else { report.main += counts }
            }
            for (key, row) in file.rewrites where key >= first && row.count == 2 {
                if file.subagent { subRewrites[0] += row[0]; subRewrites[1] += row[1] } else { rewrites[0] += row[0]; rewrites[1] += row[1] }
            }
            for key in buckets.keys {
                let d = String(key.prefix(10))
                if earliest == nil || d < earliest! { earliest = d }
            }
            for (key, row) in file.heavy where key >= first && row.count == 2 { heavy[0] += row[0]; heavy[1] += row[1] }
            for (key, row) in file.compactions where key >= first && row.count == 4 { for i in 0..<4 { compactions[i] += row[i] } }
            guard inRange else { continue }
            if !file.subagent { report.chats += 1 }
            for (group, count) in file.calls { calls[group, default: 0] += count }
            // What was on offer is a property of the chat, so subagents are not counted again.
            if !file.subagent {
                for (group, row) in file.loaded where row.count == 2 {
                    let now = loaded[group] ?? (0, 0, 0)
                    loaded[group] = (now.chats + 1, max(now.items, row[0]), now.characters + row[1])
                }
            }
        }

        report.days = byDay.map { UsageDay(day: $0.key, models: $0.value) }.sorted { $0.day < $1.day }
        report.projects = byProject.map { UsageRow(name: $0.key, counts: $0.value) }.sorted { weight($0.counts) > weight($1.counts) }
        report.models = byModel.map { UsageRow(name: $0.key, counts: $0.value) }.sorted { weight($0.counts) > weight($1.counts) }
        report.historyStarts = earliest
        report.findings = findings(total: report.total, subagents: report.subagents, rewrites: rewrites, subRewrites: subRewrites, heavy: heavy,
                                   compactions: compactions, loaded: loaded, calls: calls)
        return report
    }

    /// A worktree's work belongs to the repository it was cut from.
    static func folder(_ cwd: String) -> String {
        if cwd.isEmpty { return "Unknown folder" }
        if let cut = cwd.range(of: "/.claude/worktrees/") { return String(cwd[..<cut.lowerBound]) }
        return cwd
    }

    /// For ordering only: output and newly written input, which the cache does not discount.
    static func weight(_ counts: HistoryCounts) -> Int { counts.output + counts.fresh }

    static func findings(total: HistoryCounts, subagents: HistoryCounts, rewrites: [Int], subRewrites: [Int] = [0, 0], heavy: [Int], compactions: [Int],
                         loaded: [String: (chats: Int, items: Int, characters: Int)], calls: [String: Int]) -> [UsageFinding] {
        var out: [UsageFinding] = []
        func plural(_ n: Int, _ word: String) -> String { "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }

        if rewrites[0] > 0 {
            out.append(.init(id: "rewrites", title: "\(plural(rewrites[0], "request")) in your chats wrote a whole context to the cache again",
                             detail: "\(Format.tokens(rewrites[1])) tokens written at the full rate instead of being read from the cache. Most often the chat was picked up after its cache had expired; a change of model part way through does the same. A chat compacted before it is left has far less to write when you come back.",
                             tokens: rewrites[1]))
        }
        if subRewrites[0] > 0 {
            out.append(.init(id: "subrewrites", title: "\(plural(subRewrites[0], "request")) in subagents wrote a whole context to the cache again",
                             detail: "\(Format.tokens(subRewrites[1])) tokens. This is usually a subagent that waited on one long step for longer than its cache lasts, not something you did.",
                             tokens: subRewrites[1]))
        }
        if heavy[0] > 0, total.cacheRead > 0 {
            let share = Int((Double(heavy[1]) / Double(total.cacheRead) * 100).rounded())
            out.append(.init(id: "heavy", title: "\(share)% of cache reads were in turns carrying over 500k of context",
                             detail: "\(plural(heavy[0], "request")), \(Format.tokens(heavy[1])) tokens read. Every turn of a long chat reads its whole context again, so the last stretch before a compaction is the dearest. Compacting or starting fresh earlier costs less per turn.",
                             tokens: heavy[1]))
        }
        // Loaded everywhere, never used. Only what can be switched off as a unit: plugins and MCP servers.
        for (group, use) in loaded where use.chats >= 3 && calls[group, default: 0] == 0 {
            let name = String(group.split(separator: ":", maxSplits: 1).last ?? "")
            if group.hasPrefix("plugin:") {
                // Skill listings are prose, at roughly three and a half characters a token.
                let each = Int((Double(use.characters) / Double(use.chats) / 3.5).rounded())
                // A plugin can also bring an MCP server; if that is in use, the plugin is.
                let serverCalls = calls.filter { $0.key.hasPrefix("mcp:plugin_\(name)_") }.values.reduce(0, +)
                let listed = "Listed in \(plural(use.chats, "chat")), roughly \(Format.tokens(each)) tokens in each, and none was called."
                out.append(.init(id: group, title: "The \(name) plugin's \(plural(use.items, "skill")) were never called",
                                 detail: serverCalls > 0
                                    ? "\(listed) The plugin's MCP server was called \(plural(serverCalls, "time")), so the plugin itself is in use; only its skills list goes unused."
                                    : "\(listed) Nothing else of the plugin's was called either. Turning it off where it is not needed takes that out of every chat.",
                                 tokens: each * use.chats))
            } else if group.hasPrefix("mcp:") {
                // Tool definitions are JSON, denser: about 2.8 characters a token in these records.
                let each = Int((Double(use.characters) / Double(use.chats) / 2.8).rounded())
                out.append(.init(id: group, title: "The \(name) MCP server was never called",
                                 detail: "Available in \(plural(use.chats, "chat"))" + (each > 0 ? ", about \(Format.tokens(each)) tokens of tool definitions in each." : ". No tool definitions of its were seen in a request, so its tools were loaded on demand and cost their names only."),
                                 tokens: each * use.chats))
            }
        }
        let unusedSkills = loaded.filter { $0.key.hasPrefix("skill:") && $0.value.chats >= 3 && calls[$0.key, default: 0] == 0 }
        if unusedSkills.count >= 3 {
            let each = unusedSkills.values.reduce(0) { $0 + Int(Double($1.characters) / Double($1.chats) / 3.5) }
            let names = unusedSkills.keys.map { String($0.dropFirst(6)) }.sorted().prefix(8).joined(separator: ", ")
            out.append(.init(id: "skills", title: "\(unusedSkills.count) other skills were never called by an agent",
                             detail: "Roughly \(Format.tokens(each)) tokens of every chat's skills list. Some are built into Claude Code and cannot be removed; your own can. A skill you only ever start by typing its name is not seen here.",
                             names: "Among them: \(names).",
                             tokens: each))
        }
        if compactions.reduce(0, +) > 0 {
            out.append(.init(id: "compactions", title: "\(plural(compactions.reduce(0, +), "compaction"))",
                             detail: "\(compactions[0]) after 55 minutes idle, \(compactions[1]) because the context was full, \(compactions[2]) by you"
                                + (compactions[3] > 0 ? ", \(compactions[3]) for a reason not on record" : "") + ".",
                             tokens: 0))
        }
        if !subagents.isEmpty, weight(total) > 0 {
            let share = Int((Double(weight(subagents)) / Double(weight(total)) * 100).rounded())
            out.append(.init(id: "subagents", title: "Subagents used \(share)% of output and new input",
                             detail: "\(Format.tokens(subagents.output)) output and \(Format.tokens(subagents.fresh)) new input across \(subagents.replies.formatted()) replies.",
                             tokens: 0))
        }
        return out.sorted { $0.tokens != $1.tokens ? $0.tokens > $1.tokens : $0.id < $1.id }
    }
}
