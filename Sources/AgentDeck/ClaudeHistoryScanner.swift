import Foundation

/// Saved Claude conversations, separate from the live process registry. Reads only
/// main transcript files and bounded metadata windows; never starts Claude.
/// Use a scanner instance from one queue.
final class ClaudeHistoryScanner {
    private let directory: URL
    private let fm = FileManager.default
    private var cache: [String: Cached] = [:]
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let iso = ISO8601DateFormatter()

    init(claudeDirectory: String = NSHomeDirectory() + "/.claude") {
        directory = URL(fileURLWithPath: claudeDirectory, isDirectory: true)
    }

    func history(limit: Int? = 500) -> [AgentSession] {
        if let limit, limit <= 0 { return [] }
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        let base = projects.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard let folders = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else {
            cache.removeAll()
            return []
        }
        var sessions: [AgentSession] = []
        var retained = Set<String>()
        for folder in folders {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  folder.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(base),
                  let files = try? fm.contentsOfDirectory(at: folder,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey],
                    options: [.skipsHiddenFiles]) else { continue }
            let entries = index(folder.appendingPathComponent("sessions-index.json"))
            for file in files where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                guard UUID(uuidString: id) != nil,
                      file.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(base),
                      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]),
                      values.isRegularFile == true, let size = values.fileSize, size > 0,
                      let modified = values.contentModificationDate else { continue }
                let entry = entries[id]
                guard entry?.sidechain != true else { continue }
                let path = file.path
                retained.insert(path)
                if let cached = cache[path], cached.size == size, cached.modified == modified, cached.entry == entry {
                    if let session = cached.session { sessions.append(session) }
                    continue
                }
                let session = read(file, id: id, size: size, modified: modified,
                                   created: values.creationDate, entry: entry)
                cache[path] = Cached(size: size, modified: modified, entry: entry, session: session)
                if let session { sessions.append(session) }
            }
        }
        cache = cache.filter { retained.contains($0.key) }
        sessions.sort {
            $0.statusUpdatedAt != $1.statusUpdatedAt ? $0.statusUpdatedAt > $1.statusUpdatedAt : $0.sessionId < $1.sessionId
        }
        // A resumed session can be indexed under more than one project folder.
        var seen = Set<String>()
        sessions = sessions.filter { seen.insert($0.id).inserted }
        return limit.map { Array(sessions.prefix($0)) } ?? sessions
    }

    private struct Entry: Equatable {
        var cwd: String?
        var firstPrompt: String?
        var summary: String?
        var created: Date?
        var modified: Date?
        var sidechain: Bool
    }

    private struct Cached {
        let size: Int
        let modified: Date
        let entry: Entry?
        let session: AgentSession?
    }

    private func index(_ url: URL) -> [String: Entry] {
        // Index files are optional, and an oversized or incomplete index must not
        // cause a full transcript read or prevent transcript-only discovery.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size <= 2 * 1024 * 1024 else { return [:] }
        try? handle.seek(toOffset: 0)
        guard let data = try? handle.readToEnd(),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["entries"] as? [[String: Any]] else { return [:] }
        var entries: [String: Entry] = [:]
        for row in rows {
            guard let id = row["sessionId"] as? String else { continue }
            entries[id] = Entry(cwd: absolute(row["projectPath"] as? String) ?? absolute(object["originalPath"] as? String),
                                firstPrompt: clean(row["firstPrompt"] as? String),
                                summary: clean(row["summary"] as? String),
                                created: date(row["created"]), modified: date(row["modified"]),
                                sidechain: row["isSidechain"] as? Bool ?? false)
        }
        return entries
    }

    private func read(_ file: URL, id: String, size: Int, modified: Date, created: Date?, entry: Entry?) -> AgentSession? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let prefix = 64 * 1024, tail = 128 * 1024
        var chunks: [(Data, Bool)] = []
        if size <= prefix + tail {
            if let data = try? handle.read(upToCount: prefix + tail) { chunks.append((data, false)) }
        } else {
            if let data = try? handle.read(upToCount: prefix) { chunks.append((data, false)) }
            try? handle.seek(toOffset: UInt64(size - tail))
            if let data = try? handle.read(upToCount: tail) { chunks.append((data, true)) }
        }
        var cwd: String?
        var customTitle: String?, aiTitle: String?, summary: String?, firstPrompt: String?
        var firstTime: Date?, lastTime: Date?
        var model: String?, gitBranch: String?, version = ""
        var sawMain = false, sawSidechain = false
        for (data, partialStart) in chunks {
            var lines = data.split(separator: 10, omittingEmptySubsequences: true)
            if partialStart, !lines.isEmpty { lines.removeFirst() }
            for line in lines {
                guard line.count <= 128 * 1024,
                      let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let type = row["type"] as? String else { continue }
                if let recordId = row["sessionId"] as? String, recordId != id { continue }
                if row["isSidechain"] as? Bool == true {
                    if type == "user" || type == "assistant" { sawSidechain = true }
                    continue
                }
                if type == "custom-title", let text = clean(row["customTitle"] as? String) { customTitle = text }
                if type == "ai-title", let text = clean(row["aiTitle"] as? String) { aiTitle = text }
                if type == "summary", let text = clean(row["summary"] as? String) { summary = text }
                guard type == "user" || type == "assistant" else { continue }
                sawMain = true
                cwd = cwd ?? absolute(row["cwd"] as? String)
                if let stamp = date(row["timestamp"]) {
                    firstTime = min(firstTime ?? stamp, stamp)
                    lastTime = max(lastTime ?? stamp, stamp)
                }
                if let value = clean(row["version"] as? String) { version = value }
                if let branch = clean(row["gitBranch"] as? String) { gitBranch = branch }
                guard let message = row["message"] as? [String: Any] else { continue }
                if type == "assistant", let value = clean(message["model"] as? String), !value.hasPrefix("<") { model = value }
                if type == "user", row["isMeta"] as? Bool != true, firstPrompt == nil {
                    let text: String?
                    if let content = message["content"] as? String { text = content }
                    else {
                        text = (message["content"] as? [[String: Any]])?
                            .filter { $0["type"] as? String == "text" }
                            .compactMap { $0["text"] as? String }.joined(separator: " ")
                    }
                    if let text = clean(text), !["<system-reminder", "<local-command", "<task-notification", "Caveat:"].contains(where: text.hasPrefix) {
                        firstPrompt = text
                    }
                }
            }
        }
        guard !(sawSidechain && !sawMain), sawMain || entry != nil,
              let cwd = cwd ?? entry?.cwd else { return nil }
        let title = customTitle ?? aiTitle ?? summary ?? entry?.summary ?? entry?.firstPrompt ?? firstPrompt ?? "Claude chat"
        var info = TranscriptInfo()
        info.title = title
        info.model = model
        info.gitBranch = gitBranch
        // History is intentionally lightweight: activity and usage are loaded by
        // the live scanner after the user resumes the conversation in a terminal.
        return AgentSession(pid: 0, sessionId: id, cwd: cwd, name: title,
                            status: "saved", kind: "claude", version: version,
                            startedAt: entry?.created ?? firstTime ?? created ?? modified,
                            statusUpdatedAt: lastTime ?? entry?.modified ?? modified,
                            tty: nil, transcriptPath: file.path, info: info, subagents: [],
                            nameIsCustom: customTitle != nil)
    }

    private func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let oneLine = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return oneLine.isEmpty ? nil : String(oneLine.prefix(160))
    }

    private func absolute(_ value: String?) -> String? {
        guard let value, value.hasPrefix("/") else { return nil }
        return value
    }

    private func date(_ value: Any?) -> Date? {
        if let text = value as? String { return fractional.date(from: text) ?? iso.date(from: text) }
        if let number = value as? NSNumber {
            let timestamp = number.doubleValue
            return Date(timeIntervalSince1970: timestamp > 100_000_000_000 ? timestamp / 1000 : timestamp)
        }
        return nil
    }
}
