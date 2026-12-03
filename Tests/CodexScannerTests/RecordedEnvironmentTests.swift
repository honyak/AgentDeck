import XCTest
@testable import AgentDeck

final class RecordedEnvironmentTests: XCTestCase {
    private func line(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func attachment(_ object: [String: Any]) -> Data {
        line(["type": "attachment", "attachment": object])
    }

    func testRequestShapeAndParams() {
        let env = RecordedEnvironmentReader.parse(lines: [
            line(["type": "api-request-shape", "version": "2.1.335", "shape": [
                "system": [["type": "text", "text": "You are Claude Code."], ["type": "text", "text": "Rules."]],
                "tools": [["name": "Bash", "description": "Run a command."],
                          ["name": "DeferredToolPlaceholder", "description": ""],
                          ["name": "mcp__notes__search", "description": "Search notes."]]]]),
            line(["type": "api-request", "version": "2.1.335", "params": [
                "model": "claude-opus-5-5", "max_tokens": 128_000, "betas": ["a", "b"],
                "thinking": ["type": "adaptive"], "output_config": ["effort": "medium"],
                "context_management": ["edits": [["type": "clear_thinking_20251015"]]]]]),
        ])
        XCTAssertEqual(env.systemPrompt, ["You are Claude Code.", "Rules."])
        XCTAssertEqual(env.tools.map(\.name), ["Bash", "mcp__notes__search"])
        XCTAssertEqual(env.tools.last?.server, "notes")
        XCTAssertEqual(env.model, "claude-opus-5-5")
        XCTAssertEqual(env.effort, "medium")
        XCTAssertEqual(env.maxTokens, 128_000)
        XCTAssertEqual(env.thinking, "adaptive")
        XCTAssertEqual(env.betas, ["a", "b"])
        XCTAssertEqual(env.contextEdits, ["clear_thinking_20251015"])
        XCTAssertEqual(env.harnessVersion, "2.1.335")
        XCTAssertEqual(env.requests, 1)
        XCTAssertEqual(env.shapes, 1)
    }

    func testDeltasAddAndRemove() {
        let env = RecordedEnvironmentReader.parse(lines: [
            attachment(["type": "deferred_tools_delta", "addedNames": ["WebSearch", "mcp__a__x", "mcp__b__y"],
                        "pendingMcpServers": ["b"], "failedMcpServers": []]),
            attachment(["type": "deferred_tools_delta", "addedNames": ["Monitor"], "removedNames": ["mcp__b__y"],
                        "pendingMcpServers": [], "failedMcpServers": ["b"]]),
            attachment(["type": "agent_listing_delta", "isInitial": true, "addedTypes": ["Explore", "reviewer"],
                        "builtInTypes": ["Explore"], "addedLines": ["- reviewer: Reviews diffs."]]),
            attachment(["type": "agent_listing_delta", "addedTypes": ["Plan"], "removedTypes": ["reviewer"]]),
            attachment(["type": "mcp_instructions_delta", "addedNames": ["a", "c"], "addedBlocks": ["## a", "## c"]]),
            attachment(["type": "mcp_instructions_delta", "removedNames": ["c"]]),
            attachment(["type": "skill_listing", "isInitial": true, "names": ["one", "two"], "content": "- one\n- two"]),
            attachment(["type": "skill_listing", "names": ["three"], "content": "- three"]),
        ])
        XCTAssertEqual(env.deferredNames, ["WebSearch", "mcp__a__x", "Monitor"])
        XCTAssertEqual(env.failedMcpServers, ["b"])
        XCTAssertEqual(env.pendingMcpServers, [])
        XCTAssertEqual(env.agentTypes, ["Explore", "Plan"])
        XCTAssertEqual(env.builtInAgentTypes, ["Explore"])
        XCTAssertEqual(env.agentListing["reviewer"], "Reviews diffs.")
        XCTAssertEqual(env.mcpInstructions, ["a": "## a"])
        XCTAssertEqual(env.skillNames, ["one", "two", "three"])
        XCTAssertEqual(env.skillListing, "- one\n- two\n- three")
    }

    func testInstructionsAcrossACompaction() {
        let env = RecordedEnvironmentReader.parse(lines: [
            attachment(["type": "instructions", "files": [["path": "/p/CLAUDE.md", "type": "Project", "content": "old"]]]),
            attachment(["type": "nested_memory", "path": "/p/web/CLAUDE.md",
                        "content": ["path": "/p/web/CLAUDE.md", "type": "Project", "content": "nested"]]),
            line(["type": "system", "subtype": "compact_boundary"]),
            attachment(["type": "instructions", "files": [["path": "/p/CLAUDE.md", "type": "Project", "content": "new"]]]),
        ])
        XCTAssertEqual(env.compactions, 1)
        XCTAssertEqual(env.instructionFiles.map(\.path), ["/p/CLAUDE.md", "/p/web/CLAUDE.md"])
        XCTAssertEqual(env.instructionFiles.first?.content, "new")
        let nested = try? XCTUnwrap(env.instructionFiles.last)
        XCTAssertEqual(nested?.nested, true)
        XCTAssertEqual(nested?.epoch, 0, "loaded before the compaction, so the view marks it summarised away")
    }

    func testHooksPermissionsCostAndContext() {
        let env = RecordedEnvironmentReader.parse(lines: [
            line(["type": "permission-mode", "permissionMode": "default"]),
            line(["type": "permission-mode", "permissionMode": "default"]),
            line(["type": "permission-mode", "permissionMode": "auto"]),
            line(["type": "user", "toolDenialKind": "permission-rule"]),
            line(["type": "user", "toolDenialKind": "permission-rule"]),
            line(["type": "system", "subtype": "stop_hook_summary", "hookInfos": [["command": "/x/notify.sh"]],
                  "hookErrors": ["boom"], "hookAdditionalContext": []]),
            attachment(["type": "hook_blocking_error", "hookEvent": "PreToolUse",
                        "blockingError": ["blockingError": "No, ask first."]]),
            line(["type": "cost-state", "totalCostUSD": 1.5, "totalLinesAdded": 3, "totalAPIDuration": 4000,
                  "modelUsage": ["claude-opus-5-5": ["costUSD": 1.4]]]),
            attachment(["type": "environment", "snapshot": ["workingDirectory": "/p", "isWorktree": true, "platform": "darwin",
                                                            "additionalWorkingDirectories": ["/q"]]]),
            attachment(["type": "session_context", "context": ["gitStatus": "clean"]]),
            attachment(["type": "credential_org", "organizationUuid": "secret"]),
            attachment(["type": "invoked_skills", "skills": [["name": "review", "path": "bundled:review", "content": "Steps."]]]),
        ])
        XCTAssertEqual(env.permissionModes, ["default", "auto"])
        XCTAssertEqual(env.denials, ["permission-rule": 2])
        XCTAssertEqual(env.hookRuns, ["/x/notify.sh": 1])
        XCTAssertEqual(env.hookErrors, 1)
        XCTAssertEqual(env.hookBlocks.first?.message, "No, ask first.")
        XCTAssertEqual(env.cost?.totalUSD, 1.5)
        XCTAssertEqual(env.cost?.apiSeconds, 4)
        XCTAssertEqual(env.cost?.byModel["claude-opus-5-5"], 1.4)
        XCTAssertEqual(env.workingDirectory, "/p")
        XCTAssertTrue(env.isWorktree)
        XCTAssertEqual(env.additionalDirectories, ["/q"])
        XCTAssertEqual(env.sessionContext["gitStatus"], "clean")
        XCTAssertTrue(env.signedInToOrganization)
        XCTAssertEqual(env.invokedSkills.map(\.name), ["review"])
    }

    func testUnknownAndSidechainRecordsAreIgnored() {
        let env = RecordedEnvironmentReader.parse(lines: [
            line(["type": "something-new", "shape": ["tools": [["name": "X"]]]]),
            attachment(["type": "new_attachment_kind", "names": ["x"]]),
            line(["type": "attachment", "isSidechain": true, "attachment": ["type": "skill_listing", "isInitial": true, "names": ["sub"]]]),
            Data("not json".utf8),
        ])
        XCTAssertTrue(env.isEmpty)
        XCTAssertTrue(env.skillNames.isEmpty)
    }

    func testReaderFollowsAppendsAndStartsAgainWhenRewritten() throws {
        let path = NSTemporaryDirectory() + "recorded-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        func write(_ lines: [Data], append: Bool) throws {
            let data = lines.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
            if append, let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile(); handle.write(data); handle.closeFile()
            } else {
                try data.write(to: URL(fileURLWithPath: path))
            }
        }
        let reader = RecordedEnvironmentReader()
        try write([attachment(["type": "skill_listing", "isInitial": true, "names": ["one"]])], append: false)
        XCTAssertEqual(reader.update(path: path).skillNames, ["one"])

        // Half a line, then the rest: nothing is read until the line is whole.
        let next = attachment(["type": "skill_listing", "names": ["two"]])
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        handle.seekToEndOfFile(); handle.write(next.prefix(10)); handle.closeFile()
        XCTAssertEqual(reader.update(path: path).skillNames, ["one"])
        let rest = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        rest.seekToEndOfFile(); rest.write(next.dropFirst(10)); rest.write(Data([0x0A])); rest.closeFile()
        XCTAssertEqual(reader.update(path: path).skillNames, ["one", "two"])

        // A shorter file is a new one.
        try write([attachment(["type": "date", "date": "2026-12-03"])], append: false)
        let fresh = reader.update(path: path)
        XCTAssertEqual(fresh.skillNames, [])
        XCTAssertEqual(fresh.date, "2026-12-03")
    }

    func testServerName() {
        XCTAssertEqual(RecordedEnvironment.server(of: "mcp__claude_ai_Gmail__search"), "claude_ai_Gmail")
        XCTAssertEqual(RecordedEnvironment.server(of: "mcp__ai-workflow-knowledge__store_knowledge"), "ai-workflow-knowledge")
        XCTAssertNil(RecordedEnvironment.server(of: "Bash"))
        XCTAssertEqual(RecordedEnvironment.serverId("claude.ai Google Drive"), "claude_ai_Google_Drive")
        XCTAssertEqual(RecordedEnvironment.serverId("claude-in-chrome"), "claude-in-chrome")
        XCTAssertEqual(RecordedEnvironment.serverId("plugin:posthog:posthog"), "plugin_posthog_posthog")
        XCTAssertEqual(RecordedEnvironment.server(of: "mcp__plugin_posthog_posthog__query"), "plugin_posthog_posthog")
    }
}
