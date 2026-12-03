import XCTest
@testable import AgentDeck

/// The config side, against a made-up home folder so nothing on this Mac is read.
final class EnvironmentInspectorTests: XCTestCase {
    private var root = ""
    private var home: String { root + "/home" }
    private var project: String { home + "/code/app" }
    private var managed: String { root + "/managed" }

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "env-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func write(_ path: String, _ text: String) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func inspect() -> EnvironmentReport {
        EnvironmentInspector.inspect(project, home: home, managedDirectory: managed)
    }

    func testImportsAreFollowedAndAgentsMdIsSkippedUnlessImported() {
        write(home + "/.claude/CLAUDE.md", "Global rules.")
        write(project + "/CLAUDE.md", "See @AGENTS.md and @docs/style.md.\n`@not-an-import.md`\n```\n@also-not.md\n```\nmail me@example.com")
        write(project + "/AGENTS.md", "How to work. @docs/deep.md")
        write(project + "/docs/style.md", "Style.")
        write(project + "/docs/deep.md", "Deep.")
        write(project + "/not-an-import.md", "x")
        write(project + "/also-not.md", "x")
        write(home + "/code/AGENTS.md", "Parent folder agents file.")

        let report = inspect()
        let names = report.instructions.map { Format.abbreviatePath($0.path).replacingOccurrences(of: home, with: "~") }
        XCTAssertTrue(report.instructions.contains { $0.path.hasSuffix("/app/AGENTS.md") && !$0.skipped && $0.scope.hasPrefix("Imported") }, "\(names)")
        XCTAssertTrue(report.instructions.contains { $0.path.hasSuffix("/docs/style.md") })
        XCTAssertTrue(report.instructions.contains { $0.path.hasSuffix("/docs/deep.md") }, "imports of imports")
        XCTAssertFalse(report.instructions.contains { $0.path.hasSuffix("not-an-import.md") }, "inline code is not an import")
        XCTAssertFalse(report.instructions.contains { $0.path.hasSuffix("also-not.md") }, "code blocks are not imports")
        let parentAgents = report.instructions.first { $0.path.hasSuffix("/code/AGENTS.md") }
        XCTAssertEqual(parentAgents?.skipped, true, "a CLAUDE.md applies, so a stray AGENTS.md is not read")
        // Parents come before the project, and the user file first.
        XCTAssertTrue(report.instructions.first?.path.hasSuffix("/.claude/CLAUDE.md") == true)
    }

    func testAgentsMdIsReadWhereNoClaudeMdApplies() {
        write(project + "/AGENTS.md", "Only this.")
        let file = inspect().instructions.first { $0.path.hasSuffix("AGENTS.md") }
        XCTAssertEqual(file?.skipped, false)
    }

    func testPathScopedRulesRecursiveAgentsAndSyncedSkills() {
        write(project + "/.claude/rules/db.md", "---\npaths:\n  - \"db/**\"\n  - migrations/*.sql\n---\nCareful.")
        write(project + "/.claude/rules/always.md", "Always.")
        write(home + "/.claude/rules/inline.md", "---\npaths: [\"src/**\", lib/**]\n---\nx")
        write(home + "/.claude/agents/review/security.md", "---\nname: security\n---")
        write(home + "/.claude/skills/synced/acct/pdf/SKILL.md", "pdf")
        write(home + "/.claude/skills/mine/SKILL.md", "mine")

        let report = inspect()
        let db = report.rules.first { $0.path.hasSuffix("db.md") }
        XCTAssertEqual(db?.onDemand, true)
        XCTAssertEqual(db?.note, "Loads when Claude touches db/**, migrations/*.sql")
        XCTAssertEqual(report.rules.first { $0.path.hasSuffix("inline.md") }?.note, "Loads when Claude touches src/**, lib/**")
        XCTAssertEqual(report.rules.first { $0.path.hasSuffix("always.md") }?.onDemand, false)
        XCTAssertTrue(report.agents.contains { $0.path.hasSuffix("review/security.md") })
        XCTAssertEqual(Set(report.skills.map(\.displayName)), ["pdf", "mine"])
        XCTAssertEqual(report.skills.first { $0.displayName == "pdf" }?.scope, "Synced from claude.ai")
        XCTAssertEqual(report.instructionTokens, "Always.".count / 4, "path-scoped rules do not count toward the start")
    }

    func testPluginsAreOpenedToSeeWhatTheyAdd() {
        let install = home + "/.claude/plugins/cache/market/kit/1.0.0"
        write(home + "/.claude/plugins/installed_plugins.json", """
        {"version": 2, "plugins": {"kit@market": [{"scope": "user", "installPath": "\(install)", "version": "1.0.0"}],
                                   "off@market": [{"scope": "user", "installPath": "\(root)/nowhere", "version": "2"}]}}
        """)
        write(install + "/.claude-plugin/plugin.json", "{\"name\": \"kit\", \"lspServers\": {\"sourcekit\": {\"command\": \"x\"}}}")
        write(install + "/skills/alpha/SKILL.md", "a")
        write(install + "/agents/helper.md", "h")
        write(install + "/hooks/hooks.json", "{\"hooks\": {\"PreToolUse\": [], \"Stop\": []}}")
        write(install + "/.mcp.json", "{\"mcpServers\": {\"kitdb\": {\"command\": \"kitdb\", \"env\": {\"TOKEN\": \"secret\"}}}}")
        write(install + "/bin/kit", "#!/bin/sh")
        write(home + "/.claude/settings.json", "{\"enabledPlugins\": {\"kit@market\": true, \"off@market\": false}}")

        let report = inspect()
        XCTAssertEqual(report.plugins, ["kit@market"])
        let kit = report.pluginDetails.first { $0.name == "kit@market" }
        XCTAssertEqual(kit?.enabled, true)
        XCTAssertEqual(kit?.skills, ["alpha"])
        XCTAssertEqual(kit?.agents, ["helper"])
        XCTAssertEqual(kit?.hookEvents, ["PreToolUse", "Stop"])
        XCTAssertEqual(kit?.mcpServers, ["kitdb"])
        XCTAssertEqual(kit?.lspServers, ["sourcekit"])
        XCTAssertEqual(kit?.executables, ["kit"])
        XCTAssertEqual(report.pluginDetails.first { $0.name == "off@market" }?.enabled, false)
        XCTAssertTrue(report.hooks.contains { $0.scope == "Plugin" && $0.event == "Stop" })
    }

    func testSettingsManagedPolicyAndAgentMemory() {
        write(home + "/.claude/settings.json", """
        {"model": "opus", "outputStyle": "Explanatory", "env": {"SECRET_TOKEN": "abc"},
         "permissions": {"allow": ["Bash(ls:*)"], "defaultMode": "acceptEdits", "additionalDirectories": ["/data"]},
         "sandbox": {"enabled": true}, "autoMode": {"environment": ["a", "b"]},
         "statusLine": {"type": "command", "command": "/bin/echo"}}
        """)
        write(managed + "/managed-settings.json", "{\"model\": \"sonnet\", \"permissions\": {\"deny\": [\"WebFetch\"]}}")
        write(managed + "/managed-settings.d/10-extra.json", "{}")
        write(home + "/.claude/agent-memory/reviewer/MEMORY.md", "index")
        write(home + "/.claude/agent-memory/reviewer/note.md", "n")
        write(home + "/.claude/output-styles/terse.md", "Be terse.")

        let report = inspect()
        XCTAssertEqual(report.defaultModel, "sonnet", "managed policy wins")
        XCTAssertEqual(report.defaultMode, "acceptEdits")
        XCTAssertEqual(report.outputStyle, "Explanatory")
        XCTAssertEqual(report.envKeys, ["SECRET_TOKEN"])
        XCTAssertEqual(report.additionalDirectories, ["/data"])
        XCTAssertEqual(report.sandboxEnabled, true)
        XCTAssertEqual(report.autoModeEntries, 2)
        XCTAssertEqual(report.statusLine, "/bin/echo")
        XCTAssertEqual(report.managed.map(\.name), ["managed-settings.json", "10-extra.json"])
        XCTAssertEqual(report.settings.last?.deny, 0, "the drop-in is the last settings file")
        XCTAssertEqual(report.agentMemory.first?.scope, "User · reviewer")
        XCTAssertEqual(report.agentMemory.first?.note, "2 notes, read when the reviewer agent starts")
        XCTAssertEqual(report.outputStyles.map(\.displayName), ["terse.md"])
    }

    func testPrivacyModeHidesTextPathsAndNames() {
        write(project + "/CLAUDE.md", "Secret project rules.")
        write(project + "/.claude/rules/db.md", "---\npaths: [\"clients/acme/**\"]\n---\nx")
        write(home + "/.claude/agents/acme-auditor.md", "x")
        var recorded = RecordedEnvironment()
        recorded.requests = 1
        recorded.systemPrompt = ["The user's email is someone@example.com."]
        recorded.sessionContext = ["userEmail": "someone@example.com", "gitStatus": "branch acme-launch"]
        recorded.skillNames = ["acme-release"]
        recorded.instructionFiles = [.init(path: project + "/CLAUDE.md", kind: "Project", content: "Secret project rules.", nested: false, epoch: 0)]
        recorded.tools = [.init(name: "mcp__acme-crm__lookup", description: "Look up a client.")]
        recorded.hookBlocks = [.init(id: 0, event: "Stop", message: "acme is confidential")]
        recorded.skillNames += ["acme-unlisted", "acmeplug:deploy", "code-review"]
        recorded.agentTypes = ["Explore", "acme-auditor", "acmeplug:checker"]
        recorded.builtInAgentTypes = ["Explore"]
        write(project + "/ACME-ROADMAP.md", "x")
        write(project + "/CLAUDE.local.md", "See @notes/acme-plan.md")
        write(project + "/notes/acme-plan.md", "x")
        write(home + "/.claude/skills/acme-release/SKILL.md", "x")
        write(home + "/.claude.json", "{\"mcpServers\": {\"acme-crm\": {\"command\": \"/opt/acme/crm\"}}}")

        var facts = SessionFacts()
        facts.sessionId = "session-secret"
        facts.folder = "~/project-1"
        let sections = ClaudeStack.build(report: inspect(), recorded: recorded, facts: facts, privacy: true)
        let shown = sections.flatMap { section in
            [section.summary] + section.groups.flatMap { group in
                [group.title ?? "", group.note ?? ""] + group.items.flatMap { item -> [String] in
                    var text = [item.name, item.detail, item.tag ?? "", item.note ?? "", item.warning ?? ""]
                    if case .text(let title, let body) = item.body { text += [title, body] }
                    if case .file(let file) = item.body { text.append(file.path) }
                    return text
                }
            }
        }.joined(separator: "\n")
        XCTAssertTrue(shown.contains("code-review"), "a built-in skill keeps its name")
        for secret in ["someone@example.com", "acme", "Secret project rules", "session-secret", root, "/opt/"] {
            XCTAssertFalse(shown.localizedCaseInsensitiveContains(secret), "Privacy Mode shows \(secret)")
        }
    }
}
