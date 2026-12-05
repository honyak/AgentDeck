import SwiftUI

/// The layers that make up what a model is given, in the order a request is put together.
/// Every provider's environment is shown through these, so they read the same way.
enum StackLayer: String, CaseIterable, Identifiable {
    case model, systemPrompt, instructions, memory, tools, skills, agents, hooks, permissions, plugins, settings, context

    var id: String { rawValue }

    var title: String {
        switch self {
        case .model: "Model and request"
        case .systemPrompt: "System prompt"
        case .instructions: "Instructions"
        case .memory: "Memory"
        case .tools: "Tools"
        case .skills: "Skills and commands"
        case .agents: "Agents and workflows"
        case .hooks: "Hooks"
        case .permissions: "Permissions and sandbox"
        case .plugins: "Plugins"
        case .settings: "Settings and policy"
        case .context: "Session context"
        }
    }

    var shortTitle: String {
        switch self {
        case .model: "Model"
        case .systemPrompt: "System"
        case .instructions: "Instructions"
        case .memory: "Memory"
        case .tools: "Tools"
        case .skills: "Skills"
        case .agents: "Agents"
        case .hooks: "Hooks"
        case .permissions: "Permissions"
        case .plugins: "Plugins"
        case .settings: "Settings"
        case .context: "Context"
        }
    }

    var icon: String {
        switch self {
        case .model: "cpu"
        case .systemPrompt: "text.quote"
        case .instructions: "doc.text"
        case .memory: "brain"
        case .tools: "wrench.and.screwdriver"
        case .skills: "wand.and.stars"
        case .agents: "person.2"
        case .hooks: "arrow.triangle.turn.up.right.diamond"
        case .permissions: "lock.shield"
        case .plugins: "puzzlepiece.extension"
        case .settings: "gearshape.2"
        case .context: "location"
        }
    }

    /// When this layer reaches the model, for most of what is in it.
    var reach: Reach {
        switch self {
        case .model, .systemPrompt, .tools: .everyRequest
        case .instructions, .memory, .context, .agents: .sessionStart
        case .skills: .everyRequest
        case .plugins: .varies
        case .hooks, .permissions, .settings: .never
        }
    }

    /// Two plain sentences: what this is and how it gets to the model. Claude Code's wording;
    /// other providers override where they differ.
    var guide: String {
        switch self {
        case .model:
            "The model is a program on Anthropic's servers with no memory between requests. Each time you send a message, Claude Code sends the whole conversation again with these settings."
        case .systemPrompt:
            "Text Claude Code writes, not you: how to behave, how to use tools, facts about your Mac. It goes first in every request; an output style can replace part of it."
        case .instructions:
            "Your CLAUDE.md files and rules, read when the chat starts and kept in it. A CLAUDE.md in a subfolder, or a rule limited to some paths, is added only when Claude touches a file there."
        case .memory:
            "Notes Claude keeps for itself between chats. The index is read at the start; each note is opened only when Claude decides it is relevant."
        case .tools:
            "What the model can do, sent as definitions with every request. Rarely used tools are named but held back, and their definitions load only when Claude searches for them."
        case .skills:
            "Packaged instructions. Every request carries each skill's name and one-line description; the full text loads only when a skill is used."
        case .agents:
            "Helpers Claude can start with their own context window. The main chat sees only the list of types; each helper gets its own prompt, tools and memory."
        case .hooks:
            "Your own programs that Claude Code runs on events such as before a tool or at the end of a turn. The model never sees them, unless one blocks an action or adds text."
        case .permissions:
            "Rules Claude Code checks before running a tool: deny first, then ask, then allow. The model sees only the outcome, such as a refusal."
        case .plugins:
            "Bundles that can add skills, agents, hooks, MCP servers and language servers. What a plugin adds appears in the other layers once it is on."
        case .settings:
            "The files that configure Claude Code itself, merged from your own files on this Mac, the project's and, if your organisation sets one, a policy that overrides both."
        case .context:
            "Facts about where the chat runs (folder, platform, date, git status), added near the start so the model knows its surroundings."
        }
    }
}

/// When something reaches the model.
enum Reach: String {
    case everyRequest, sessionStart, onDemand, never, varies

    var label: String {
        switch self {
        case .varies: "varies"
        case .everyRequest: "every request"
        case .sessionStart: "at the start"
        case .onDemand: "when used"
        case .never: "never sent"
        }
    }

    var help: String {
        switch self {
        case .varies: "Depends on the part: what each one adds is shown in the layer it belongs to."
        case .everyRequest: "Sent with every message, so it costs tokens on every turn (at the cached price while the cache is warm)."
        case .sessionStart: "Added near the start and kept in the conversation, so it goes with every later request until a compaction summarises it."
        case .onDemand: "Only enters the chat when something triggers it."
        case .never: "Used by the harness only. The model never sees it."
        }
    }

    var color: Color {
        switch self {
        case .varies: .purple
        case .everyRequest: .blue
        case .sessionStart: .teal
        case .onDemand: .orange
        case .never: .gray
        }
    }
}

/// How AgentDeck knows an item is part of the chat's environment.
enum Evidence {
    /// Seen in this chat's own record of what it sent.
    case recorded
    /// In a config file; not seen in this chat's record (or the chat records none).
    case configured
    /// Worked out from config, because the provider does not record it.
    case reconstructed
}

/// What opens when an item is clicked.
enum StackBody: Equatable {
    case file(EnvFile)
    case text(title: String, text: String)
}

struct StackItem: Identifiable, Equatable {
    var id: String
    var name: String
    var detail = ""
    var tag: String?
    var reach: Reach?
    var evidence: Evidence = .configured
    var tokens: Int?
    var warning: String?
    var note: String?
    var body: StackBody?
    /// Configured but not part of this chat: shown faded.
    var dimmed = false
}

struct StackGroup: Identifiable, Equatable {
    var id: String { title ?? "main" }
    var title: String?
    var note: String?
    var items: [StackItem]
}

struct StackSection: Identifiable, Equatable {
    var id: String { layer.rawValue }
    let layer: StackLayer
    var guide: String
    var summary: String
    var groups: [StackGroup]
    /// Rough size in context of what is recorded in this layer, when it can be told.
    var tokens: Int?

    var count: Int { groups.reduce(0) { $0 + $1.items.count } }
}

/// What a chat's tab shows about it that is not in its transcript: the live session's facts.
struct SessionFacts: Equatable {
    var model: String?
    var effort: String?
    var contextTokens = 0
    var contextWindow = 0
    var contextPercent = ""
    var version = ""
    var kind = ""
    var permissionMode: String?
    var terminal = ""
    var folder = ""
    var gitBranch: String?
    var sessionId = ""

    init() {}

    init(session: AgentSession) {
        model = session.info.model
        effort = session.info.effort
        contextTokens = session.info.contextTokens ?? 0
        contextWindow = session.contextWindow
        contextPercent = session.contextPercent
        version = session.version
        kind = session.kind
        permissionMode = session.info.permissionMode
        terminal = "\(session.tty?.replacingOccurrences(of: "/dev/", with: "") ?? "none") · pid \(session.pid)"
        folder = session.shortCwd
        gitBranch = session.info.gitBranch
        sessionId = session.sessionId
    }
}

/// Hands out stable stand-in names in Privacy Mode, so the same server is "Server 2" everywhere.
final class Redactor {
    let on: Bool
    private var names: [String: [String: String]] = [:]

    init(_ on: Bool) { self.on = on }

    func name(_ real: String, _ kind: String) -> String {
        guard on else { return real }
        if let known = names[kind]?[real] { return known }
        let made = "\(kind) \((names[kind]?.count ?? 0) + 1)"
        names[kind, default: [:]][real] = made
        return made
    }

    func text(_ real: String) -> String? { on ? nil : real }

    /// File names Claude Code fixes, which say nothing about a person's work.
    static let standardFileNames: Set<String> = ["CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", "MEMORY.md", "settings.json",
                                                 "settings.local.json", "managed-settings.json", "managed-mcp.json",
                                                 "remote-settings.json", "policy-limits.json", "keybindings.json"]

    func file(_ name: String) -> String {
        Self.standardFileNames.contains(name) ? name : self.name(name, "File")
    }
}

/// Builds a Claude Code chat's layers from its config (what should load) and its transcript
/// (what did). With no transcript record, everything shown is the config's prediction.
enum ClaudeStack {
    /// Skills that ship with Claude Code, from its docs and from chats' own records. Anything else
    /// is numbered in Privacy Mode, since its name may be one a person chose.
    static let knownBuiltInSkills: Set<String> = ["doctor", "code-review", "batch", "debug", "loop", "claude-api", "run", "verify",
                                                  "run-skill-generator", "workflow-authoring", "ship", "ship-local", "steward",
                                                  "simplify", "init", "security-review", "update-config", "keybindings-help",
                                                  "fewer-permission-prompts", "schedule", "claude-in-chrome", "plugin-authoring",
                                                  "skill-doctor", "review", "dataviz", "claude-approvals", "auto-mode-setup"]
    /// Plugin prefixes whose skill names are public.
    static let publicSkillPrefixes: Set<String> = ["anthropic-skills"]

    /// MCP servers Claude Code adds itself rather than from a config file.
    static let builtInServers: Set<String> = ["claude-in-chrome", "computer-use", "ide", "claude-vscode"]

    static func build(report: EnvironmentReport, recorded rec: RecordedEnvironment?, facts: SessionFacts, privacy: Bool) -> [StackSection] {
        let r = Redactor(privacy)
        let rec = rec.flatMap { $0.isEmpty ? nil : $0 }
        return [model(report, rec, facts),
                systemPrompt(report, rec, r),
                instructions(report, rec, r),
                memory(report, rec, r),
                tools(report, rec, r),
                skills(report, rec, r),
                agents(report, rec, r),
                hooks(report, rec, r),
                permissions(report, rec, facts),
                plugins(report, r),
                settings(report, r),
                context(rec, facts, r)]
    }

    static func approxTokens(_ text: String) -> Int { text.utf8.count / 4 }

    // MARK: layers

    private static func model(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ facts: SessionFacts) -> StackSection {
        var items: [StackItem] = []
        let ev: Evidence = rec == nil ? .configured : .recorded
        let modelId = rec?.model ?? facts.model
        items.append(StackItem(id: "model", name: "Model",
                               detail: [rec?.modelName ?? Format.modelName(modelId), modelId ?? "not seen yet"].joined(separator: " · "),
                               evidence: ev, note: rec?.knowledgeCutoff.map { "Knows the world up to \($0)" }))
        items.append(StackItem(id: "effort", name: "Effort", detail: rec?.effort ?? facts.effort ?? "—", evidence: ev,
                               note: "How hard the model thinks before answering"))
        if let thinking = rec?.thinking {
            items.append(StackItem(id: "thinking", name: "Thinking", detail: thinking, evidence: .recorded))
        }
        if let max = rec?.maxTokens {
            items.append(StackItem(id: "max", name: "Longest reply", detail: "\(Format.tokens(max)) tokens", evidence: .recorded))
        }
        if facts.contextWindow > 0 {
            items.append(StackItem(id: "context", name: "Context in use",
                                   detail: "\(Format.tokens(facts.contextTokens)) of ~\(Format.tokens(facts.contextWindow)) (\(facts.contextPercent))",
                                   evidence: .recorded, note: "Everything sent with the latest request"))
        }
        if let edits = rec?.contextEdits, !edits.isEmpty {
            items.append(StackItem(id: "edits", name: "Context management", detail: edits.joined(separator: ", "), evidence: .recorded,
                                   note: "Parts the server may trim from old turns"))
        }
        let version = rec?.harnessVersion ?? (facts.version.isEmpty ? nil : facts.version)
        items.append(StackItem(id: "harness", name: "Harness",
                               detail: "Claude Code \(version ?? "?")" + (facts.kind.isEmpty ? "" : " · \(facts.kind)"), evidence: ev))
        if let betas = rec?.betas, !betas.isEmpty {
            items.append(StackItem(id: "betas", name: "Request features", detail: "\(betas.count) switched on", evidence: .recorded,
                                   note: "API features Claude Code asks for by name",
                                   body: .text(title: "Request features", text: betas.joined(separator: "\n"))))
        }
        items.append(StackItem(id: "defaults", name: "Your defaults",
                               detail: "model \(report.defaultModel ?? "—") · effort \(report.defaultEffort ?? "—")",
                               note: "From settings; a chat can change them"))
        var groups = [StackGroup(items: items)]
        if let cost = rec?.cost {
            var spent = [StackItem(id: "cost", name: "Cost so far", detail: String(format: "$%.2f at API prices", cost.totalUSD),
                                   evidence: .recorded, note: "On a subscription this is not what you pay")]
            for (name, usd) in cost.byModel.sorted(by: { $0.value > $1.value }) where usd >= 0.01 {
                spent.append(StackItem(id: "cost-\(name)", name: Format.modelName(name), detail: String(format: "$%.2f", usd), evidence: .recorded))
            }
            spent.append(StackItem(id: "time", name: "Time", detail: "\(duration(cost.apiSeconds)) waiting on the model · \(duration(cost.toolSeconds)) running tools",
                                   evidence: .recorded))
            if cost.linesAdded + cost.linesRemoved > 0 {
                spent.append(StackItem(id: "lines", name: "Lines changed", detail: "+\(cost.linesAdded) −\(cost.linesRemoved)", evidence: .recorded))
            }
            groups.append(StackGroup(title: "This chat so far", items: spent))
        }
        return StackSection(layer: .model, guide: StackLayer.model.guide,
                            summary: Format.modelName(modelId) + (rec?.effort ?? facts.effort).map { " · \($0)" }.orEmpty,
                            groups: groups)
    }

    private static func systemPrompt(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var items: [StackItem] = []
        let blocks = rec?.systemPrompt ?? []
        for (i, block) in blocks.enumerated() {
            let first = block.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
            items.append(StackItem(id: "block-\(i)", name: "Part \(i + 1)", detail: r.on ? "" : String(first.prefix(70)),
                                   evidence: .recorded, tokens: approxTokens(block),
                                   body: r.text(block).map { .text(title: "System prompt, part \(i + 1)", text: $0) }))
        }
        var groups = [StackGroup(note: blocks.isEmpty ? "This chat's transcript does not record its system prompt; newer versions of Claude Code do." : nil,
                                 items: items)]
        var styles: [StackItem] = [StackItem(id: "style", name: "Output style", detail: report.outputStyle ?? "Default",
                                             note: report.outputStyle == nil ? nil : "Replaces part of the system prompt")]
        styles += report.outputStyles.map { fileItem($0, r, kind: "Style") }
        groups.append(StackGroup(title: "Output style", items: styles))
        let total = blocks.reduce(0) { $0 + approxTokens($1) }
        return StackSection(layer: .systemPrompt, guide: StackLayer.systemPrompt.guide,
                            summary: blocks.isEmpty ? "not recorded" : "\(blocks.count) parts · ≈\(Format.tokens(total)) tokens",
                            groups: groups, tokens: blocks.isEmpty ? nil : total)
    }

    private static func instructions(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        let configured = report.instructions + report.rules
        if let rec {
            let loaded = rec.instructionFiles.filter { !isMemory($0) }
            let items = loaded.map { file -> StackItem in
                let name = (file.path as NSString).lastPathComponent
                let stale = file.nested && file.epoch < rec.compactions
                return StackItem(id: "rec-" + file.path, name: r.file(name),
                                 detail: r.on ? "" : Format.abbreviatePath((file.path as NSString).deletingLastPathComponent),
                                 tag: file.nested ? "loaded mid-chat" : file.kind,
                                 reach: file.nested ? .onDemand : .sessionStart, evidence: .recorded,
                                 tokens: approxTokens(file.content),
                                 warning: stale ? "Summarised away by a compaction; reloads when needed" : nil,
                                 body: r.text(file.content).map { .text(title: name, text: $0) })
            }
            groups.append(StackGroup(title: "Loaded in this chat", note: items.isEmpty ? "No instruction files were loaded." : nil, items: items))
            let loadedPaths = Set(loaded.map { ($0.path as NSString).standardizingPath })
            let missing = configured.filter { !loadedPaths.contains(($0.path as NSString).standardizingPath) }
            if !missing.isEmpty {
                groups.append(StackGroup(title: "On disk, not loaded here", items: missing.map {
                    var item = fileItem($0, r)
                    item.dimmed = true
                    item.note = (r.on ? item.note : $0.note) ?? ($0.onDemand ? nil : "Not in this chat's record: added after it started, or excluded")
                    return item
                }))
            }
        } else {
            groups.append(StackGroup(title: "Expected from the files on disk", note: configured.isEmpty ? "No CLAUDE.md or AGENTS.md applies to this folder." : nil,
                                     items: configured.map { fileItem($0, r) }))
        }
        if !report.docs.isEmpty {
            groups.append(StackGroup(title: "Other Markdown in this folder", note: "Never loaded unless Claude reads it or a CLAUDE.md imports it",
                                     items: report.docs.map { var item = fileItem($0, r); item.dimmed = true; return item }))
        }
        let tokens = rec.map { $0.instructionFiles.filter { !isMemory($0) }.reduce(0) { $0 + approxTokens($1.content) } } ?? report.instructionTokens
        let count = rec.map { $0.instructionFiles.filter { !isMemory($0) }.count } ?? configured.filter { !$0.skipped }.count
        return StackSection(layer: .instructions, guide: StackLayer.instructions.guide,
                            summary: "\(count) file\(count == 1 ? "" : "s") · ≈\(Format.tokens(tokens)) tokens", groups: groups, tokens: tokens)
    }

    private static func isMemory(_ file: RecordedEnvironment.LoadedFile) -> Bool {
        file.kind.localizedCaseInsensitiveContains("mem") || file.path.contains("/memory/MEMORY.md")
    }

    private static func memory(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        var items: [StackItem] = []
        let recordedIndex = rec?.instructionFiles.first(where: isMemory)
        if let index = report.memoryIndex {
            var item = fileItem(index, r, kind: "Index")
            item.name = "MEMORY.md"
            item.reach = .sessionStart
            if rec != nil { item.evidence = recordedIndex == nil ? .configured : .recorded }
            if let recordedIndex { item.tokens = approxTokens(recordedIndex.content) }
            item.note = "Read at the start (first 200 lines)"
            items.append(item)
        }
        items += report.memoryFiles.map { var item = fileItem($0, r, kind: "Note"); item.reach = .onDemand; return item }
        groups.append(StackGroup(title: "This folder's memory", note: items.isEmpty ? "No saved memory for this folder yet." : nil, items: items))
        if !report.agentMemory.isEmpty {
            groups.append(StackGroup(title: "Agents' own memory", note: "Each is read when that agent starts, not by this chat",
                                     items: report.agentMemory.map { var item = fileItem($0, r, kind: "Agent memory"); item.reach = .onDemand; return item }))
        }
        return StackSection(layer: .memory, guide: StackLayer.memory.guide,
                            summary: plural(report.memoryFiles.count, "note") + (report.agentMemory.isEmpty ? "" : " · " + plural(report.agentMemory.count, "agent")),
                            groups: groups, tokens: recordedIndex.map { approxTokens($0.content) })
    }

    private static func tools(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        let configuredNames = Set(report.mcp.map(\.name))
        // Tools name a plugin's server `plugin_<plugin>_<server>`; the plugin's own file calls it `<server>`.
        func pluginServer(_ id: String) -> (PluginInfo, String)? {
            for plugin in report.pluginDetails {
                let short = String(plugin.name.split(separator: "@").first ?? "")
                for server in plugin.mcpServers where id == "plugin_\(short)_\(server)" || id == server { return (plugin, server) }
            }
            return nil
        }
        func serverLabel(_ name: String) -> (String, String) {
            if name.hasPrefix("claude_ai_") { return (String(name.dropFirst(10)).replacingOccurrences(of: "_", with: " "), "claude.ai connector") }
            if builtInServers.contains(name) { return (name, "Built in") }
            if let (plugin, server) = pluginServer(name) {
                let official = plugin.name.hasSuffix("@claude-plugins-official")
                return (official ? server : r.name(name, "Server"), "Plugin · " + (official ? plugin.name : r.name(plugin.name, "Plugin")))
            }
            if let config = report.mcp.first(where: { $0.name == name }) { return (r.name(name, "Server"), config.scope) }
            return (r.name(name, "Server"), "Added at runtime")
        }
        if let rec {
            let builtIn = rec.tools.filter { $0.server == nil }
            groups.append(StackGroup(title: "Sent with every request", note: builtIn.isEmpty ? "No request shape recorded." : nil,
                                     items: builtIn.map { tool in
                StackItem(id: "tool-" + tool.name, name: tool.name, evidence: .recorded, tokens: approxTokens(tool.description),
                          body: .text(title: tool.name, text: tool.description))
            }))
            let deferredBuiltIn = rec.deferredNames.filter { RecordedEnvironment.server(of: $0) == nil }
            let loaded = Set(rec.loadedOnDemand.map(\.name))
            if !deferredBuiltIn.isEmpty {
                groups.append(StackGroup(title: "Held back until searched for", note: "Only the names are sent; a definition loads when Claude asks for it",
                                         items: deferredBuiltIn.map { name in
                    StackItem(id: "deferred-" + name, name: name, tag: loaded.contains(name) ? "loaded" : nil, reach: .onDemand, evidence: .recorded,
                              body: rec.loadedOnDemand.first { $0.name == name }.map { .text(title: name, text: $0.description) })
                }))
            }
        }
        // MCP servers: configured ones, plus every server whose tools this chat was given.
        var servers: [String] = report.mcp.map(\.name)
        var toolCounts: [String: Int] = [:]
        for name in (rec?.tools.map(\.name) ?? []) + (rec?.deferredNames ?? []) {
            guard let server = RecordedEnvironment.server(of: name) else { continue }
            toolCounts[server, default: 0] += 1
            if !servers.contains(server) { servers.append(server) }
        }
        let extra = (rec?.failedMcpServers ?? []) + (rec?.pendingMcpServers ?? []) + (rec.map { $0.mcpInstructions.keys.sorted() } ?? [])
        for name in extra where !servers.contains(name) { servers.append(name) }
        let serverItems = servers.map { name -> StackItem in
            let (label, tag) = serverLabel(name)
            let config = report.mcp.first { $0.name == name }
            let count = toolCounts[name] ?? 0
            var detail = count > 0 ? "\(count) tool\(count == 1 ? "" : "s")" : ""
            if let config { detail += (detail.isEmpty ? "" : " · ") + config.transport + (r.on || config.target.isEmpty ? "" : " · " + config.target) }
            var item = StackItem(id: "mcp-" + name, name: label, detail: detail, tag: tag, reach: .everyRequest,
                                 evidence: rec == nil ? .configured : (count > 0 || rec?.mcpInstructions[name] != nil ? .recorded : .configured))
            if rec?.failedMcpServers.contains(name) == true { item.warning = "Failed to connect" }
            else if rec?.pendingMcpServers.contains(name) == true { item.warning = "Was still connecting" }
            else if rec != nil && count == 0 && configuredNames.contains(name) { item.dimmed = true; item.note = "No tools from it in this chat" }
            if let text = rec?.mcpInstructions[name], !text.isEmpty, !r.on {
                item.body = .text(title: "\(label): instructions it gives the model", text: text)
                item.note = "Also adds instructions (≈\(Format.tokens(approxTokens(text))) tokens)"
            }
            return item
        }
        groups.append(StackGroup(title: "MCP servers",
                                 note: "Programs that add tools. Your servers come from settings files; connectors come from your claude.ai account; some are built into Claude Code.",
                                 items: serverItems))
        let lsp = report.pluginDetails.filter(\.enabled).flatMap { plugin in plugin.lspServers.map { (plugin, $0) } }
        if !lsp.isEmpty {
            groups.append(StackGroup(title: "Language servers", note: "Give Claude code diagnostics; added by plugins",
                                     items: lsp.map { plugin, server in
                StackItem(id: "lsp-\(plugin.name)-\(server)", name: server,
                          tag: "Plugin · " + (plugin.name.hasSuffix("@claude-plugins-official") ? plugin.name : r.name(plugin.name, "Plugin")),
                          reach: .onDemand)
            }))
        }
        let sent = rec?.tools.count ?? 0
        let held = rec?.deferredNames.count ?? 0
        let tokens = rec.map { $0.tools.reduce(0) { $0 + approxTokens($1.description) } }
        return StackSection(layer: .tools, guide: StackLayer.tools.guide,
                            summary: rec == nil ? "\(servers.count) MCP servers" : "\(sent) sent · \(held) held back · \(servers.count) servers",
                            groups: groups, tokens: tokens)
    }

    private static func skills(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        let configured = Dictionary(report.skills.map { ($0.displayName, $0) }, uniquingKeysWith: { a, _ in a })
        func label(_ name: String) -> (String, String) {
            if let file = configured[name] { return (file.scope.hasPrefix("Synced") ? name : r.name(name, "Skill"), file.scope) }
            if let colon = name.firstIndex(of: ":") {
                let plugin = String(name[..<colon])
                return (publicSkillPrefixes.contains(plugin) ? name : r.name(name, "Skill"), "Plugin")
            }
            // Not a file in this folder's reach: built into Claude Code, or synced from the account.
            return (knownBuiltInSkills.contains(name) ? name : r.name(name, "Skill"),
                    knownBuiltInSkills.contains(name) ? "Built in" : "Built in or account")
        }
        if let rec {
            let used = Dictionary(rec.invokedSkills.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            var items = rec.skillNames.map { name -> StackItem in
                let (shown, tag) = label(name)
                var item = StackItem(id: "skill-" + name, name: shown, tag: tag, reach: .everyRequest, evidence: .recorded)
                if let skill = used[name] {
                    item.note = "Used in this chat; its full text is now in the context"
                    item.tokens = approxTokens(skill.content)
                    item.body = r.text(skill.content).map { .text(title: name, text: $0) }
                } else if let file = configured[name], !r.on {
                    item.body = .file(file)
                }
                return item
            }
            if !rec.skillListing.isEmpty && !r.on {
                items.insert(StackItem(id: "skill-listing", name: "The list as sent", detail: "\(rec.skillNames.count) skills",
                                       evidence: .recorded, tokens: approxTokens(rec.skillListing),
                                       body: .text(title: "Skills list sent with every request", text: rec.skillListing)), at: 0)
            }
            groups.append(StackGroup(title: "Listed to the model", items: items))
            let listed = Set(rec.skillNames)
            let missing = report.skills.filter { file in
                !listed.contains(file.displayName) && !listed.contains { $0.hasSuffix(":" + file.displayName) }
            }
            if !missing.isEmpty {
                groups.append(StackGroup(title: "On disk, not listed here", note: "Hidden from the model, added after the chat started, or not for this folder",
                                         items: missing.map { var item = fileItem($0, r, kind: "Skill"); item.dimmed = true; return item }))
            }
        } else {
            groups.append(StackGroup(title: "Skills on disk", note: "Built-in and plugin skills are listed only when a chat records them",
                                     items: report.skills.map { fileItem($0, r, kind: "Skill") }))
        }
        if !report.commands.isEmpty {
            groups.append(StackGroup(title: "Commands", note: "Typed as /name; their text is added only when you use one",
                                     items: report.commands.map { var item = fileItem($0, r, kind: "Command"); item.reach = .onDemand; return item }))
        }
        let count = rec?.skillNames.count ?? report.skills.count
        return StackSection(layer: .skills, guide: StackLayer.skills.guide,
                            summary: "\(count) skills" + ((rec?.invokedSkills.isEmpty ?? true) ? "" : " · \(rec!.invokedSkills.count) used"),
                            groups: groups, tokens: rec.map { approxTokens($0.skillListing) })
    }

    private static func agents(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        let files = Dictionary(report.agents.map { (($0.name as NSString).deletingPathExtension, $0) }, uniquingKeysWith: { a, _ in a })
        if let rec, !rec.agentTypes.isEmpty {
            let builtIn = Set(rec.builtInAgentTypes)
            groups.append(StackGroup(title: "Types this chat can start", items: rec.agentTypes.map { type in
                let custom = !builtIn.contains(type)
                let shown = custom ? r.name(type, "Custom agent") : type
                return StackItem(id: "agent-" + type, name: shown,
                                 detail: r.on ? "" : String((rec.agentListing[type] ?? "").prefix(90)),
                                 tag: builtIn.contains(type) ? "Built in" : (type.contains(":") ? "Plugin" : files[type]?.scope ?? "Custom"),
                                 evidence: .recorded,
                                 body: r.on ? nil : files[type].map { .file($0) } ?? rec.agentListing[type].map { .text(title: type, text: $0) })
            }))
            let listed = Set(rec.agentTypes)
            let missing = report.agents.filter { !listed.contains(($0.name as NSString).deletingPathExtension) }
            if !missing.isEmpty {
                groups.append(StackGroup(title: "On disk, not offered here",
                                         items: missing.map { var item = fileItem($0, r, kind: "Custom agent"); item.dimmed = true; return item }))
            }
        } else {
            groups.append(StackGroup(title: "Custom agents on disk", note: report.agents.isEmpty ? "No custom agents." : nil,
                                     items: report.agents.map { fileItem($0, r, kind: "Custom agent") }))
        }
        if !report.workflows.isEmpty {
            groups.append(StackGroup(title: "Workflows", note: "Scripts that start many agents; run as /name",
                                     items: report.workflows.map { var item = fileItem($0, r, kind: "Workflow"); item.reach = .onDemand; return item }))
        }
        let count = rec.map { $0.agentTypes.count } ?? report.agents.count
        return StackSection(layer: .agents, guide: StackLayer.agents.guide, summary: "\(count) types", groups: groups)
    }

    private static func hooks(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        groups.append(StackGroup(title: "Configured", note: report.hooks.isEmpty ? "No hooks configured." : nil, items: report.hooks.map { hook in
            // A matcher can name an MCP server; a plugin hook names its plugin.
            let matcher = r.on && hook.matcher.contains("mcp__") ? "an MCP tool" : hook.matcher
            return StackItem(id: hook.id, name: hook.event + (matcher.isEmpty ? "" : " · \(matcher)"),
                             detail: r.on ? (hook.scope == "Plugin" ? "from a plugin" : "command hidden") : hook.command,
                             tag: hook.scope, reach: .never)
        }))
        if let rec {
            var activity: [StackItem] = rec.hookRuns.sorted { $0.value > $1.value }.map { command, runs in
                StackItem(id: "run-" + command, name: r.on ? r.name(command, "Hook") : (command as NSString).lastPathComponent,
                          detail: "ran \(runs) time\(runs == 1 ? "" : "s") at end of turn", reach: .never, evidence: .recorded)
            }
            if rec.hookErrors > 0 {
                activity.append(StackItem(id: "errors", name: "Errors", detail: "\(rec.hookErrors)", evidence: .recorded,
                                          warning: "A hook failed; Claude Code carried on"))
            }
            if rec.hookContextAdded > 0 {
                activity.append(StackItem(id: "context", name: "Text added to the chat", detail: "\(rec.hookContextAdded) time\(rec.hookContextAdded == 1 ? "" : "s")",
                                          reach: .onDemand, evidence: .recorded, note: "The one way a hook reaches the model without blocking"))
            }
            for block in rec.hookBlocks.suffix(5).reversed() {
                activity.append(StackItem(id: "block-\(block.id)", name: "Blocked at \(block.event)",
                                          detail: r.on ? "" : String(block.message.prefix(80)), reach: .onDemand, evidence: .recorded,
                                          note: "The model was shown this message",
                                          body: r.text(block.message).map { .text(title: "Hook message at \(block.event)", text: $0) }))
            }
            groups.append(StackGroup(title: "In this chat",
                                     note: "Claude Code records end-of-turn hooks, blocks and errors; other hooks run without a trace" + (activity.isEmpty ? ". None recorded." : "."),
                                     items: activity))
        }
        if let line = report.statusLine {
            groups.append(StackGroup(title: "Status line", items: [StackItem(id: "statusline", name: "Status line command",
                                                                             detail: r.on ? "command hidden" : line, reach: .never,
                                                                             note: "Draws the line under the prompt; given context size, cost and limits")]))
        }
        let blocks = rec?.hookBlocks.count ?? 0
        return StackSection(layer: .hooks, guide: StackLayer.hooks.guide,
                            summary: "\(report.hooks.count) configured" + (blocks > 0 ? " · " + plural(blocks, "block") : ""), groups: groups)
    }

    private static func permissions(_ report: EnvironmentReport, _ rec: RecordedEnvironment?, _ facts: SessionFacts) -> StackSection {
        var items: [StackItem] = []
        let modes = rec?.permissionModes ?? []
        items.append(StackItem(id: "mode", name: "Mode", detail: modes.isEmpty ? (facts.permissionMode ?? "—") : modes.joined(separator: " → "),
                               evidence: modes.isEmpty ? .configured : .recorded,
                               note: modes.count > 1 ? "Changed during the chat" : nil))
        if let mode = report.defaultMode {
            items.append(StackItem(id: "default", name: "Default mode", detail: mode, note: "From settings"))
        }
        let allow = report.settings.reduce(0) { $0 + $1.allow }
        let deny = report.settings.reduce(0) { $0 + $1.deny }
        let ask = report.settings.reduce(0) { $0 + $1.ask }
        items.append(StackItem(id: "rules", name: "Rules", detail: "\(allow) allow · \(deny) deny · \(ask) ask",
                               note: "Across \(report.settings.count) settings file\(report.settings.count == 1 ? "" : "s")"))
        if report.autoModeEntries > 0 || rec?.autoModeSeen == true {
            items.append(StackItem(id: "auto", name: "Auto mode",
                                   detail: report.autoModeEntries > 0 ? "\(report.autoModeEntries) lines describing your environment" : "on",
                                   note: "A second model reviews each action against these and Anthropic's own rules"))
        }
        items.append(StackItem(id: "sandbox", name: "Sandbox", detail: report.sandboxEnabled == true ? "on" : "off",
                               note: report.sandboxEnabled == true ? "Shell commands run with limited file and network access" : "Shell commands run with your full access"))
        let dirs = Array(Set((rec?.additionalDirectories ?? []) + report.additionalDirectories)).sorted()
        if !dirs.isEmpty {
            items.append(StackItem(id: "dirs", name: "Extra folders", detail: "\(dirs.count) beyond the project", note: "Claude may read and edit there too"))
        }
        var groups = [StackGroup(items: items)]
        if let denials = rec?.denials, !denials.isEmpty {
            let names = ["permission-rule": "Denied by a rule", "automode-blocked": "Blocked by auto mode",
                         "user-rejected": "Refused by you", "automode-unavailable": "Auto mode unavailable"]
            groups.append(StackGroup(title: "Refusals in this chat", items: denials.sorted { $0.value > $1.value }.map { kind, count in
                StackItem(id: "deny-" + kind, name: names[kind] ?? kind, detail: "\(count)", evidence: .recorded)
            }))
        }
        return StackSection(layer: .permissions, guide: StackLayer.permissions.guide,
                            summary: modes.last ?? facts.permissionMode ?? "—", groups: groups)
    }

    private static func plugins(_ report: EnvironmentReport, _ r: Redactor) -> StackSection {
        let items = report.pluginDetails.map { plugin -> StackItem in
            let official = plugin.name.hasSuffix("@claude-plugins-official")
            return StackItem(id: "plugin-" + plugin.name, name: official ? plugin.name : r.name(plugin.name, "Plugin"),
                             detail: plugin.summary, tag: plugin.enabled ? "on · \(plugin.version)" : "off",
                             dimmed: !plugin.enabled)
        }
        let on = report.pluginDetails.filter(\.enabled).count
        return StackSection(layer: .plugins, guide: StackLayer.plugins.guide, summary: "\(on) on · \(report.pluginDetails.count) installed",
                            groups: [StackGroup(note: items.isEmpty ? "No plugins installed." : nil, items: items)])
    }

    private static func settings(_ report: EnvironmentReport, _ r: Redactor) -> StackSection {
        var groups: [StackGroup] = []
        groups.append(StackGroup(title: "Files, lowest precedence first", items: report.settings.map {
            var item = fileItem($0.file, r)
            item.detail = "\($0.allow) allow · \($0.deny) deny · \($0.ask) ask"
            item.reach = .never
            return item
        }))
        groups.append(StackGroup(title: "Organisation policy",
                                 note: report.managed.isEmpty ? "None on this Mac. A policy, if your organisation sets one, overrides everything else." : "Overrides your own settings",
                                 items: report.managed.map { file in
            // Policy files can carry server headers or tokens: shown, not opened.
            var item = fileItem(file, r)
            item.body = nil
            return item
        }))
        var other: [StackItem] = []
        if !report.envKeys.isEmpty {
            other.append(StackItem(id: "env", name: "Environment variables set", detail: r.on ? "\(report.envKeys.count)" : report.envKeys.joined(separator: ", "),
                                   reach: .never, note: "Names only here; the settings file itself holds the values"))
        }
        if let keys = report.keybindings { other.append(fileItem(keys, r)) }
        if !other.isEmpty { groups.append(StackGroup(title: "Other", items: other)) }
        return StackSection(layer: .settings, guide: StackLayer.settings.guide,
                            summary: "\(report.settings.count) files" + (report.managed.isEmpty ? "" : " · policy"), groups: groups)
    }

    private static func context(_ rec: RecordedEnvironment?, _ facts: SessionFacts, _ r: Redactor) -> StackSection {
        var items: [StackItem] = []
        let ev: Evidence = rec == nil ? .configured : .recorded
        items.append(StackItem(id: "folder", name: "Folder", detail: facts.folder + ((rec?.isWorktree ?? false) ? " · worktree" : ""), evidence: ev))
        if let rec, let platform = rec.platform {
            items.append(StackItem(id: "platform", name: "Computer", detail: [platform, rec.osVersion, rec.shell].compactMap { $0 }.joined(separator: " · "),
                                   evidence: .recorded))
        }
        if let date = rec?.date { items.append(StackItem(id: "date", name: "Date given", detail: date, evidence: .recorded)) }
        let names = ["gitStatus": "Git status", "userEmail": "Your email"]
        for (key, value) in (rec?.sessionContext ?? [:]).sorted(by: { $0.key < $1.key }) {
            let name = names[key] ?? key
            items.append(StackItem(id: "ctx-" + key, name: name, detail: r.on ? "hidden" : "", evidence: .recorded,
                                   tokens: approxTokens(value), body: r.text(value).map { .text(title: name, text: $0) }))
        }
        if rec?.signedInToOrganization == true {
            items.append(StackItem(id: "org", name: "Account", detail: "signed in", evidence: .recorded, note: "Your organisation's id is recorded; not shown"))
        }
        items.append(StackItem(id: "terminal", name: "Terminal", detail: facts.terminal, reach: .never))
        items.append(StackItem(id: "session", name: "Session", detail: r.on ? "hidden" : facts.sessionId, reach: .never))
        return StackSection(layer: .context, guide: StackLayer.context.guide, summary: facts.folder, groups: [StackGroup(items: items)])
    }

    // MARK: helpers

    private static func fileItem(_ file: EnvFile, _ r: Redactor, kind: String? = nil) -> StackItem {
        // In Privacy Mode a file keeps a generic name (CLAUDE.md) but loses its path and text;
        // names a person chose (notes, skills, agents) are numbered.
        // Two agents' MEMORY.md share a name, so standard names are told apart by path.
        let key = Redactor.standardFileNames.contains(file.displayName) ? file.path : file.displayName
        // Shown as "reviewer/MEMORY.md": the folder says whose it is.
        let shown = key == file.path
            ? URL(fileURLWithPath: file.path).deletingLastPathComponent().lastPathComponent + "/" + file.displayName
            : file.displayName
        let name = kind.map { r.on ? r.name(key, $0) : shown } ?? r.file(file.displayName)
        var scope = file.scope
        if r.on {
            if scope.hasPrefix("Parent") { scope = "Parent folder" }
            if scope.hasPrefix("Imported") { scope = "Imported" }
            scope = String(scope.split(separator: "·").first ?? "").trimmingCharacters(in: .whitespaces)   // "User · reviewer" names an agent
        }
        // A note can name a folder, a glob or an agent, so Privacy Mode keeps only notes with none of those.
        let note = r.on && (kind != nil || (file.note ?? "").contains("/") || file.onDemand) ? nil : file.note
        return StackItem(id: "file-" + file.path, name: name, detail: r.on ? "" : file.shortPath,
                         tag: scope, reach: file.onDemand ? .onDemand : nil, tokens: file.approxTokens,
                         warning: nil, note: note,
                         body: r.on ? nil : .file(file), dimmed: file.skipped)
    }

    private static func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }

    private static func duration(_ seconds: Int) -> String {
        seconds >= 3600 ? "\(seconds / 3600)h \(seconds % 3600 / 60)m" : seconds >= 60 ? "\(seconds / 60)m" : "\(seconds)s"
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
