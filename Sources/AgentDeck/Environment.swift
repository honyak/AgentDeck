import Foundation

struct EnvFile: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let scope: String
    let bytes: Int
    /// A short remark shown beside the file, such as why it is not read or when it loads.
    var note: String? = nil
    /// Loads only when something triggers it (a path-scoped rule), not at the start of a chat.
    var onDemand = false
    /// On disk, but Claude Code does not read it in this folder.
    var skipped = false

    var name: String { (path as NSString).lastPathComponent }
    var shortPath: String { Format.abbreviatePath(path) }
    /// Rough size in tokens (about four characters each), to show what a file costs in context.
    var approxTokens: Int { bytes / 4 }
    /// The name a person would use: a skill's folder rather than `SKILL.md`.
    var displayName: String {
        name == "SKILL.md" ? ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent : name
    }
}

struct MCPServer: Identifiable, Equatable {
    var id: String { scope + "/" + name }
    let name: String
    let scope: String
    let transport: String
    let target: String
}

struct HookEntry: Identifiable, Equatable {
    let id: String
    let event: String
    let matcher: String
    let command: String
    let scope: String
}

struct PermissionRules: Identifiable, Equatable {
    var id: String { file.path }
    let file: EnvFile
    let allow: Int
    let deny: Int
    let ask: Int
}

/// One installed plugin and what it brings into a session.
struct PluginInfo: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let version: String
    let enabled: Bool
    let installPath: String
    var skills: [String] = []
    var agents: [String] = []
    var commands: [String] = []
    var hookEvents: [String] = []
    var mcpServers: [String] = []
    var lspServers: [String] = []
    var monitors = 0
    var outputStyles: [String] = []
    var executables: [String] = []

    /// What it adds, in a few words, for one line in a list.
    var summary: String {
        var parts: [String] = []
        func add(_ count: Int, _ one: String, _ many: String) { if count > 0 { parts.append("\(count) \(count == 1 ? one : many)") } }
        add(skills.count, "skill", "skills")
        add(agents.count, "agent", "agents")
        add(commands.count, "command", "commands")
        add(hookEvents.count, "hook event", "hook events")
        add(mcpServers.count, "MCP server", "MCP servers")
        add(lspServers.count, "language server", "language servers")
        add(monitors, "monitor", "monitors")
        add(outputStyles.count, "output style", "output styles")
        add(executables.count, "command-line tool", "command-line tools")
        return parts.isEmpty ? "nothing Claude Code loads" : parts.joined(separator: " · ")
    }
}

/// Everything on disk that shapes how a Claude Code session in one folder behaves.
struct EnvironmentReport: Equatable {
    var directory = ""
    var isGitRepo = false
    var instructions: [EnvFile] = []
    var rules: [EnvFile] = []
    var docs: [EnvFile] = []
    var memoryIndex: EnvFile?
    var memoryFiles: [EnvFile] = []
    /// Each subagent's own MEMORY.md, from `agent-memory` folders.
    var agentMemory: [EnvFile] = []
    var agents: [EnvFile] = []
    var skills: [EnvFile] = []
    var commands: [EnvFile] = []
    var workflows: [EnvFile] = []
    var outputStyles: [EnvFile] = []
    var outputStyle: String?
    var mcp: [MCPServer] = []
    var hooks: [HookEntry] = []
    var plugins: [String] = []
    var pluginDetails: [PluginInfo] = []
    var settings: [PermissionRules] = []
    var defaultModel: String?
    var defaultEffort: String?
    var defaultMode: String?
    var autoModeEntries = 0
    var additionalDirectories: [String] = []
    var sandboxEnabled: Bool?
    /// Names only: values can hold secrets.
    var envKeys: [String] = []
    var statusLine: String?
    var keybindings: EnvFile?
    /// Organisation policy files that exist on this Mac.
    var managed: [EnvFile] = []

    var instructionTokens: Int {
        (instructions + rules).filter { !$0.skipped && !$0.onDemand }.map(\.approxTokens).reduce(0, +)
    }
}

enum EnvironmentInspector {
    private static let fm = FileManager.default

    /// Where organisation policy lives on macOS.
    static let managedDirectory = "/Library/Application Support/ClaudeCode"

    /// Folders Claude Code has been used in, most useful first. Skips worktrees and scratch folders.
    static func knownProjects(home: String = NSHomeDirectory()) -> [String] {
        guard let root = json(home + "/.claude.json"), let projects = root["projects"] as? [String: Any] else { return [home] }
        let paths = projects.keys.filter {
            !$0.contains("/.claude/worktrees/") && !$0.contains("scratch-workspaces") && isDirectory($0)
        }
        return paths.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func inspect(_ directory: String, home: String = NSHomeDirectory(), managedDirectory: String = managedDirectory) -> EnvironmentReport {
        var report = EnvironmentReport()
        report.directory = directory
        report.isGitRepo = fm.fileExists(atPath: directory + "/.git")
        var seen = Set<String>()

        func add(_ list: inout [EnvFile], _ path: String, _ scope: String) {
            guard let file = envFile(path, scope), seen.insert(file.path).inserted else { return }
            list.append(file)
        }

        // Instruction files: the user file, then every folder from home down to the project,
        // each followed by what it imports. AGENTS.md comes last: Claude Code reads it only
        // where no CLAUDE.md applies, unless a CLAUDE.md imports it.
        var chain: [String] = []
        var dir = directory
        while true {
            chain.append(dir)
            if dir == home || dir == "/" { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        func scope(_ depth: Int, _ dir: String) -> String { depth == 0 ? "Project" : "Parent · \(Format.abbreviatePath(dir))" }

        var claudeFiles: [(String, String)] = [(home + "/.claude/CLAUDE.md", "User")]
        for (depth, dir) in chain.enumerated().reversed() {
            for name in ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md"] {
                claudeFiles.append(("\(dir)/\(name)", scope(depth, dir)))
            }
        }
        var hasProjectClaudeFile = false
        for (path, fileScope) in claudeFiles {
            guard let file = envFile(path, fileScope), seen.insert(file.path).inserted else { continue }
            if fileScope != "User" { hasProjectClaudeFile = true }
            report.instructions.append(file)
            for imported in imports(of: path, home: home, depth: 1, seen: &seen) {
                report.instructions.append(imported)
            }
        }
        for (depth, dir) in chain.enumerated().reversed() {
            guard var file = envFile("\(dir)/AGENTS.md", scope(depth, dir)), seen.insert(file.path).inserted else { continue }
            if hasProjectClaudeFile {
                file.skipped = true
                file.note = "Not read: a CLAUDE.md applies here and does not import it"
            }
            report.instructions.append(file)
        }

        for (base, baseScope) in [(home + "/.claude", "User"), (directory + "/.claude", "Project")] {
            for path in markdown(in: base + "/rules", recursive: true) {
                guard var file = envFile(path, baseScope), seen.insert(file.path).inserted else { continue }
                if let globs = frontmatterList(path, key: "paths"), !globs.isEmpty {
                    file.onDemand = true
                    file.note = "Loads when Claude touches " + globs.joined(separator: ", ")
                }
                report.rules.append(file)
            }
            for path in markdown(in: base + "/agents", recursive: true) { add(&report.agents, path, baseScope) }
            for path in markdown(in: base + "/commands", recursive: true) { add(&report.commands, path, baseScope) }
            for path in skillFiles(in: base + "/skills") {
                add(&report.skills, path, path.contains("/skills/synced/") ? "Synced from claude.ai" : baseScope)
            }
            for path in files(in: base + "/workflows", suffix: ".js") { add(&report.workflows, path, baseScope) }
            for path in markdown(in: base + "/output-styles", recursive: false) { add(&report.outputStyles, path, baseScope) }
        }

        // Each subagent's own memory: user, project and project-local scopes.
        for (base, memoryScope) in [(home + "/.claude/agent-memory", "User"),
                                    (directory + "/.claude/agent-memory", "Project"),
                                    (directory + "/.claude/agent-memory-local", "Project, local")] {
            for agent in ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted() where isDirectory("\(base)/\(agent)") {
                let notes = markdown(in: "\(base)/\(agent)", recursive: false)
                let index = "\(base)/\(agent)/MEMORY.md"
                guard var file = envFile(fm.fileExists(atPath: index) ? index : notes.first ?? "", "\(memoryScope) · \(agent)"),
                      seen.insert(file.path).inserted else { continue }
                file.note = "\(notes.count) note\(notes.count == 1 ? "" : "s"), read when the \(agent) agent starts"
                report.agentMemory.append(file)
            }
        }

        // Other Markdown at the top of the project (README, plans, notes).
        for path in markdown(in: directory, recursive: false) { add(&report.docs, path, "Project") }

        // Auto-memory for this folder.
        let slug = String(directory.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let memoryDir = "\(home)/.claude/projects/\(slug)/memory"
        report.memoryIndex = envFile(memoryDir + "/MEMORY.md", "Memory index")
        report.memoryFiles = markdown(in: memoryDir, recursive: false)
            .filter { !$0.hasSuffix("/MEMORY.md") }
            .compactMap { envFile($0, "Memory") }

        // MCP servers. Only the name and where it points; arguments and env can hold secrets.
        if let root = json(home + "/.claude.json") {
            report.mcp += servers(root["mcpServers"], scope: "User")
            if let project = (root["projects"] as? [String: Any])?[directory] as? [String: Any] {
                report.mcp += servers(project["mcpServers"], scope: "Local")
            }
        }
        report.mcp += servers(json(directory + "/.mcp.json")?["mcpServers"], scope: "Project")
        report.mcp += servers(json(managedDirectory + "/managed-mcp.json")?["mcpServers"], scope: "Managed")

        // Organisation policy present on this Mac.
        for name in ["managed-settings.json", "managed-mcp.json", "CLAUDE.md"] {
            if let file = envFile("\(managedDirectory)/\(name)", "Managed") { report.managed.append(file) }
        }
        for path in files(in: managedDirectory + "/managed-settings.d", suffix: ".json") {
            if let file = envFile(path, "Managed") { report.managed.append(file) }
        }
        for name in ["remote-settings.json", "policy-limits.json"] {
            if let file = envFile("\(home)/.claude/\(name)", "From your organisation") { report.managed.append(file) }
        }
        report.keybindings = envFile(home + "/.claude/keybindings.json", "User")

        // Settings, lowest precedence first so later files win, as in Claude Code.
        let settingsFiles = [
            (home + "/.claude/settings.json", "User"),
            (home + "/.claude/settings.local.json", "User, local"),
            (directory + "/.claude/settings.json", "Project"),
            (directory + "/.claude/settings.local.json", "Project, local"),
        ] + ([managedDirectory + "/managed-settings.json"]
             + files(in: managedDirectory + "/managed-settings.d", suffix: ".json")).map { ($0, "Managed") }
        var seenSettings = Set<String>()
        var pluginState: [String: Bool] = [:]
        var envKeys = Set<String>()
        for (path, fileScope) in settingsFiles {
            guard seenSettings.insert(path).inserted, let file = envFile(path, fileScope), let s = json(path) else { continue }
            let p = s["permissions"] as? [String: Any] ?? [:]
            report.settings.append(PermissionRules(
                file: file,
                allow: (p["allow"] as? [Any])?.count ?? 0,
                deny: (p["deny"] as? [Any])?.count ?? 0,
                ask: (p["ask"] as? [Any])?.count ?? 0))
            if let m = s["model"] as? String { report.defaultModel = m }
            if let e = s["effortLevel"] as? String { report.defaultEffort = e }
            if let mode = p["defaultMode"] as? String { report.defaultMode = mode }
            if let style = s["outputStyle"] as? String { report.outputStyle = style }
            for dir in p["additionalDirectories"] as? [String] ?? [] where !report.additionalDirectories.contains(dir) {
                report.additionalDirectories.append(dir)
            }
            if let sandbox = s["sandbox"] as? [String: Any], let on = sandbox["enabled"] as? Bool { report.sandboxEnabled = on }
            if let auto = s["autoMode"] as? [String: Any] {
                report.autoModeEntries = auto.values.reduce(0) { $0 + (($1 as? [Any])?.count ?? 0) }
            }
            if let line = s["statusLine"] as? [String: Any], let command = line["command"] as? String {
                report.statusLine = Format.abbreviatePath(command)
            }
            for key in (s["env"] as? [String: Any] ?? [:]).keys { envKeys.insert(key) }
            for (plugin, on) in s["enabledPlugins"] as? [String: Any] ?? [:] {
                if let on = on as? Bool { pluginState[plugin] = on }
            }
            for (event, groups) in s["hooks"] as? [String: Any] ?? [:] {
                for (g, group) in (groups as? [[String: Any]] ?? []).enumerated() {
                    for (h, hook) in (group["hooks"] as? [[String: Any]] ?? []).enumerated() {
                        report.hooks.append(HookEntry(
                            id: "\(path)-\(event)-\(g)-\(h)",
                            event: event,
                            matcher: group["matcher"] as? String ?? "",
                            command: Format.abbreviatePath(hook["command"] as? String
                                                           ?? (hook["url"] as? String).flatMap { URL(string: $0)?.host }.map { "http · \($0)" }   // a URL can carry a token
                                                           ?? hook["type"] as? String ?? ""),
                            scope: fileScope))
                    }
                }
            }
        }
        report.envKeys = envKeys.sorted()
        report.plugins = pluginState.filter(\.value).map(\.key).sorted()
        report.pluginDetails = plugins(home: home, state: pluginState)
        for plugin in report.pluginDetails where plugin.enabled {
            for event in plugin.hookEvents {
                report.hooks.append(HookEntry(id: "\(plugin.name)-\(event)", event: event, matcher: "",
                                              command: "from plugin \(plugin.name)", scope: "Plugin"))
            }
        }
        report.hooks.sort { ($0.event, $0.command) < ($1.event, $1.command) }
        return report
    }

    static func read(_ file: EnvFile, limit: Int = 300_000) -> String {
        guard let handle = FileHandle(forReadingAtPath: file.path) else { return "Could not read this file." }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: limit)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        return file.bytes > limit ? text + "\n\n… truncated" : text
    }

    // MARK: imports

    /// Files a CLAUDE.md pulls in with `@path`, followed four hops deep as Claude Code does.
    /// Code blocks and inline code are skipped; a token counts only if the file exists.
    static func imports(of path: String, home: String, depth: Int, seen: inout Set<String>) -> [EnvFile] {
        guard depth <= 4, let data = fm.contents(atPath: path), data.count < 1_000_000 else { return [] }
        let base = (path as NSString).deletingLastPathComponent
        let importer = (path as NSString).lastPathComponent
        var out: [EnvFile] = []
        var inFence = false
        for raw in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); continue }
            if inFence { continue }
            // Drop inline code spans, so `@example` in backticks is not an import.
            var line = ""
            var inCode = false
            for ch in raw {
                if ch == "`" { inCode.toggle(); line.append(" ") } else if !inCode { line.append(ch) }
            }
            for word in line.split(whereSeparator: \.isWhitespace) where word.hasPrefix("@") && word.count > 1 {
                var target = String(word.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)]}'\""))
                if target.hasPrefix("~/") { target = home + target.dropFirst(1) }
                else if !target.hasPrefix("/") { target = base + "/" + target }
                target = (target as NSString).standardizingPath
                guard var file = envFile(target, "Imported by \(importer)"), seen.insert(file.path).inserted else { continue }
                file.note = "Imported by \(Format.abbreviatePath(path))"
                out.append(file)
                out += imports(of: target, home: home, depth: depth + 1, seen: &seen)
            }
        }
        return out
    }

    // MARK: plugins

    /// Installed plugins, from Claude Code's install records, each opened to see what it adds.
    static func plugins(home: String, state: [String: Bool]) -> [PluginInfo] {
        guard let root = json(home + "/.claude/plugins/installed_plugins.json"),
              let installed = root["plugins"] as? [String: Any] else { return [] }
        return installed.keys.sorted().compactMap { name in
            guard let records = installed[name] as? [[String: Any]],
                  let record = records.first(where: { $0["scope"] as? String == "user" }) ?? records.first,
                  let path = record["installPath"] as? String else { return nil }
            var info = PluginInfo(name: name, version: record["version"] as? String ?? "",
                                  enabled: state[name] ?? false, installPath: path)
            let manifest = json(path + "/.claude-plugin/plugin.json") ?? [:]
            info.skills = skillFiles(in: path + "/skills").map {
                (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent
            }
            info.agents = markdown(in: path + "/agents", recursive: true).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            info.commands = markdown(in: path + "/commands", recursive: true).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            let hooks = (json(path + "/hooks/hooks.json")?["hooks"] ?? manifest["hooks"]) as? [String: Any] ?? [:]
            info.hookEvents = hooks.keys.sorted()
            let mcp = (json(path + "/.mcp.json")?["mcpServers"] ?? json(path + "/.mcp.json") ?? manifest["mcpServers"]) as? [String: Any] ?? [:]
            info.mcpServers = mcp.keys.sorted()
            let lsp = (json(path + "/.lsp.json") ?? manifest["lspServers"]) as? [String: Any] ?? [:]
            info.lspServers = lsp.keys.sorted()
            if let data = fm.contents(atPath: path + "/monitors/monitors.json"),
               let value = try? JSONSerialization.jsonObject(with: data) {
                info.monitors = (value as? [Any])?.count
                    ?? ((value as? [String: Any])?["monitors"] as? [Any])?.count
                    ?? (value as? [String: Any])?.count ?? 0
            }
            info.outputStyles = markdown(in: path + "/output-styles", recursive: false).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            info.executables = ((try? fm.contentsOfDirectory(atPath: path + "/bin")) ?? []).filter { !$0.hasPrefix(".") }.sorted()
            return info
        }
    }

    // MARK: helpers

    private static func json(_ path: String) -> [String: Any]? {
        guard let data = fm.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func envFile(_ path: String, _ scope: String) -> EnvFile? {
        guard !path.isEmpty, !isDirectory(path), let attrs = try? fm.attributesOfItem(atPath: path) else { return nil }
        return EnvFile(path: path, scope: scope, bytes: (attrs[.size] as? NSNumber)?.intValue ?? 0)
    }

    private static func markdown(in dir: String, recursive: Bool) -> [String] {
        files(in: dir, suffix: ".md", recursive: recursive)
    }

    private static func files(in dir: String, suffix: String, recursive: Bool = false) -> [String] {
        guard isDirectory(dir) else { return [] }
        let names: [String]
        if recursive {
            names = (fm.enumerator(atPath: dir)?.allObjects as? [String]) ?? []
        } else {
            names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        }
        return names.filter { $0.lowercased().hasSuffix(suffix) }.sorted().prefix(200).map { "\(dir)/\($0)" }
    }

    /// Skills are folders holding a SKILL.md, nested up to three levels (synced skills sit in
    /// `skills/synced/<account>/<skill>/`).
    private static func skillFiles(in dir: String, depth: Int = 0) -> [String] {
        var out: [String] = []
        for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where !name.hasPrefix(".") {
            let child = "\(dir)/\(name)"
            if fm.fileExists(atPath: child + "/SKILL.md") {
                out.append(child + "/SKILL.md")
            } else if depth < 2, isDirectory(child) {
                out += skillFiles(in: child, depth: depth + 1)
            }
        }
        return out
    }

    /// A list value from a Markdown file's YAML front matter: `key: [a, b]`, `key: a`, or an indented `- a` list.
    static func frontmatterList(_ path: String, key: String) -> [String]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 8_000)) ?? Data(), as: UTF8.self)
        let lines = head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        func clean(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
        var i = 1
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces) != "---" {
            let line = lines[i]
            if line.hasPrefix(key + ":") {
                let value = line.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("[") {
                    return value.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",").map { clean(String($0)) }.filter { !$0.isEmpty }
                }
                if !value.isEmpty { return [clean(value)] }
                var list: [String] = []
                var j = i + 1
                while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("- ") {
                    list.append(clean(String(lines[j].trimmingCharacters(in: .whitespaces).dropFirst(2))))
                    j += 1
                }
                return list
            }
            i += 1
        }
        return nil
    }

    private static func servers(_ value: Any?, scope: String) -> [MCPServer] {
        guard let dict = value as? [String: Any] else { return [] }
        return dict.keys.sorted().map { name in
            let config = dict[name] as? [String: Any] ?? [:]
            let url = config["url"] as? String
            let command = config["command"] as? String
            let transport = config["type"] as? String ?? (url != nil ? "http" : "stdio")
            let target = url.flatMap { URL(string: $0)?.host } ?? command.map { ($0 as NSString).lastPathComponent } ?? ""
            return MCPServer(name: name, scope: scope, transport: transport, target: target)
        }
    }
}
