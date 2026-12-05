import Foundation

/// A made-up chat's environment, for `--render-environment --demo`. Nothing in it is read from
/// this Mac, so a screenshot of it shows no one's real files.
enum EnvironmentDemo {
    static var facts: SessionFacts {
        var f = SessionFacts()
        f.model = "claude-opus-5-5"
        f.effort = "high"
        f.contextTokens = 61_200
        f.contextWindow = 1_000_000
        f.contextPercent = "6%"
        f.version = "2.1.335"
        f.kind = "interactive"
        f.permissionMode = "auto"
        f.terminal = "ttys004 · pid 48211"
        f.folder = "~/projects/harbor"
        f.gitBranch = "main"
        f.sessionId = "5f1c2a9e-demo"
        return f
    }

    static var report: EnvironmentReport {
        var r = EnvironmentReport()
        r.directory = "/Users/demo/projects/harbor"
        r.isGitRepo = true
        r.instructions = [
            EnvFile(path: "/Users/demo/.claude/CLAUDE.md", scope: "User", bytes: 6_400),
            EnvFile(path: "/Users/demo/projects/harbor/CLAUDE.md", scope: "Project", bytes: 1_100),
            EnvFile(path: "/Users/demo/projects/harbor/AGENTS.md", scope: "Imported by CLAUDE.md", bytes: 4_800,
                    note: "Imported by ~/projects/harbor/CLAUDE.md"),
        ]
        r.rules = [EnvFile(path: "/Users/demo/projects/harbor/.claude/rules/migrations.md", scope: "Project", bytes: 900,
                           note: "Loads when Claude touches db/migrations/**", onDemand: true)]
        r.docs = [EnvFile(path: "/Users/demo/projects/harbor/README.md", scope: "Project", bytes: 7_300)]
        r.memoryIndex = EnvFile(path: "/Users/demo/.claude/projects/-Users-demo-projects-harbor/memory/MEMORY.md", scope: "Memory index", bytes: 420)
        r.memoryFiles = [
            EnvFile(path: "/Users/demo/.claude/projects/-Users-demo-projects-harbor/memory/deploys-need-a-tag.md", scope: "Memory", bytes: 610),
            EnvFile(path: "/Users/demo/.claude/projects/-Users-demo-projects-harbor/memory/tests-run-offline.md", scope: "Memory", bytes: 380),
        ]
        r.agentMemory = [EnvFile(path: "/Users/demo/.claude/agent-memory/reviewer/MEMORY.md", scope: "User · reviewer", bytes: 2_100,
                                 note: "6 notes, read when the reviewer agent starts")]
        r.agents = [EnvFile(path: "/Users/demo/.claude/agents/reviewer.md", scope: "User", bytes: 2_900)]
        r.skills = [EnvFile(path: "/Users/demo/.claude/skills/release-notes/SKILL.md", scope: "User", bytes: 3_300)]
        r.mcp = [MCPServer(name: "notes", scope: "User", transport: "stdio", target: "notes-mcp"),
                 MCPServer(name: "tickets", scope: "Project", transport: "http", target: "tickets.example.com")]
        r.hooks = [HookEntry(id: "h1", event: "PreToolUse", matcher: "Bash", command: "~/.claude/hooks/guard.sh", scope: "User"),
                   HookEntry(id: "h2", event: "Stop", matcher: "", command: "~/.claude/hooks/notify.sh", scope: "User")]
        r.pluginDetails = [PluginInfo(name: "swift-lsp@claude-plugins-official", version: "1.0.0", enabled: true, installPath: "",
                                      lspServers: ["sourcekit-lsp"]),
                           PluginInfo(name: "posthog@claude-plugins-official", version: "1.1.67", enabled: false, installPath: "",
                                      skills: ["insights", "flags"], mcpServers: ["posthog"])]
        r.plugins = ["swift-lsp@claude-plugins-official"]
        r.settings = [PermissionRules(file: EnvFile(path: "/Users/demo/.claude/settings.json", scope: "User", bytes: 5_700), allow: 4, deny: 1, ask: 0),
                      PermissionRules(file: EnvFile(path: "/Users/demo/projects/harbor/.claude/settings.local.json", scope: "Project, local", bytes: 300),
                                      allow: 6, deny: 0, ask: 0)]
        r.defaultModel = "opus"
        r.defaultEffort = "high"
        r.autoModeEntries = 24
        r.statusLine = "~/.agentdeck/statusline.sh"
        r.envKeys = ["BASH_DEFAULT_TIMEOUT_MS"]
        return r
    }

    static var recorded: RecordedEnvironment {
        var e = RecordedEnvironment()
        e.requests = 214
        e.harnessVersion = "2.1.335"
        e.model = "claude-opus-5-5"
        e.modelName = "Opus 5.5"
        e.knowledgeCutoff = "June 2026"
        e.effort = "high"
        e.maxTokens = 128_000
        e.thinking = "adaptive"
        e.contextEdits = ["clear_thinking_20251015"]
        e.betas = (1...18).map { "feature-\($0)" }
        e.systemPrompt = ["You are Claude Code, Anthropic's official CLI for Claude.",
                          "Rules for using tools, writing code and talking to you. " + String(repeating: "Prefer the dedicated tool over a shell command. Keep changes small. ", count: 150),
                          "Facts about this Mac and this folder. " + String(repeating: "Platform: macOS. The folder is a git repository. ", count: 22)]
        e.tools = ["Agent", "AskUserQuestion", "Bash", "Edit", "Read", "Skill", "ToolSearch", "Write"].map {
            RecordedEnvironment.Tool(name: $0, description: String(repeating: "How to use \($0). ", count: 40))
        } + [RecordedEnvironment.Tool(name: "mcp__notes__search", description: "Search saved notes.")]
        e.deferredNames = ["WebSearch", "WebFetch", "NotebookEdit", "EnterPlanMode", "Monitor",
                           "mcp__notes__store", "mcp__claude_ai_Calendar__list_events", "mcp__claude-in-chrome__navigate"]
        e.loadedOnDemand = [RecordedEnvironment.Tool(name: "WebSearch", description: "Search the web.")]
        e.failedMcpServers = ["tickets"]
        e.mcpInstructions = ["claude-in-chrome": "Load the browser tools in one search before using them."]
        e.instructionFiles = [
            .init(path: "/Users/demo/.claude/CLAUDE.md", kind: "User", content: String(repeating: "x", count: 6_400), nested: false, epoch: 0),
            .init(path: "/Users/demo/projects/harbor/CLAUDE.md", kind: "Project", content: String(repeating: "x", count: 1_100), nested: false, epoch: 0),
            .init(path: "/Users/demo/projects/harbor/AGENTS.md", kind: "Project", content: String(repeating: "x", count: 4_800), nested: false, epoch: 0),
            .init(path: "/Users/demo/.claude/projects/-Users-demo-projects-harbor/memory/MEMORY.md", kind: "AutoMem",
                  content: String(repeating: "x", count: 420), nested: false, epoch: 0),
            .init(path: "/Users/demo/projects/harbor/web/CLAUDE.md", kind: "Project", content: String(repeating: "x", count: 1_600), nested: true, epoch: 0),
        ]
        e.compactions = 1
        e.skillNames = ["release-notes", "code-review", "simplify", "loop", "anthropic-skills:pdf"]
        e.skillListing = "- release-notes: Draft release notes from merged pull requests.\n- code-review: Review the current diff."
        e.invokedSkills = [.init(name: "code-review", source: "bundled:code-review", content: String(repeating: "Review steps. ", count: 300))]
        e.agentTypes = ["general-purpose", "Explore", "Plan", "reviewer"]
        e.builtInAgentTypes = ["general-purpose", "Explore", "Plan"]
        e.agentListing = ["reviewer": "Independent review of a finished diff."]
        e.workingDirectory = "/Users/demo/projects/harbor"
        e.platform = "darwin"
        e.shell = "zsh"
        e.osVersion = "Darwin 25.6.0"
        e.date = "2026-12-03"
        e.sessionContext = ["gitStatus": "Current branch: main\nStatus: (clean)"]
        e.signedInToOrganization = true
        e.permissionModes = ["default", "auto"]
        e.autoModeSeen = true
        e.denials = ["permission-rule": 2, "user-rejected": 1]
        e.hookRuns = ["~/.claude/hooks/notify.sh": 38]
        e.hookBlocks = [.init(id: 0, event: "PreToolUse", message: "guard.sh: this command may cost money; ask first.")]
        var cost = RecordedEnvironment.Cost()
        cost.totalUSD = 7.42
        cost.apiSeconds = 1_140
        cost.toolSeconds = 341
        cost.linesAdded = 412
        cost.linesRemoved = 96
        cost.byModel = ["claude-opus-5-5": 7.31, "claude-haiku-5-5": 0.11]
        e.cost = cost
        return e
    }
}
