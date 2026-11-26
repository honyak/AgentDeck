import Foundation

struct EnvFile: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let scope: String
    let bytes: Int

    var name: String { (path as NSString).lastPathComponent }
    var shortPath: String { Format.abbreviatePath(path) }
    /// Rough size in tokens (about four characters each), to show what a file costs in context.
    var approxTokens: Int { bytes / 4 }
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

/// Everything on disk that shapes how a Claude Code session in one folder behaves.
struct EnvironmentReport: Equatable {
    var directory = ""
    var isGitRepo = false
    var instructions: [EnvFile] = []
    var rules: [EnvFile] = []
    var docs: [EnvFile] = []
    var memoryIndex: EnvFile?
    var memoryFiles: [EnvFile] = []
    var agents: [EnvFile] = []
    var skills: [EnvFile] = []
    var commands: [EnvFile] = []
    var mcp: [MCPServer] = []
    var hooks: [HookEntry] = []
    var plugins: [String] = []
    var settings: [PermissionRules] = []
    var defaultModel: String?
    var defaultEffort: String?

    var instructionTokens: Int { (instructions + rules).map(\.approxTokens).reduce(0, +) }
}

enum EnvironmentInspector {
    private static let fm = FileManager.default
    private static let home = NSHomeDirectory()

    /// Folders Claude Code has been used in, most useful first. Skips worktrees and scratch folders.
    static func knownProjects() -> [String] {
        guard let root = json(home + "/.claude.json"), let projects = root["projects"] as? [String: Any] else { return [home] }
        let paths = projects.keys.filter {
            !$0.contains("/.claude/worktrees/") && !$0.contains("scratch-workspaces") && isDirectory($0)
        }
        return paths.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func inspect(_ directory: String) -> EnvironmentReport {
        var report = EnvironmentReport()
        report.directory = directory
        report.isGitRepo = fm.fileExists(atPath: directory + "/.git")
        var seen = Set<String>()

        func add(_ list: inout [EnvFile], _ path: String, _ scope: String) {
            guard let file = envFile(path, scope), seen.insert(file.path).inserted else { return }
            list.append(file)
        }

        // Instruction files: the user file, then every folder from the project up to home.
        add(&report.instructions, home + "/.claude/CLAUDE.md", "User")
        var chain: [String] = []
        var dir = directory
        while true {
            chain.append(dir)
            if dir == home || dir == "/" { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        for (depth, dir) in chain.enumerated() {
            let scope = depth == 0 ? "Project" : "Parent · \(Format.abbreviatePath(dir))"
            for name in ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md", "AGENTS.md"] {
                add(&report.instructions, "\(dir)/\(name)", scope)
            }
        }

        for (base, scope) in [(home + "/.claude", "User"), (directory + "/.claude", "Project")] {
            for path in markdown(in: base + "/rules", recursive: true) { add(&report.rules, path, scope) }
            for path in markdown(in: base + "/agents", recursive: false) { add(&report.agents, path, scope) }
            for path in markdown(in: base + "/commands", recursive: true) { add(&report.commands, path, scope) }
            for path in skillFiles(in: base + "/skills") { add(&report.skills, path, scope) }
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

        // Settings, hooks, plugins.
        let settingsFiles = [
            (home + "/.claude/settings.json", "User"),
            (home + "/.claude/settings.local.json", "User, local"),
            (directory + "/.claude/settings.json", "Project"),
            (directory + "/.claude/settings.local.json", "Project, local"),
        ]
        var seenSettings = Set<String>()
        for (path, scope) in settingsFiles {
            guard seenSettings.insert(path).inserted, let file = envFile(path, scope), let s = json(path) else { continue }
            let p = s["permissions"] as? [String: Any] ?? [:]
            report.settings.append(PermissionRules(
                file: file,
                allow: (p["allow"] as? [Any])?.count ?? 0,
                deny: (p["deny"] as? [Any])?.count ?? 0,
                ask: (p["ask"] as? [Any])?.count ?? 0))
            if let m = s["model"] as? String { report.defaultModel = m }
            if let e = s["effortLevel"] as? String { report.defaultEffort = e }
            for (plugin, on) in s["enabledPlugins"] as? [String: Any] ?? [:] where on as? Bool == true {
                if !report.plugins.contains(plugin) { report.plugins.append(plugin) }
            }
            for (event, groups) in s["hooks"] as? [String: Any] ?? [:] {
                for (g, group) in (groups as? [[String: Any]] ?? []).enumerated() {
                    for (h, hook) in (group["hooks"] as? [[String: Any]] ?? []).enumerated() {
                        report.hooks.append(HookEntry(
                            id: "\(path)-\(event)-\(g)-\(h)",
                            event: event,
                            matcher: group["matcher"] as? String ?? "",
                            command: Format.abbreviatePath(hook["command"] as? String ?? hook["type"] as? String ?? ""),
                            scope: scope))
                    }
                }
            }
        }
        report.plugins.sort()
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
        guard !isDirectory(path), let attrs = try? fm.attributesOfItem(atPath: path) else { return nil }
        return EnvFile(path: path, scope: scope, bytes: (attrs[.size] as? NSNumber)?.intValue ?? 0)
    }

    private static func markdown(in dir: String, recursive: Bool) -> [String] {
        guard isDirectory(dir) else { return [] }
        let names: [String]
        if recursive {
            names = (fm.enumerator(atPath: dir)?.allObjects as? [String]) ?? []
        } else {
            names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        }
        return names.filter { $0.lowercased().hasSuffix(".md") }.sorted().prefix(200).map { "\(dir)/\($0)" }
    }

    /// Skills are folders holding a SKILL.md, sometimes nested one level down.
    private static func skillFiles(in dir: String) -> [String] {
        var out: [String] = []
        for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() {
            let child = "\(dir)/\(name)"
            if fm.fileExists(atPath: child + "/SKILL.md") {
                out.append(child + "/SKILL.md")
            } else if isDirectory(child) {
                for inner in ((try? fm.contentsOfDirectory(atPath: child)) ?? []).sorted()
                where fm.fileExists(atPath: "\(child)/\(inner)/SKILL.md") {
                    out.append("\(child)/\(inner)/SKILL.md")
                }
            }
        }
        return out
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
