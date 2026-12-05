import XCTest
@testable import AgentDeck

final class UsageHistoryTests: XCTestCase {
    private func json(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func reply(_ id: String, at: String, model: String = "claude-fable-5-2", input: Int = 0, output: Int,
                       read: Int = 0, written: Int = 0, tools: [[String: Any]] = []) -> String {
        json(["type": "assistant", "timestamp": at, "cwd": "/repo/.claude/worktrees/wf_1",
              "message": ["id": id, "model": model, "content": tools,
                          "usage": ["input_tokens": input, "output_tokens": output, "cache_read_input_tokens": read,
                                    "cache_creation_input_tokens": written]]])
    }

    private func write(_ lines: [String], to path: String, append: Bool = false) throws {
        let text = lines.joined(separator: "\n") + "\n"
        if append, let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try handle.close()
        } else {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    func testTimestampsParseWithoutAFormatter() {
        XCTAssertEqual(UsageHistory.seconds("2026-11-26T17:32:07.123Z"), 1_795_714_327)
        XCTAssertNil(UsageHistory.seconds("yesterday"))
        XCTAssertEqual(UsageHistory.day(1_795_714_327).count, 10)
    }

    func testRepliesCountOnceAndLaterReadsOnlyAddWhatIsNew() throws {
        let path = NSTemporaryDirectory() + "agentdeck-history-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let noon = "2026-11-20T12:00:00.000Z"
        try write([
            reply("m1", at: noon, input: 10, output: 5, read: 1000, written: 60_000),      // first request: never a rewrite
            reply("m1", at: noon, input: 10, output: 40, read: 1000, written: 60_000),     // the same reply, further along
            reply("m2", at: "2026-11-20T12:01:00.000Z", output: 7, read: 61_000,
                  tools: [["type": "tool_use", "name": "Skill", "input": ["skill": "posthog:creating-surveys"]],
                          ["type": "tool_use", "name": "mcp__easel__chart", "input": [:]]]),
            json(["type": "assistant", "timestamp": noon, "message": ["id": "x", "model": "<synthetic>", "usage": ["output_tokens": 999]]]),
        ], to: path)
        var store = HistoryStoreFile()
        XCTAssertTrue(UsageHistory.refresh(&store, paths: [path]))
        var report = UsageHistory.report(store, days: 3650, now: Date(timeIntervalSince1970: 1_795_714_327))
        XCTAssertEqual(report.total.output, 47)
        XCTAssertEqual(report.total.replies, 2)
        XCTAssertEqual(report.projects.map(\.name), ["/repo"])                             // worktree folded into its repo
        XCTAssertEqual(store.files[path]?.calls, ["plugin:posthog": 1, "mcp:easel": 1])
        XCTAssertFalse(report.findings.contains { $0.id == "rewrites" })

        // Nothing new: nothing read, nothing counted twice.
        XCTAssertFalse(UsageHistory.refresh(&store, paths: [path]))
        // A cold pick-up writes the whole context again, then a heavy turn, then a compaction.
        try write([
            reply("m3", at: "2026-11-20T15:00:00.000Z", output: 1, read: 0, written: 70_000),
            reply("m4", at: "2026-11-20T15:01:00.000Z", output: 1, read: 600_000),
            json(["type": "system", "subtype": "compact_boundary", "timestamp": "2026-11-20T15:56:00.000Z",
                  "compactMetadata": ["trigger": "auto"]]),
        ], to: path, append: true)
        XCTAssertTrue(UsageHistory.refresh(&store, paths: [path]))
        report = UsageHistory.report(store, days: 3650, now: Date(timeIntervalSince1970: 1_795_714_327))
        XCTAssertEqual(report.total.output, 49)
        XCTAssertEqual(report.total.replies, 4)
        XCTAssertTrue(report.findings.contains { $0.id == "rewrites" && $0.tokens == 70_000 })
        XCTAssertTrue(report.findings.contains { $0.id == "heavy" && $0.tokens == 600_000 })
        XCTAssertEqual(store.files[path]?.compactions.values.first, [1, 0, 0, 0])

        // The store survives a round trip to disk.
        let saved = NSTemporaryDirectory() + "agentdeck-history-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: saved) }
        UsageHistory.save(store, path: saved)
        XCTAssertEqual(UsageHistory.load(path: saved).files, store.files)
        // A range that ends before the activity shows none of it.
        XCTAssertTrue(UsageHistory.report(store, days: 1, now: Date(timeIntervalSince1970: 1_795_714_327)).total.isEmpty)
    }

    func testAnUnfinishedLastLineWaitsForTheNextRead() throws {
        let path = NSTemporaryDirectory() + "agentdeck-history-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let whole = reply("m1", at: "2026-11-20T12:00:00.000Z", output: 5)
        let next = reply("m2", at: "2026-11-20T12:01:00.000Z", output: 9)
        try (whole + "\n" + next.prefix(40)).write(toFile: path, atomically: true, encoding: .utf8)
        var store = HistoryStoreFile()
        UsageHistory.refresh(&store, paths: [path])
        XCTAssertEqual(store.files[path]?.offset, UInt64(whole.utf8.count + 1))
        try (whole + "\n" + next + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        UsageHistory.refresh(&store, paths: [path])
        XCTAssertEqual(UsageHistory.report(store, days: 3650, now: Date(timeIntervalSince1970: 1_795_714_327)).total.output, 14)
    }

    func testAPluginWhoseServerIsUsedIsNotToBeSwitchedOff() {
        let findings = UsageHistory.findings(total: HistoryCounts(), subagents: HistoryCounts(), rewrites: [0, 0], heavy: [0, 0],
                                             compactions: [0, 0, 0, 0],
                                             loaded: ["plugin:posthog": (chats: 5, items: 164, characters: 100_000)],
                                             calls: ["mcp:plugin_posthog_posthog": 37])
        XCTAssertEqual(findings.count, 1)
        XCTAssertTrue(findings[0].detail.contains("called 37 times"))
        XCTAssertFalse(findings[0].detail.contains("Turning it off"))
    }

    func testToolDefinitionsAreReadEvenAfterADeferredList() throws {
        let path = NSTemporaryDirectory() + "agentdeck-history-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try write([
            json(["type": "attachment", "attachment": ["type": "deferred_tools_delta", "addedNames": ["WebSearch"]]]),
            "{\"type\":\"api-request-shape\",\"shape\":{\"tools\":[{\"name\":\"mcp__easel__chart\",\"description\":\"\(String(repeating: "d", count: 500))\"}]}}",
            reply("m1", at: "2026-11-20T12:00:00.000Z", output: 5),
        ], to: path)
        var store = HistoryStoreFile()
        UsageHistory.refresh(&store, paths: [path])
        XCTAssertGreaterThan(store.files[path]?.loaded["mcp:easel"]?.last ?? 0, 500)
        XCTAssertEqual(store.files[path]?.shapeSeen, true)
    }

    func testRewritesAreSplitBetweenChatsAndSubagentsAndTheRangeSurvivesAClockChange() {
        let findings = UsageHistory.findings(total: HistoryCounts(), subagents: HistoryCounts(), rewrites: [2, 100_000],
                                             subRewrites: [3, 60_000], heavy: [0, 0], compactions: [0, 0, 0, 0], loaded: [:], calls: [:])
        XCTAssertEqual(findings.map(\.id), ["rewrites", "subrewrites"])
        // Seven days ending today is seven calendar days whatever the clocks did in between.
        var calendar = Calendar.current
        calendar.timeZone = .current
        let now = Date()
        let report = UsageHistory.report(HistoryStoreFile(), days: 7, now: now)
        let expected = calendar.date(byAdding: .day, value: -6, to: now)!
        XCTAssertEqual(report.firstDay, UsageHistory.day(expected.timeIntervalSince1970))
        XCTAssertEqual(report.lastDay, UsageHistory.day(now.timeIntervalSince1970))
    }

    func testAnOlderStoreIsReadAgainAndABrokenOneIsIgnored() throws {
        let saved = NSTemporaryDirectory() + "agentdeck-history-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: saved) }
        try "{\"version\":1,\"files\":{}}".write(toFile: saved, atomically: true, encoding: .utf8)
        XCTAssertEqual(UsageHistory.load(path: saved).version, UsageHistory.version)
        try "not json".write(toFile: saved, atomically: true, encoding: .utf8)
        XCTAssertTrue(UsageHistory.load(path: saved).files.isEmpty)
        UsageHistory.save(HistoryStoreFile(), path: saved)
        let mode = try FileManager.default.attributesOfItem(atPath: saved)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testAPluginLoadedEverywhereAndNeverUsedIsFound() throws {
        var store = HistoryStoreFile()
        let dir = NSTemporaryDirectory() + "agentdeck-history-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var paths: [String] = []
        for i in 0..<3 {
            let path = "\(dir)/chat\(i).jsonl"
            try write([
                json(["type": "attachment", "attachment": ["type": "skill_listing",
                      "names": ["posthog:a", "posthog:b", "review"],
                      "content": "- posthog:a: \(String(repeating: "d", count: 2800))\n- posthog:b\n- review: reviews the diff"]]),
                json(["type": "attachment", "attachment": ["type": "deferred_tools_delta", "addedNames": ["mcp__easel__chart", "WebSearch"]]]),
                reply("m\(i)", at: "2026-11-20T12:00:00.000Z", output: 5,
                      tools: [["type": "tool_use", "name": "Skill", "input": ["skill": "review"]]]),
            ], to: path)
            paths.append(path)
        }
        UsageHistory.refresh(&store, paths: paths)
        XCTAssertEqual(store.files[paths[0]]?.loaded["plugin:posthog"]?.first, 2)
        let findings = UsageHistory.report(store, days: 3650, now: Date(timeIntervalSince1970: 1_795_714_327)).findings
        let plugin = try XCTUnwrap(findings.first { $0.id == "plugin:posthog" })
        XCTAssertTrue(plugin.title.contains("2 skills"))
        XCTAssertEqual(plugin.tokens, 3 * Int((2825.0 / 3.5).rounded()), accuracy: 30)
        XCTAssertTrue(plugin.detail.contains("Turning it off"))
        XCTAssertTrue(findings.contains { $0.id == "mcp:easel" })
        XCTAssertFalse(findings.contains { $0.id == "skills" })                           // `review` was used
    }
}
