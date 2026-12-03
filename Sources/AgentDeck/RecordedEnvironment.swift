import Foundation

/// What a Claude Code chat actually sent the model, as its own transcript recorded it: the
/// system prompt, the tools, the instruction files, the skills and agent lists, request
/// settings, hooks that fired, permission decisions and cost. Config files say what should
/// load; this says what did. The record types are Claude Code's internal format, so anything
/// unknown is skipped and every field is optional.
struct RecordedEnvironment: Equatable {
    struct Tool: Equatable, Identifiable {
        var id: String { name }
        let name: String
        let description: String
        /// The MCP server a tool belongs to, from its `mcp__<server>__<tool>` name.
        var server: String? { RecordedEnvironment.server(of: name) }
    }

    struct LoadedFile: Equatable, Identifiable {
        var id: String { path }
        let path: String
        /// Claude Code's own label: User, Project, Local, Managed, AutoMem…
        let kind: String
        let content: String
        /// Loaded mid-chat because Claude touched a file below a folder holding a CLAUDE.md.
        let nested: Bool
        /// How many compactions had happened when it loaded. A nested file from before the
        /// last compaction has been summarised away and reloads only when needed again.
        let epoch: Int
    }

    struct InvokedSkill: Equatable, Identifiable {
        var id: String { name }
        let name: String
        /// Where Claude Code found it, such as `userSettings:job-run` or `plugin:…`.
        let source: String
        let content: String
    }

    struct HookBlock: Equatable, Identifiable {
        let id: Int
        let event: String
        let message: String
    }

    struct Cost: Equatable {
        var totalUSD = 0.0
        var linesAdded = 0
        var linesRemoved = 0
        var apiSeconds = 0
        var toolSeconds = 0
        var byModel: [String: Double] = [:]
    }

    /// Requests sent to the model, of every kind (the chat, titles, classifiers).
    var requests = 0
    /// Times the request's system prompt or tool list changed.
    var shapes = 0
    var harnessVersion: String?

    // Model and request settings, from the latest recorded request.
    var model: String?
    var modelName: String?
    var knowledgeCutoff: String?
    var effort: String?
    var maxTokens: Int?
    var thinking: String?
    var contextEdits: [String] = []
    var betas: [String] = []

    // What the model was told and given.
    var systemPrompt: [String] = []
    var tools: [Tool] = []
    /// Tools announced by name only; their definitions load when Claude searches for them.
    var deferredNames: [String] = []
    /// Deferred tools whose definitions Claude did load.
    var loadedOnDemand: [Tool] = []
    var failedMcpServers: [String] = []
    var pendingMcpServers: [String] = []
    var mcpInstructions: [String: String] = [:]
    var instructionFiles: [LoadedFile] = []
    var skillNames: [String] = []
    var skillListing = ""
    var invokedSkills: [InvokedSkill] = []
    var agentTypes: [String] = []
    var builtInAgentTypes: [String] = []
    var agentListing: [String: String] = [:]

    // Where it ran.
    var workingDirectory: String?
    var isWorktree = false
    var additionalDirectories: [String] = []
    var platform: String?
    var shell: String?
    var osVersion: String?
    /// Extra context Claude Code put in front of the chat (email, git status), by name.
    var sessionContext: [String: String] = [:]
    var date: String?
    var signedInToOrganization = false

    // Permissions and hooks as they happened.
    var permissionModes: [String] = []
    var autoModeSeen = false
    var denials: [String: Int] = [:]
    var hookRuns: [String: Int] = [:]
    var hookErrors = 0
    var hookBlocks: [HookBlock] = []
    var hookContextAdded = 0

    var cost: Cost?
    var compactions = 0

    var isEmpty: Bool { requests == 0 && shapes == 0 && instructionFiles.isEmpty && skillNames.isEmpty && tools.isEmpty }

    /// MCP instructions name a connector as people see it ("claude.ai Google Drive"); its tools
    /// use the id ("claude_ai_Google_Drive"). Both become the id.
    /// A plugin's server is `plugin:<plugin>:<server>` in those lists and `plugin_<plugin>_<server>` in tool names.
    static func serverId(_ name: String) -> String {
        if name.hasPrefix("claude.ai ") { return "claude_ai_" + name.dropFirst(10).replacingOccurrences(of: " ", with: "_") }
        if name.hasPrefix("plugin:") { return "plugin_" + name.dropFirst(7).replacingOccurrences(of: ":", with: "_") }
        return name
    }

    static func server(of tool: String) -> String? {
        guard tool.hasPrefix("mcp__") else { return nil }
        let rest = tool.dropFirst(5)
        guard let end = rest.range(of: "__") else { return String(rest) }
        return String(rest[..<end.lowerBound])
    }

    /// Takes one transcript record. Unknown records change nothing.
    mutating func take(_ record: [String: Any]) {
        let type = record["type"] as? String ?? ""
        switch type {
        case "api-request-shape":
            guard let shape = record["shape"] as? [String: Any] else { return }
            shapes += 1
            if let v = record["version"] as? String { harnessVersion = v }
            if let system = shape["system"] as? [[String: Any]] {
                let blocks = system.compactMap { $0["text"] as? String }
                if !blocks.isEmpty { systemPrompt = blocks }
            }
            if let list = shape["tools"] as? [[String: Any]] {
                tools = list.compactMap { tool in
                    guard let name = tool["name"] as? String, name != "DeferredToolPlaceholder" else { return nil }
                    return Tool(name: name, description: tool["description"] as? String ?? "")
                }
            }
        case "api-request":
            requests += 1
            if let v = record["version"] as? String { harnessVersion = v }
            guard let params = record["params"] as? [String: Any] else { return }
            if let m = params["model"] as? String { model = m }
            if let n = (params["max_tokens"] as? NSNumber)?.intValue { maxTokens = n }
            if let b = params["betas"] as? [String] { betas = b }
            if let t = params["thinking"] as? [String: Any] { thinking = t["type"] as? String }
            if let e = (params["output_config"] as? [String: Any])?["effort"] as? String { effort = e }
            if let edits = (params["context_management"] as? [String: Any])?["edits"] as? [[String: Any]] {
                contextEdits = edits.compactMap { $0["type"] as? String }
            }
        case "attachment":
            guard let attachment = record["attachment"] as? [String: Any] else { return }
            take(attachment: attachment)
        case "permission-mode":
            if let mode = record["permissionMode"] as? String, permissionModes.last != mode { permissionModes.append(mode) }
        case "cost-state":
            var c = Cost()
            c.totalUSD = (record["totalCostUSD"] as? NSNumber)?.doubleValue ?? 0
            func int(_ key: String) -> Int { (record[key] as? NSNumber)?.intValue ?? 0 }
            c.linesAdded = int("totalLinesAdded")
            c.linesRemoved = int("totalLinesRemoved")
            c.apiSeconds = int("totalAPIDuration") / 1000
            c.toolSeconds = int("totalToolDuration") / 1000
            for (name, usage) in record["modelUsage"] as? [String: Any] ?? [:] {
                c.byModel[name] = ((usage as? [String: Any])?["costUSD"] as? NSNumber)?.doubleValue ?? 0
            }
            cost = c
        case "system":
            switch record["subtype"] as? String {
            case "compact_boundary":
                compactions += 1
            case "stop_hook_summary":
                for info in record["hookInfos"] as? [[String: Any]] ?? [] {
                    if let command = info["command"] as? String { hookRuns[Format.abbreviatePath(command), default: 0] += 1 }
                }
                hookErrors += (record["hookErrors"] as? [Any])?.count ?? 0
                hookContextAdded += (record["hookAdditionalContext"] as? [Any])?.count ?? 0
            default:
                break
            }
        case "user":
            if let kind = record["toolDenialKind"] as? String { denials[kind, default: 0] += 1 }
        default:
            break
        }
    }

    private mutating func take(attachment a: [String: Any]) {
        switch a["type"] as? String ?? "" {
        case "instructions":
            // A fresh set at the start and after each compaction; nested files carry over.
            let files = (a["files"] as? [[String: Any]] ?? []).compactMap { file -> LoadedFile? in
                guard let path = file["path"] as? String else { return nil }
                return LoadedFile(path: path, kind: file["type"] as? String ?? "", content: file["content"] as? String ?? "",
                                  nested: false, epoch: compactions)
            }
            instructionFiles = files + instructionFiles.filter(\.nested)
        case "nested_memory":
            let inner = a["content"] as? [String: Any] ?? [:]
            guard let path = a["path"] as? String ?? inner["path"] as? String else { return }
            let file = LoadedFile(path: path, kind: inner["type"] as? String ?? "Nested", content: inner["content"] as? String ?? "",
                                  nested: true, epoch: compactions)
            instructionFiles.removeAll { $0.path == path }
            instructionFiles.append(file)
        case "skill_listing":
            let names = a["names"] as? [String] ?? []
            if a["isInitial"] as? Bool == true {
                skillNames = names
                skillListing = a["content"] as? String ?? ""
            } else {
                for name in names where !skillNames.contains(name) { skillNames.append(name) }
                if let more = a["content"] as? String, !more.isEmpty { skillListing += (skillListing.isEmpty ? "" : "\n") + more }
            }
        case "invoked_skills":
            for skill in a["skills"] as? [[String: Any]] ?? [] {
                guard let name = skill["name"] as? String else { continue }
                invokedSkills.removeAll { $0.name == name }
                invokedSkills.append(InvokedSkill(name: name, source: skill["path"] as? String ?? "",
                                                  content: skill["content"] as? String ?? ""))
            }
        case "agent_listing_delta":
            let added = a["addedTypes"] as? [String] ?? []
            let removed = Set(a["removedTypes"] as? [String] ?? [])
            if a["isInitial"] as? Bool == true { agentTypes = [] }
            agentTypes = agentTypes.filter { !removed.contains($0) } + added.filter { !agentTypes.contains($0) }
            for type in a["builtInTypes"] as? [String] ?? [] where !builtInAgentTypes.contains(type) { builtInAgentTypes.append(type) }
            for line in a["addedLines"] as? [String] ?? [] {
                let body = line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
                if let colon = body.firstIndex(of: ":") { agentListing[String(body[..<colon])] = String(body[body.index(after: colon)...]).trimmingCharacters(in: .whitespaces) }
            }
        case "deferred_tools_delta":
            let removed = Set(a["removedNames"] as? [String] ?? [])
            let added = (a["addedNames"] as? [String] ?? []) + (a["readdedNames"] as? [String] ?? [])
            deferredNames = deferredNames.filter { !removed.contains($0) } + added.filter { !deferredNames.contains($0) }
            if let failed = a["failedMcpServers"] as? [String] { failedMcpServers = failed.map(Self.serverId) }
            if let pending = a["pendingMcpServers"] as? [String] { pendingMcpServers = pending.map(Self.serverId) }
        case "deferred_tools_record":
            for entry in a["entries"] as? [[String: Any]] ?? [] {
                guard let name = entry["name"] as? String else { continue }
                loadedOnDemand.removeAll { $0.name == name }
                loadedOnDemand.append(Tool(name: name, description: entry["description"] as? String ?? ""))
            }
        case "mcp_instructions_delta":
            let names = a["addedNames"] as? [String] ?? []
            let blocks = a["addedBlocks"] as? [String] ?? []
            for (i, name) in names.enumerated() { mcpInstructions[Self.serverId(name)] = i < blocks.count ? blocks[i] : "" }
            for name in a["removedNames"] as? [String] ?? [] { mcpInstructions[Self.serverId(name)] = nil }
        case "environment":
            let s = a["snapshot"] as? [String: Any] ?? [:]
            workingDirectory = s["workingDirectory"] as? String ?? workingDirectory
            isWorktree = s["isWorktree"] as? Bool ?? isWorktree
            additionalDirectories = s["additionalWorkingDirectories"] as? [String] ?? additionalDirectories
            platform = s["platform"] as? String ?? platform
            shell = s["shell"] as? String ?? shell
            osVersion = s["osVersion"] as? String ?? osVersion
        case "model":
            let identity = a["identity"] as? [String: Any] ?? [:]
            modelName = identity["marketingName"] as? String ?? modelName
            knowledgeCutoff = identity["knowledgeCutoff"] as? String ?? knowledgeCutoff
            if model == nil { model = identity["modelId"] as? String }
        case "session_context":
            for (key, value) in a["context"] as? [String: Any] ?? [:] {
                if let text = value as? String { sessionContext[key] = text }
            }
        case "date":
            date = a["date"] as? String ?? date
        case "credential_org":
            signedInToOrganization = true
        case "auto_mode":
            autoModeSeen = true
        case "hook_blocking_error":
            let error = a["blockingError"] as? [String: Any]
            let message = error?["blockingError"] as? String ?? a["blockingError"] as? String ?? ""
            hookBlocks.append(HookBlock(id: hookBlocks.count, event: a["hookEvent"] as? String ?? a["hookName"] as? String ?? "",
                                        message: message))
            if hookBlocks.count > 50 { hookBlocks.removeFirst(hookBlocks.count - 50) }
        default:
            break
        }
    }
}

/// Reads a transcript once from the start, then only what was added. Kept per path, and only
/// asked while a view that shows the result is open: it is not part of the two-second scan.
final class RecordedEnvironmentReader {
    private static let lock = NSLock()
    private static var readers: [String: RecordedEnvironmentReader] = [:]
    /// Most recently read last. Each reader holds a chat's prompt and file text, so only a few are kept.
    private static var recent: [String] = []
    static let keep = 8

    /// Lines this long are tool output or images, never environment records.
    static let lineLimit = 8_000_000
    /// Records that are never about the environment and can be large.
    private static let skipped = ["{\"type\":\"data-flow", "{\"type\":\"api-request-blob", "{\"type\":\"file-history"].map { Data($0.utf8) }
    /// A line is parsed only if it holds one of these. Text inside a message is escaped
    /// (`\"type\"`), so a quoted transcript cannot match.
    private static let markers = ["\"type\":\"attachment\"", "\"type\":\"api-request", "\"subtype\":\"stop_hook_summary\"",
                                  "\"subtype\":\"compact_boundary\"", "\"type\":\"permission-mode\"", "\"type\":\"cost-state\"",
                                  "\"toolDenialKind\""].map { Data($0.utf8) }

    private let lock = NSLock()
    private var offset: UInt64 = 0
    private var file: UInt64?
    private var carry = Data()
    private var state = RecordedEnvironment()

    static func read(path: String) -> RecordedEnvironment {
        lock.lock()
        let reader = readers[path] ?? RecordedEnvironmentReader()
        readers[path] = reader
        recent.removeAll { $0 == path }
        recent.append(path)
        while recent.count > keep { readers[recent.removeFirst()] = nil }
        lock.unlock()
        return reader.update(path: path)
    }

    /// Parses a list of records, for tests and for fixtures.
    static func parse(lines: [Data]) -> RecordedEnvironment {
        var env = RecordedEnvironment()
        for line in lines { take(line, into: &env) }
        return env
    }

    func update(path: String) -> RecordedEnvironment {
        lock.lock()
        defer { lock.unlock() }
        guard let handle = FileHandle(forReadingAtPath: path) else { return state }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let number = (try? FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)??.uint64Value
        if size < offset || (file != nil && number != file) {   // rewritten or replaced: start again
            offset = 0
            carry = Data()
            state = RecordedEnvironment()
        }
        file = number
        guard size > offset else { return state }
        try? handle.seek(toOffset: offset)
        while let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            offset += UInt64(chunk.count)
            carry.append(chunk)
            var start = carry.startIndex
            while let newline = carry[start...].firstIndex(of: 0x0A) {
                Self.take(carry[start..<newline], into: &state)
                start = carry.index(after: newline)
            }
            carry = Data(carry[start...])
            if carry.count > Self.lineLimit { carry = Data() }   // give up on a line this long; resume at the next
        }
        return state
    }

    private static func take(_ line: Data, into env: inout RecordedEnvironment) {
        guard !line.isEmpty, line.count <= lineLimit else { return }
        let head = line.prefix(40)
        if skipped.contains(where: { head.starts(with: $0) }) { return }
        guard markers.contains(where: { line.range(of: $0) != nil }),
              let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              record["isSidechain"] as? Bool != true else { return }
        env.take(record)
    }
}
