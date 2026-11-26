import Foundation

/// What a chat had in context before its first message: system prompt, tool definitions, the
/// skills list, instruction files. It comes from the token count the first request reported,
/// less an estimate for the message that request also carried. The split between parts is
/// estimated from the size of each part's text.
struct SetupCost: Equatable {
    struct Part: Identifiable, Equatable {
        let id: String
        let name: String
        var detail: String
        var characters: Int
        var tokens = 0
    }

    /// Input tokens of the first request, less the share that was the first message itself.
    let tokens: Int
    /// The estimated size of the first message, which the first request also carried.
    let firstMessage: Int
    /// Groups, largest first.
    let parts: [Part]
    /// The largest single items (one tool, one file), largest first.
    let heaviest: [Part]
    /// False when the transcript did not record the request itself, so tools and the
    /// system prompt are only known as what is left over.
    let itemised: Bool
}

enum SetupCostReader {
    private static let lock = NSLock()
    private static var cache: [String: SetupCost?] = [:]
    /// The opening of a transcript is a few hundred kilobytes. Give up after this much.
    private static let readLimit = 6_000_000
    static let messageGroup = "Your first message"

    /// Reads the opening of a transcript once and remembers the answer: it never changes.
    static func read(path: String) -> SetupCost? {
        lock.lock()
        if let known = cache[path] { lock.unlock(); return known }
        lock.unlock()
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var tally = Tally()
        var pending = Data()
        var result: SetupCost??
        var read = 0
        reading: while read < readLimit, let chunk = try? handle.read(upToCount: 512_000), !chunk.isEmpty {
            read += chunk.count
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                if let done = tally.take(pending[start..<newline]) { result = done; break reading }
                start = pending.index(after: newline)
            }
            pending = Data(pending[start...])                           // keep only the unfinished line
        }
        // No first reply in a short file: the chat may only just have started, so ask again
        // next time. None in the whole opening: it will not turn up later.
        if result == nil, read < readLimit { return nil }
        let answer = result ?? nil
        lock.lock()
        cache[path] = answer
        lock.unlock()
        return answer
    }

    /// `.some(nil)` when this transcript cannot say, and the cost otherwise. With `complete`
    /// false, nil while the first reply has not been seen.
    static func parse(lines: [Data], complete: Bool = true) -> SetupCost?? {
        var tally = Tally()
        for line in lines {
            if let done = tally.take(line) { return done }
        }
        return complete ? .some(nil) : nil
    }

    /// What has been seen of a transcript's opening so far, one line at a time.
    struct Tally {
        private var groups: [String: SetupCost.Part] = [:]
        private var items: [SetupCost.Part] = []
        private var itemised = false
        private static let skipped = ["{\"type\":\"api-request-blob", "{\"type\":\"data-flow", "{\"type\":\"file-history"]
            .map { Array($0.utf8) }

        private mutating func add(_ group: String, _ characters: Int, detail: String = "") {
            guard characters > 0 else { return }
            var part = groups[group] ?? SetupCost.Part(id: group, name: group, detail: "", characters: 0)
            part.characters += characters
            if !detail.isEmpty { part.detail = detail }
            groups[group] = part
        }

        private mutating func item(_ name: String, _ detail: String, _ characters: Int) {
            items.append(.init(id: "item-\(items.count)", name: name, detail: detail, characters: characters))
        }

        /// Returns the answer once the first reply is reached, nil until then.
        mutating func take(_ line: Data) -> SetupCost?? {
            if Self.skipped.contains(where: { line.starts(with: $0) }) { return nil }
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
            let type = record["type"] as? String ?? ""
            if record["isSidechain"] as? Bool == true { return nil }
            // A chat that opens on a summary was carried over: its first request is not a fresh start.
            if record["isCompactSummary"] as? Bool == true { return .some(nil) }

            if type == "api-request-shape", !itemised, let shape = record["shape"] as? [String: Any] {
                itemised = true
                for block in shape["system"] as? [[String: Any]] ?? [] {
                    add("System prompt", (block["text"] as? String)?.count ?? 0)
                }
                var counts: [String: Int] = [:]
                for tool in shape["tools"] as? [[String: Any]] ?? [] {
                    let name = tool["name"] as? String ?? "tool"
                    let size = (try? JSONSerialization.data(withJSONObject: tool))?.count ?? 0
                    let group = toolGroup(name)
                    counts[group, default: 0] += 1
                    add(group, size, detail: "\(counts[group]!) tool\(counts[group]! == 1 ? "" : "s")")
                    item(toolLabel(name), group, size)
                }
            } else if type == "user", record["isMeta"] as? Bool != true, let message = record["message"] as? [String: Any] {
                // The first request also carried the message itself. Images cannot be sized from here.
                if let text = message["content"] as? String {
                    add(messageGroup, text.count)
                } else {
                    for block in message["content"] as? [[String: Any]] ?? [] {
                        add(messageGroup, (block["text"] as? String)?.count ?? 0)
                    }
                }
            } else if type == "attachment", let attachment = record["attachment"] as? [String: Any] {
                let kind = attachment["type"] as? String ?? ""
                let rendered = (record["rendered"] as? [[String: Any]] ?? [])
                    .reduce(0) { $0 + (($1["content"] as? String)?.count ?? 0) }
                switch kind {
                case "skill_listing":
                    let names = attachment["names"] as? [String] ?? []
                    let count = attachment["skillCount"] as? Int ?? names.count
                    let detail = count > 0 ? "\(count) skills" + skillSource(names) : ""
                    add("Skills list", rendered, detail: detail)
                    item("Skills list", detail, rendered)
                case "agent_listing_delta":
                    let count = (attachment["addedTypes"] as? [Any])?.count ?? 0
                    add("Agent types", rendered, detail: count > 0 ? "\(count) types" : "")
                case "instructions":
                    let files = attachment["files"] as? [[String: Any]] ?? []
                    add("Instruction files", rendered, detail: "\(files.count) file\(files.count == 1 ? "" : "s")")
                    for file in files {
                        let path = file["path"] as? String ?? ""
                        item((path as NSString).lastPathComponent, (file["type"] as? String).map { "\($0) instructions" } ?? "Instructions",
                             (file["content"] as? String)?.count ?? 0)
                    }
                case "deferred_tools_delta":
                    let count = (attachment["addedNames"] as? [Any])?.count ?? 0
                    add("Tool names held back", rendered, detail: count > 0 ? "\(count) loaded on demand" : "")
                case "mcp_instructions_delta":
                    let count = (attachment["addedNames"] as? [Any])?.count ?? 0
                    add("MCP server instructions", rendered, detail: count > 0 ? "\(count) server\(count == 1 ? "" : "s")" : "")
                default:
                    add("Session details", rendered)
                }
            } else if type == "assistant", let message = record["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any] {
                let total = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                    .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
                // A request that failed leaves a made-up reply with no usage; the real one follows.
                guard total > 0, (message["model"] as? String)?.hasPrefix("<") != true else { return nil }
                return .some(build(total: total, groups: Array(groups.values), items: items, itemised: itemised))
            }
            return nil
        }
    }

    /// Shares the measured total between the parts by text size.
    static func build(total: Int, groups: [SetupCost.Part], items: [SetupCost.Part], itemised: Bool) -> SetupCost {
        var groups = groups
        let characters = groups.reduce(0) { $0 + $1.characters }
        // With the request recorded, everything is accounted for and the parts share the total.
        // Without it, price what is known at the usual rate (about 2.8 characters a token in
        // these records) and call the remainder what it must be. Never hand out more than the total.
        var perToken = 2.8
        if characters > 0, itemised || Double(characters) / perToken > Double(total) {
            perToken = Double(characters) / Double(total)
        }
        groups = groups.map { var p = $0; p.tokens = Int((Double($0.characters) / perToken).rounded()); return p }
        let known = groups.reduce(0) { $0 + $1.tokens }
        if !itemised, total > known {
            groups.append(.init(id: "rest", name: "System prompt and tools", detail: "not itemised by this version",
                                characters: 0, tokens: total - known))
        }
        let message = groups.first { $0.name == messageGroup }?.tokens ?? 0
        groups.removeAll { $0.name == messageGroup }
        let heaviest = items.map { item -> SetupCost.Part in
            var p = item; p.tokens = Int((Double(item.characters) / perToken).rounded()); return p
        }
        return SetupCost(tokens: max(0, total - message), firstMessage: message,
                         parts: groups.sorted { $0.tokens > $1.tokens },
                         heaviest: Array(heaviest.sorted { $0.tokens > $1.tokens }.prefix(5)),
                         itemised: itemised)
    }

    /// ", 150 from the posthog plugin" when one plugin supplies most of the list.
    static func skillSource(_ names: [String]) -> String {
        var counts: [String: Int] = [:]
        for name in names {
            if let colon = name.firstIndex(of: ":") { counts[String(name[..<colon]), default: 0] += 1 }
        }
        guard let top = counts.max(by: { $0.value < $1.value }), top.value * 3 >= names.count else { return "" }
        return ", \(top.value) from the \(top.key) plugin"
    }

    /// "mcp__posthog__exec" belongs to the "posthog" server.
    static func toolGroup(_ name: String) -> String {
        let pieces = name.components(separatedBy: "__")
        guard pieces.count >= 3, pieces[0] == "mcp" else { return "Built-in tools" }
        return "MCP: \(pieces[1])"
    }

    static func toolLabel(_ name: String) -> String {
        let pieces = name.components(separatedBy: "__")
        guard pieces.count >= 3, pieces[0] == "mcp" else { return "\(name) tool" }
        return pieces.dropFirst(2).joined(separator: "__") + " tool"
    }
}
