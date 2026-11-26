import XCTest
@testable import AgentDeck

final class SetupCostTests: XCTestCase {
    private func line(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func reply(_ input: Int, _ created: Int, _ read: Int) -> Data {
        line(["type": "assistant", "message": ["usage": [
            "input_tokens": input, "cache_creation_input_tokens": created, "cache_read_input_tokens": read]]])
    }

    func testPartsShareTheMeasuredTotal() throws {
        let lines = [
            line(["type": "attachment", "attachment": ["type": "skill_listing", "skillCount": 3,
                                                       "names": ["posthog:a", "posthog:b", "review"]],
                  "rendered": [["content": String(repeating: "s", count: 3000)]]]),
            line(["type": "attachment", "attachment": ["type": "instructions", "files": [
                ["path": "/Users/me/.claude/CLAUDE.md", "type": "User", "content": String(repeating: "i", count: 1000)]]],
                  "rendered": [["content": String(repeating: "i", count: 1000)]]]),
            line(["type": "api-request-shape", "shape": [
                "system": [["type": "text", "text": String(repeating: "p", count: 2000)]],
                "tools": [["name": "Bash", "description": String(repeating: "d", count: 3000)],
                          ["name": "mcp__posthog__exec", "description": String(repeating: "d", count: 900)]]]]),
            reply(2, 2000, 1000),
            reply(2, 0, 90_000),
        ]
        let cost = try XCTUnwrap(SetupCostReader.parse(lines: lines) ?? nil)
        XCTAssertEqual(cost.tokens, 3002)
        XCTAssertTrue(cost.itemised)
        XCTAssertEqual(cost.parts.reduce(0) { $0 + $1.tokens }, 3002, accuracy: 4)
        XCTAssertEqual(cost.parts.first?.name, "Built-in tools")
        XCTAssertTrue(cost.parts.contains { $0.name == "MCP: posthog" && $0.detail == "1 tool" })
        XCTAssertEqual(cost.parts.first { $0.name == "Skills list" }?.detail, "3 skills, 2 from the posthog plugin")
        XCTAssertTrue(cost.heaviest.contains { $0.name == "CLAUDE.md" })
        XCTAssertEqual(cost.heaviest.first?.name, "Bash tool")
    }

    func testWithoutTheRequestTheRemainderIsNamed() throws {
        let lines = [
            line(["type": "attachment", "attachment": ["type": "skill_listing", "skillCount": 1],
                  "rendered": [["content": String(repeating: "s", count: 3300)]]]),
            reply(0, 10_000, 0),
        ]
        let cost = try XCTUnwrap(SetupCostReader.parse(lines: lines) ?? nil)
        XCTAssertFalse(cost.itemised)
        XCTAssertEqual(cost.parts.first?.name, "System prompt and tools")
        XCTAssertEqual(cost.parts.first?.tokens, 10_000 - Int((3300 / 2.8).rounded()))
    }

    func testNoAnswerBeforeTheFirstReplyOrAfterACarryOver() {
        let attachment = line(["type": "attachment", "attachment": ["type": "date"], "rendered": [["content": "today"]]])
        XCTAssertNil(SetupCostReader.parse(lines: [attachment], complete: false))
        XCTAssertEqual(SetupCostReader.parse(lines: [attachment], complete: true), .some(nil))
        let carried = [line(["type": "user", "isCompactSummary": true, "message": ["content": "summary"]]), reply(1, 2, 3)]
        XCTAssertEqual(SetupCostReader.parse(lines: carried), .some(nil))
        let sidechain = [line(["type": "assistant", "isSidechain": true, "message": ["usage": ["input_tokens": 5]]]), reply(1, 2, 3)]
        XCTAssertEqual((SetupCostReader.parse(lines: sidechain) ?? nil)?.tokens, 6)
    }

    func testAFailedFirstRequestIsPassedOver() throws {
        let failed = line(["type": "assistant", "message": ["model": "<synthetic>", "usage": ["input_tokens": 0]]])
        XCTAssertEqual((SetupCostReader.parse(lines: [failed, reply(1, 2, 3)]) ?? nil)?.tokens, 6)
    }

    func testTheFirstMessageIsNotChargedToTheSetup() throws {
        let lines = [
            line(["type": "user", "message": ["content": String(repeating: "m", count: 9000)]]),
            line(["type": "user", "isMeta": true, "message": ["content": String(repeating: "x", count: 9000)]]),
            line(["type": "api-request-shape", "shape": ["system": [["type": "text", "text": String(repeating: "p", count: 1000)]]]]),
            reply(0, 5000, 0),
        ]
        let cost = try XCTUnwrap(SetupCostReader.parse(lines: lines) ?? nil)
        XCTAssertEqual(cost.firstMessage, 4500)
        XCTAssertEqual(cost.tokens, 500)
        XCTAssertEqual(cost.parts.map(\.name), ["System prompt"])
    }

    func testTwoFilesWithOneNameKeepSeparateRows() throws {
        let files: [[String: Any]] = [["path": "/Users/me/.claude/CLAUDE.md", "type": "User", "content": "aaaa"],
                                      ["path": "/repo/CLAUDE.md", "type": "Project", "content": "bbbbbb"]]
        let lines = [line(["type": "attachment", "attachment": ["type": "instructions", "files": files],
                           "rendered": [["content": "aaaabbbbbb"]]]), reply(0, 100, 0)]
        let cost = try XCTUnwrap(SetupCostReader.parse(lines: lines) ?? nil)
        XCTAssertEqual(Set(cost.heaviest.map(\.id)).count, 2)
        XCTAssertEqual(cost.heaviest.map(\.detail), ["Project instructions", "User instructions"])
    }

    func testKnownPartsNeverExceedTheTotal() throws {
        let lines = [line(["type": "attachment", "attachment": ["type": "skill_listing"],
                           "rendered": [["content": String(repeating: "s", count: 66_000)]]]), reply(0, 15_000, 0)]
        let cost = try XCTUnwrap(SetupCostReader.parse(lines: lines) ?? nil)
        XCTAssertEqual(cost.parts.reduce(0) { $0 + $1.tokens }, 15_000)
    }

    func testReadingAFileInPiecesAndWhileItIsStillBeingWritten() throws {
        let path = NSTemporaryDirectory() + "agentdeck-setup-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        // More than one 512 KB chunk before the reply, and an unfinished last line.
        var data = Data()
        for _ in 0..<5 {
            data.append(line(["type": "attachment", "attachment": ["type": "date"],
                              "rendered": [["content": String(repeating: "d", count: 200_000)]]]))
            data.append(0x0A)
        }
        try data.write(to: URL(fileURLWithPath: path))
        XCTAssertNil(SetupCostReader.read(path: path))                 // no reply yet, and not remembered
        data.append(reply(0, 400_000, 0)); data.append(0x0A)
        data.append(Data("{\"type\":\"assis".utf8))
        try data.write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(SetupCostReader.read(path: path)?.tokens, 400_000)
    }

    func testCompactionNotesSayWhy() {
        XCTAssertEqual(TranscriptText.compaction(trigger: "auto", before: 384_341, after: 20_152, idle: 55 * 60),
                       "Compacted after 55m idle · 384k → 20k")
        XCTAssertEqual(TranscriptText.compaction(trigger: "auto", before: 970_432, after: 28_977, idle: 100),
                       "Compacted, context was full · 970k → 28k")
        XCTAssertEqual(TranscriptText.compaction(trigger: "manual", before: 742_102, after: 20_610, idle: 4000),
                       "Compacted by you · 742k → 20k")
        XCTAssertEqual(TranscriptText.compaction(trigger: nil, before: nil, after: nil, idle: nil), "Conversation compacted")
        // Picked up a day later, or with no earlier reply in view: the reason is not known.
        XCTAssertEqual(TranscriptText.compaction(trigger: "auto", before: 300_000, after: 20_000, idle: 86_400),
                       "Conversation compacted · 300k → 20k")
        XCTAssertEqual(TranscriptText.compaction(trigger: "auto", before: 300_000, after: 20_000, idle: nil),
                       "Conversation compacted · 300k → 20k")
    }

    func testIdleCompactHintOnlyNearTheMark() {
        let now = Date()
        func session(idleMinutes: Double, context: Int, status: String = "idle") -> AgentSession {
            var info = TranscriptInfo()
            info.contextTokens = context
            info.lastReplyAt = now.addingTimeInterval(-idleMinutes * 60)
            return AgentSession(pid: 10, sessionId: "s", cwd: "/tmp", name: "n", status: status, kind: "", version: "",
                                startedAt: now, statusUpdatedAt: now, tty: "/dev/ttys001", transcriptPath: nil,
                                info: info, subagents: [])
        }
        XCTAssertEqual(session(idleMinutes: 45, context: 300_000).idleCompactMinutes(now: now), 10)
        XCTAssertNil(session(idleMinutes: 10, context: 300_000).idleCompactMinutes(now: now))
        XCTAssertNil(session(idleMinutes: 45, context: 90_000).idleCompactMinutes(now: now))
        XCTAssertNil(session(idleMinutes: 45, context: 300_000, status: "busy").idleCompactMinutes(now: now))
        XCTAssertNil(session(idleMinutes: 70, context: 300_000).idleCompactMinutes(now: now))
        XCTAssertNil(session(idleMinutes: 29.9, context: 300_000).idleCompactMinutes(now: now))
        XCTAssertEqual(session(idleMinutes: 30, context: 300_000).idleCompactMinutes(now: now), 25)
        XCTAssertNil(session(idleMinutes: 55, context: 300_000).idleCompactMinutes(now: now))
        XCTAssertNil(session(idleMinutes: 45, context: 300_000, status: "waiting_for_input").idleCompactMinutes(now: now))
        XCTAssertTrue(session(idleMinutes: 5, context: 300_000).mayIdleCompact)
    }
}

final class TranscriptFeedTests: XCTestCase {
    private func feed(_ records: [[String: Any]]) throws -> [FeedItem] {
        let path = NSTemporaryDirectory() + "agentdeck-feed-\(UUID().uuidString).jsonl"
        let text = try records.map { String(data: try JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
            .joined(separator: "\n") + "\n"
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        return SessionScanner().parse(path: path, size: UInt64(text.utf8.count), window: 4 << 20).feed
    }

    func testMidTurnMessagesAndCompactionReasonsReachTheFeed() throws {
        let items = try feed([
            ["type": "user", "uuid": "u1", "timestamp": "2026-11-26T14:00:00.000Z", "message": ["content": "start"]],
            ["type": "assistant", "uuid": "a1", "timestamp": "2026-11-26T14:41:00.000Z",
             "message": ["model": "claude-fable-5-2", "content": [["type": "text", "text": "working"]]]],
            ["type": "attachment", "uuid": "q1", "timestamp": "2026-11-26T14:41:30.000Z",
             "attachment": ["type": "queued_command", "prompt": "one more thing", "origin": ["kind": "human"]]],
            ["type": "attachment", "uuid": "q2", "timestamp": "2026-11-26T14:41:31.000Z",
             "attachment": ["type": "queued_command", "prompt": "<task-notification>done</task-notification>",
                            "origin": ["kind": "task-notification"]]],
            ["type": "attachment", "uuid": "q3", "timestamp": "2026-11-26T14:41:32.000Z",
             "attachment": ["type": "queued_command", "prompt": "from another agent", "origin": ["kind": "peer"]]],
            ["type": "system", "subtype": "compact_boundary", "uuid": "c1", "timestamp": "2026-11-26T15:36:00.000Z",
             "compactMetadata": ["trigger": "auto", "preTokens": 384_341, "postTokens": 20_152]],
            ["type": "user", "uuid": "s1", "timestamp": "2026-11-26T15:36:00.000Z", "isCompactSummary": true,
             "message": ["content": "summary of everything"]],
            ["type": "user", "uuid": "s2", "timestamp": "2026-11-26T16:00:00.000Z", "isCompactSummary": true,
             "message": ["content": "an older style summary with no boundary"]],
        ])
        XCTAssertEqual(items.map(\.kind), [.user, .assistant, .user, .note, .note])
        XCTAssertEqual(items[2].text, "one more thing")
        XCTAssertEqual(items[3].text, "Compacted after 55m idle · 384k → 20k")
        XCTAssertEqual(items[4].text, "Conversation compacted")
    }
}
