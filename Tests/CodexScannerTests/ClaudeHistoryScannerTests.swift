import XCTest
import Foundation
@testable import AgentDeck

final class ClaudeHistoryScannerTests: XCTestCase {
    private var directory: URL!
    private let firstID = "11111111-1111-4111-8111-111111111111"
    private let secondID = "22222222-2222-4222-8222-222222222222"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-claude-history-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testMissingDirectoryIsReadOnlyAndReturnsNoHistory() {
        let missing = directory.appendingPathComponent("missing")
        XCTAssertTrue(ClaudeHistoryScanner(claudeDirectory: missing.path).history().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testCustomRenameWinsOverLaterAITitleAndMetadataStaysLightweight() throws {
        let file = try transcript(firstID, records: [
            user(firstID, text: "Original request", at: "2026-11-20T12:00:00.000Z"),
            ["type": "ai-title", "sessionId": firstID, "aiTitle": "AI title"],
            ["type": "custom-title", "sessionId": firstID, "customTitle": "  My\nchosen   name  "],
            ["type": "ai-title", "sessionId": firstID, "aiTitle": "Later AI title"],
            assistant(firstID, at: "2026-11-20T13:00:00Z")
        ])
        let session = try XCTUnwrap(ClaudeHistoryScanner(claudeDirectory: directory.path).history().first)
        XCTAssertEqual(session.sessionId, firstID)
        XCTAssertEqual(session.plainTitle, "My chosen name")
        XCTAssertTrue(session.nameIsCustom)
        XCTAssertEqual(session.cwd, "/project-with-hyphens")
        XCTAssertEqual(session.provider, .claude)
        XCTAssertEqual(session.pid, 0)
        XCTAssertNil(session.tty)
        XCTAssertEqual(session.status, "saved")
        try assertSameTranscript(session.transcriptPath, file)
        XCTAssertEqual(session.info.model, "claude-sonnet-4-5")
        XCTAssertTrue(session.info.feed.isEmpty)
        XCTAssertEqual(session.usage.main.total, 0)
        XCTAssertEqual(session.statusUpdatedAt, ISO8601DateFormatter().date(from: "2026-11-20T13:00:00Z"))
    }

    func testSkipsNestedSidechainAndNonSessionFiles() throws {
        _ = try transcript(firstID, records: [user(firstID, text: "Main", at: "2026-11-20T12:00:00Z")])
        var sidechain = user(secondID, text: "Child", at: "2026-11-20T12:00:00Z")
        sidechain["isSidechain"] = true
        _ = try transcript(secondID, records: [sidechain])
        _ = try transcript("agent-helper", records: [user("agent-helper", text: "Helper", at: "2026-11-20T12:00:00Z")])
        let nested = directory.appendingPathComponent("projects/project/\(firstID)/subagents")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try encoded([user(secondID, text: "Nested", at: "2026-11-20T12:00:00Z")]).write(to: nested.appendingPathComponent(secondID + ".jsonl"))
        XCTAssertEqual(ClaudeHistoryScanner(claudeDirectory: directory.path).history().map(\.sessionId), [firstID])
    }

    func testIndexFallbackDoesNotTrustExternalFullPathAndExcludesIndexedSidechain() throws {
        let file = try transcript(firstID, records: [])
        try Data((String(repeating: "x", count: 400_000) + "\n").utf8).write(to: file)
        _ = try transcript(secondID, records: [user(secondID, text: "Indexed child", at: "2026-11-20T12:00:00Z")])
        let index: [String: Any] = ["version": 1, "originalPath": "/indexed-project", "entries": [
            ["sessionId": firstID, "fullPath": "/outside/unrelated-file.jsonl", "firstPrompt": "First prompt", "summary": "Index title", "created": "2026-11-19T12:00:00Z", "modified": "2026-11-20T12:00:00Z", "isSidechain": false],
            ["sessionId": secondID, "projectPath": "/indexed-project", "summary": "Must not appear", "isSidechain": true]
        ]]
        try JSONSerialization.data(withJSONObject: index).write(to: file.deletingLastPathComponent().appendingPathComponent("sessions-index.json"))
        let sessions = ClaudeHistoryScanner(claudeDirectory: directory.path).history()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.plainTitle, "Index title")
        XCTAssertEqual(sessions.first?.cwd, "/indexed-project")
        try assertSameTranscript(sessions.first?.transcriptPath, file)
    }

    func testSortsByActualConversationTimeAndAppliesLimitAfterDiscovery() throws {
        let older = try transcript(firstID, records: [user(firstID, text: "Old", at: "2026-11-01T12:00:00Z")])
        let newer = try transcript(secondID, records: [user(secondID, text: "New", at: "2026-11-20T12:00:00Z")])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000_000)], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: newer.path)
        let scanner = ClaudeHistoryScanner(claudeDirectory: directory.path)
        XCTAssertEqual(scanner.history(limit: 1).map(\.sessionId), [secondID])
        XCTAssertEqual(scanner.history(limit: nil).map(\.sessionId), [secondID, firstID])
        XCTAssertTrue(scanner.history(limit: 0).isEmpty)
    }

    func testBoundedReadSurvivesHugeRecordAndMalformedTailThenCacheRefreshesRename() throws {
        let file = try transcript(firstID, records: [user(firstID, text: "Original request", at: "2026-11-20T12:00:00Z")])
        var data = try Data(contentsOf: file)
        data.append(contentsOf: (String(repeating: "x", count: 400_000) + "\n").utf8)
        data.append(try encoded([["type": "custom-title", "sessionId": firstID, "customTitle": "Chosen title"], assistant(firstID, at: "2026-11-20T14:00:00Z")]))
        data.append(contentsOf: "{malformed}\n{\"partial\"".utf8)
        try data.write(to: file)
        let scanner = ClaudeHistoryScanner(claudeDirectory: directory.path)
        let first = try XCTUnwrap(scanner.history().first)
        XCTAssertEqual(first.plainTitle, "Chosen title")
        XCTAssertEqual(first.statusUpdatedAt, ISO8601DateFormatter().date(from: "2026-11-20T14:00:00Z"))
        data.append(contentsOf: "\n".utf8)
        data.append(try encoded([["type": "custom-title", "sessionId": firstID, "customTitle": "Renamed after cached scan"]]))
        try data.write(to: file)
        XCTAssertEqual(scanner.history().first?.plainTitle, "Renamed after cached scan")
    }

    func testDuplicateSessionInTwoProjectsUsesMostRecentConversation() throws {
        _ = try transcript(firstID, records: [user(firstID, text: "Old copy", at: "2026-11-01T12:00:00Z")])
        let folder = directory.appendingPathComponent("projects/other-project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoded([user(firstID, text: "Recent copy", at: "2026-11-20T12:00:00Z")]).write(to: folder.appendingPathComponent(firstID + ".jsonl"))
        let sessions = ClaudeHistoryScanner(claudeDirectory: directory.path).history()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.plainTitle, "Recent copy")
    }

    private func assertSameTranscript(_ path: String?, _ expected: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let path = try XCTUnwrap(path, file: file, line: line)
        let actualAttributes = try FileManager.default.attributesOfItem(atPath: path)
        let expectedAttributes = try FileManager.default.attributesOfItem(atPath: expected.path)
        // /var and /private/var are aliases on macOS; verify the actual file identity.
        XCTAssertEqual(actualAttributes[.systemNumber] as? NSNumber, expectedAttributes[.systemNumber] as? NSNumber, file: file, line: line)
        XCTAssertEqual(actualAttributes[.systemFileNumber] as? NSNumber, expectedAttributes[.systemFileNumber] as? NSNumber, file: file, line: line)
    }

    private func transcript(_ id: String, records: [[String: Any]]) throws -> URL {
        let folder = directory.appendingPathComponent("projects/project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(id + ".jsonl")
        try encoded(records).write(to: file)
        return file
    }

    private func encoded(_ records: [[String: Any]]) throws -> Data {
        var data = Data()
        for record in records { data.append(try JSONSerialization.data(withJSONObject: record)); data.append(10) }
        return data
    }

    private func user(_ id: String, text: String, at time: String) -> [String: Any] {
        ["type": "user", "sessionId": id, "cwd": "/project-with-hyphens", "timestamp": time,
         "isSidechain": false, "message": ["content": text]]
    }

    private func assistant(_ id: String, at time: String) -> [String: Any] {
        ["type": "assistant", "sessionId": id, "cwd": "/project-with-hyphens", "timestamp": time,
         "message": ["model": "claude-sonnet-4-5", "content": [["type": "text", "text": "Reply"]]]]
    }
}
