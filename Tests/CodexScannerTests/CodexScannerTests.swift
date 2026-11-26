import XCTest
import Foundation
import CSQLite
@testable import AgentDeck

final class CodexScannerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-codex-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testMissingCodexDirectoryDoesNotCreateAStore() {
        let missing = directory.appendingPathComponent("missing").path
        XCTAssertTrue(CodexSessionScanner(codexDirectory: missing, terminalProcesses: { [] }).scan().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
    }

    func testDisplayNamesRootFilteringAndStaleRunningStatus() throws {
        let now = Date().timeIntervalSince1970
        try database("state_9.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, name TEXT, created_at INTEGER,
            updated_at INTEGER, source TEXT, archived INTEGER, agent_path TEXT, attached_thread_parent_id TEXT);
            INSERT INTO threads VALUES ('live','/project','original prompt','Named chat',1,\(Int(now)),'vscode',0,NULL,NULL);
            INSERT INTO threads VALUES ('stale','/project','Old chat',NULL,1,1,'cli',0,NULL,NULL);
            INSERT INTO threads VALUES ('archived','/project','Archived',NULL,1,1,'vscode',1,NULL,NULL);
            INSERT INTO threads VALUES ('child','/project','Child',NULL,1,1,'vscode',0,'/root/helper',NULL);
            INSERT INTO threads VALUES ('attached','/project','Attached',NULL,1,1,'vscode',0,NULL,'live');
            INSERT INTO threads VALUES ('auto','/project','Automation',NULL,1,1,'exec',0,NULL,NULL);
            """)
        try database("thread_history_1.sqlite", sql: """
            CREATE TABLE thread_turns (thread_id TEXT, status TEXT, rollout_ordinal INTEGER, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES ('live','inProgress',1,\(Int(now)),NULL);
            INSERT INTO thread_turns VALUES ('stale','inProgress',1,1,NULL);
            """)
        let sessions = fixtureScanner().scan()
        XCTAssertEqual(Set(sessions.filter { !$0.sessionId.hasPrefix("terminal-") }.map(\.sessionId)), ["live", "stale"])
        XCTAssertEqual(Set(fixtureScanner().history(limit: nil).map(\.sessionId)), ["live", "stale"])
        let live = try XCTUnwrap(sessions.first { $0.sessionId == "live" })
        XCTAssertEqual(live.plainTitle, "Named chat")
        XCTAssertEqual(live.provider, .codex)
        XCTAssertEqual(live.id, "codex:live")
        XCTAssertEqual(live.state, .working)
        XCTAssertEqual(sessions.first { $0.sessionId == "stale" }?.status, "unknown")
    }

    func testCumulativeTokenSnapshotsAreNotSummedAndCachedInputIsNotDoubleCounted() throws {
        let path = directory.appendingPathComponent("sample.jsonl")
        let token: [String: Any] = ["timestamp": "2026-11-25T20:00:00Z", "type": "event_msg", "payload": [
            "type": "token_count", "info": [
                "total_token_usage": ["input_tokens": 1000, "cached_input_tokens": 700, "output_tokens": 200],
                "last_token_usage": ["total_tokens": 450], "model_context_window": 475000
            ]
        ]]
        let tokenLine = try JSONSerialization.data(withJSONObject: token)
        var data = tokenLine; data.append(10); data.append(tokenLine); data.append(10)
        data.append(contentsOf: "{malformed record}\n{\"partial\"".utf8)
        try data.write(to: path)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, rollout_path TEXT);
            INSERT INTO threads VALUES ('usage','/project','Usage chat',1,'\(quote(path.path))');
            """)
        let scanner = fixtureScanner()
        let first = try XCTUnwrap(scanner.scan().first)
        let second = try XCTUnwrap(scanner.scan().first)
        XCTAssertEqual(first.usage.main.input, 300)
        XCTAssertEqual(first.usage.main.cacheRead, 700)
        XCTAssertEqual(first.usage.main.output, 200)
        XCTAssertEqual(first.usage.main.total, 1200)
        XCTAssertEqual(second.usage, first.usage)
        XCTAssertEqual(first.info.contextTokens, 450)
        XCTAssertEqual(first.info.contextWindowTokens, 475000)
    }

    func testLongQuietTurnStaysWorkingOnlyForTheProcessThatStartedIt() throws {
        let now = Int(Date().timeIntervalSince1970)
        let turnStart = now - 1800   // 30 minutes of silence, well past the grace period
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER);
            INSERT INTO threads VALUES ('long','/project','Long test run',\(turnStart));
            """)
        try database("thread_history_1.sqlite", sql: """
            CREATE TABLE thread_turns (thread_id TEXT, status TEXT, rollout_ordinal INTEGER, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES ('long','inProgress',1,\(turnStart),NULL);
            """)
        func status(processStarted: Int) -> String? {
            let process = CodexTerminalProcess(pid: 4242, tty: "/dev/ttys042", candidateSessionIDs: ["long"],
                                               startedAt: Date(timeIntervalSince1970: TimeInterval(processStarted)))
            return CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [process] })
                .scan().first { $0.sessionId == "long" }?.status
        }
        // The running process began before the turn, so it is the one doing the work.
        XCTAssertEqual(status(processStarted: turnStart - 600), "working")
        // A process started after the turn only inherited a leftover inProgress marker.
        XCTAssertEqual(status(processStarted: turnStart + 600), "unknown")
    }

    func testRenameDoesNotMakeAnOldInProgressTurnActive() throws {
        let now = Int(Date().timeIntervalSince1970)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER);
            INSERT INTO threads VALUES ('renamed','/project','Recently renamed',\(now));
            """)
        try database("thread_history_1.sqlite", sql: """
            CREATE TABLE thread_turns (thread_id TEXT, status TEXT, rollout_ordinal INTEGER, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES ('renamed','inProgress',1,1,NULL);
            """)
        let session = try XCTUnwrap(fixtureScanner().scan().first)
        XCTAssertEqual(session.status, "unknown")
        XCTAssertEqual(Int(session.statusUpdatedAt.timeIntervalSince1970), now)
    }

    func testProjectionFeedAndLatestCompletedTurnOverrideEarlierRunningTurn() throws {
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER);
            INSERT INTO threads VALUES ('feed','/project','Feed chat',1);
            """)
        let user = "{\"type\":\"userMessage\",\"id\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Please check it\"}]}"
        let assistant = "{\"type\":\"agentMessage\",\"id\":\"assistant\",\"text\":\"All checked\"}"
        try database("thread_history_1.sqlite", sql: """
            CREATE TABLE thread_turns (thread_id TEXT, status TEXT, rollout_ordinal INTEGER, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES ('feed','inProgress',1,1,NULL);
            INSERT INTO thread_turns VALUES ('feed','completed',2,1,2);
            CREATE TABLE thread_items (thread_id TEXT, item_json TEXT, rollout_ordinal INTEGER, created_at_ms INTEGER, item_type TEXT);
            INSERT INTO thread_items VALUES ('feed','\(quote(user))',1,1000,'userMessage');
            INSERT INTO thread_items VALUES ('feed','\(quote(assistant))',2,2000,'agentMessage');
            """)
        let session = try XCTUnwrap(fixtureScanner().scan().first)
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(session.info.feed.map(\.text), ["Please check it", "All checked"])
        XCTAssertEqual(session.info.lastPrompt, "Please check it")
        XCTAssertEqual(session.usage.main.messages, 1)
    }

    func testOutputChartDoesNotBridgeBoundedReadGapAndLargeAppendRetainsUsage() throws {
        let path = directory.appendingPathComponent("bounded.jsonl")
        var data = try tokenLine(output: 50, secondsAgo: 120)
        data.append(contentsOf: (String(repeating: "x", count: 300_000) + "\n").utf8)
        data.append(try tokenLine(output: 150, secondsAgo: 60))
        data.append(try tokenLine(output: 200, secondsAgo: 30))
        try data.write(to: path)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, rollout_path TEXT);
            INSERT INTO threads VALUES ('bounded','/project','Bounded',1,'\(quote(path.path))');
            """)
        let scanner = fixtureScanner()
        let first = try XCTUnwrap(scanner.scan().first)
        XCTAssertEqual(first.usage.main.output, 200)
        XCTAssertEqual(first.usage.outputLastHour, 50)
        data.append(contentsOf: (String(repeating: "x", count: 300_000) + "\n").utf8)
        try data.write(to: path)
        let second = try XCTUnwrap(scanner.scan().first)
        XCTAssertEqual(second.usage.main.output, 200)
        XCTAssertEqual(second.usage.outputLastHour, 50)
        XCTAssertEqual(second.info.contextTokens, 450)
    }

    func testNewerRolloutCompletionWinsOverLaggingHistoryAndIndexOutageRetainsSnapshot() throws {
        let path = directory.appendingPathComponent("completed.jsonl")
        let event: [String: Any] = ["type": "event_msg", "timestamp": ISO8601DateFormatter().string(from: Date()),
            "payload": ["type": "task_complete"]]
        var data = try JSONSerialization.data(withJSONObject: event); data.append(10)
        try data.write(to: path)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, rollout_path TEXT);
            INSERT INTO threads VALUES ('completed','/project','Completed',1,'\(quote(path.path))');
            """)
        try database("thread_history_1.sqlite", sql: """
            CREATE TABLE thread_turns (thread_id TEXT, status TEXT, rollout_ordinal INTEGER, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES ('completed','inProgress',1,1,NULL);
            """)
        let scanner = fixtureScanner()
        let first = try XCTUnwrap(scanner.scan().first)
        XCTAssertEqual(first.state, .idle)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("state_5.sqlite"))
        XCTAssertEqual(scanner.scan(), [first])
    }

    func testTokenOnlyEventsDoNotRefreshQuotaTimestamp() throws {
        let path = directory.appendingPathComponent("quota.jsonl")
        let oldDate = Date().addingTimeInterval(-120)
        let quota: [String: Any] = ["type": "event_msg", "timestamp": ISO8601DateFormatter().string(from: oldDate),
            "payload": ["type": "token_count", "rate_limits": ["primary": [
                "used_percent": 25, "window_minutes": 300, "resets_at": 2000000000
            ]]]]
        var data = try JSONSerialization.data(withJSONObject: quota); data.append(10)
        data.append(try tokenLine(output: 100, secondsAgo: 30))
        try data.write(to: path)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, rollout_path TEXT);
            INSERT INTO threads VALUES ('quota','/project','Quota',1,'\(quote(path.path))');
            """)
        let session = try XCTUnwrap(fixtureScanner().scan().first)
        let reported = try XCTUnwrap(session.reported)
        XCTAssertEqual(reported.fiveHour?.usedPercent, 25)
        XCTAssertEqual(reported.updated.timeIntervalSince1970, oldDate.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(reported.contextWindowSize, 475000)
    }

    func testCompleteRolloutCountsFirstRecentOutputSnapshotFromZero() throws {
        let path = directory.appendingPathComponent("new-chat.jsonl")
        try tokenLine(output: 100, secondsAgo: 5).write(to: path)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, rollout_path TEXT);
            INSERT INTO threads VALUES ('new','/project','New chat',1,'\(quote(path.path))');
            """)
        let session = try XCTUnwrap(fixtureScanner().scan().first)
        XCTAssertEqual(session.usage.outputLastHour, 100)
    }

    func testOversizedProjectedItemIsSkippedButStillSuppliesActivityTimestamp() throws {
        let nowMS = Int(Date().timeIntervalSince1970 * 1000)
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER);
            INSERT INTO threads VALUES ('large','/project','Large',1);
            """)
        let normal = "{\"type\":\"agentMessage\",\"id\":\"normal\",\"text\":\"Normal reply\"}"
        let oversized = "{\"type\":\"agentMessage\",\"id\":\"large\",\"text\":\"" + String(repeating: "x", count: 600_000) + "\"}"
        try database("thread_history_1.sqlite", sql: """
            CREATE TABLE thread_turns (thread_id TEXT, status TEXT, rollout_ordinal INTEGER, started_at INTEGER, completed_at INTEGER);
            INSERT INTO thread_turns VALUES ('large','inProgress',1,1,NULL);
            CREATE TABLE thread_items (thread_id TEXT, item_json TEXT, rollout_ordinal INTEGER, created_at_ms INTEGER, item_type TEXT);
            INSERT INTO thread_items VALUES ('large','\(quote(normal))',1,1000,'agentMessage');
            INSERT INTO thread_items VALUES ('large','\(quote(oversized))',2,\(nowMS),'agentMessage');
            """)
        let session = try XCTUnwrap(fixtureScanner().scan().first)
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.info.feed.map(\.text), ["Normal reply"])
    }

    func testHistoryIsSeparateLightweightAndCanLoadAll() throws {
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, archived INTEGER);
            INSERT INTO threads VALUES ('old','/project','Old',1,0);
            INSERT INTO threads VALUES ('recent','/project','Recent',2,0);
            INSERT INTO threads VALUES ('archived','/project','Archived',3,1);
            """)
        let scanner = CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [] })
        XCTAssertTrue(scanner.scan().isEmpty)
        XCTAssertEqual(scanner.history(limit: 1).map(\.sessionId), ["recent"])
        let all = scanner.history(limit: nil)
        XCTAssertEqual(all.map(\.sessionId), ["recent", "old"])
        XCTAssertTrue(all.allSatisfy { $0.pid == 0 && $0.tty == nil && $0.info.feed.isEmpty && $0.provider == .codex })
    }

    func testLiveTerminalMappingFiltersSubagentsAndRejectsAmbiguousRoots() throws {
        try database("state_5.sqlite", sql: """
            CREATE TABLE threads (id TEXT, cwd TEXT, title TEXT, updated_at INTEGER, source TEXT, agent_path TEXT);
            INSERT INTO threads VALUES ('root','/project','Root',1,'cli',NULL);
            INSERT INTO threads VALUES ('other','/project','Other',1,'cli',NULL);
            INSERT INTO threads VALUES ('child','/project','Child',1,'cli','/root/helper');
            """)
        let exact = CodexTerminalProcess(pid: 123, tty: "/dev/ttys002", candidateSessionIDs: ["root", "child"], startedAt: nil)
        let scanner = CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [exact] })
        let live = try XCTUnwrap(scanner.scan().first)
        XCTAssertEqual(live.sessionId, "root")
        XCTAssertEqual(live.pid, 123)
        XCTAssertEqual(live.tty, "/dev/ttys002")
        let ambiguous = CodexTerminalProcess(pid: 124, tty: "/dev/ttys003", candidateSessionIDs: ["root", "other"], startedAt: nil)
        let ambiguousRows = CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [ambiguous] }).scan()
        XCTAssertEqual(ambiguousRows.map(\.sessionId), ["terminal-124"])
        XCTAssertTrue(ambiguousRows[0].info.feed.isEmpty)
        XCTAssertTrue(CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [exact, exact] }).scan().isEmpty)
        let sharedTTY = CodexTerminalProcess(pid: 125, tty: exact.tty, candidateSessionIDs: ["other"], startedAt: nil)
        XCTAssertTrue(CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [exact, sharedTTY] }).scan().isEmpty)
    }

    func testUnmappedNativeTerminalAppearsWithoutGuessedChatData() throws {
        let process = CodexTerminalProcess(pid: 987, tty: "/dev/ttys009", candidateSessionIDs: [], startedAt: Date(timeIntervalSince1970: 10), cwd: "/work/example-project")
        let scanner = CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { [process] })
        let session = try XCTUnwrap(scanner.scan().first)
        XCTAssertEqual(session.sessionId, "terminal-987")
        XCTAssertEqual(session.id, "codex:terminal-987")
        XCTAssertEqual(session.pid, 987)
        XCTAssertEqual(session.tty, "/dev/ttys009")
        XCTAssertEqual(session.cwd, "/work/example-project")
        XCTAssertEqual(session.name, "Codex · example-project")
        XCTAssertEqual(session.status, "unknown")
        XCTAssertNil(session.transcriptPath)
        XCTAssertNil(session.info.model)
        XCTAssertTrue(session.info.feed.isEmpty)
        XCTAssertTrue(scanner.history().isEmpty)
    }

    func testNativeCLIClassifierRequiresTTYAndExcludesHeadlessModes() {
        let executable = "/vendor/aarch64-apple-darwin/codex/codex"
        XCTAssertTrue(CodexProcesses.isInteractive(executable: executable, arguments: ["codex"], tty: "/dev/ttys001"))
        XCTAssertTrue(CodexProcesses.isInteractive(executable: executable, arguments: ["codex", "--model", "example", "resume", "--last"], tty: "/dev/ttys001"))
        XCTAssertFalse(CodexProcesses.isInteractive(executable: executable, arguments: ["codex"], tty: nil))
        for command in ["app-server", "exec", "review", "mcp-server"] {
            XCTAssertFalse(CodexProcesses.isInteractive(executable: executable, arguments: ["codex", "--model", "example", command], tty: "/dev/ttys001"))
        }
        XCTAssertFalse(CodexProcesses.isInteractive(executable: "/usr/bin/node", arguments: ["node", "/bin/codex"], tty: "/dev/ttys001"))
    }

    func testCLIResolverUsesRolloutUUIDOrExplicitResumeAndNeverForkSource() {
        let id = "00000000-0000-7000-8000-000000000001"
        let path = "/sessions/rollout-2026-01-01T00-00-00-\(id).jsonl"
        XCTAssertEqual(CodexProcesses.candidateIDs(arguments: ["codex"], rolloutPaths: [path]), [id])
        XCTAssertEqual(CodexProcesses.candidateIDs(arguments: ["codex", "resume", id], rolloutPaths: []), [id])
        XCTAssertTrue(CodexProcesses.candidateIDs(arguments: ["codex", "resume", "--last"], rolloutPaths: []).isEmpty)
        XCTAssertTrue(CodexProcesses.candidateIDs(arguments: ["codex", "resume", "--last", id], rolloutPaths: []).isEmpty)
        XCTAssertTrue(CodexProcesses.candidateIDs(arguments: ["codex", "resume", "--config", id, "prompt"], rolloutPaths: []).isEmpty)
        XCTAssertTrue(CodexProcesses.candidateIDs(arguments: ["codex", "resume", "prompt", id], rolloutPaths: []).isEmpty)
        XCTAssertTrue(CodexProcesses.candidateIDs(arguments: ["codex", "fork", id], rolloutPaths: []).isEmpty)
        XCTAssertTrue(CodexProcesses.candidateIDs(arguments: ["codex", "resume", id, "--fork"], rolloutPaths: []).isEmpty)
    }

    private func tokenLine(output: Int, secondsAgo: TimeInterval) throws -> Data {
        let token: [String: Any] = ["timestamp": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-secondsAgo)),
            "type": "event_msg", "payload": ["type": "token_count", "info": [
                "total_token_usage": ["input_tokens": 1000, "cached_input_tokens": 700, "output_tokens": output],
                "last_token_usage": ["total_tokens": 450], "model_context_window": 475000
            ]]]
        var data = try JSONSerialization.data(withJSONObject: token); data.append(10); return data
    }

    private func fixtureScanner() -> CodexSessionScanner {
        var handle: OpaquePointer?
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let name = files.first(where: { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }) ?? "state_5.sqlite"
        var ids = [String]()
        if sqlite3_open_v2(directory.appendingPathComponent(name).path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
            var statement: OpaquePointer?
            if sqlite3_prepare_v2(handle, "SELECT id FROM threads", -1, &statement, nil) == SQLITE_OK {
                while sqlite3_step(statement) == SQLITE_ROW {
                    if let text = sqlite3_column_text(statement, 0) { ids.append(String(cString: text)) }
                }
            }
            sqlite3_finalize(statement)
        }
        sqlite3_close(handle)
        let processes = ids.enumerated().map { index, id in
            CodexTerminalProcess(pid: Int32(100 + index), tty: "/dev/ttys\(100 + index)", candidateSessionIDs: [id], startedAt: nil)
        }
        return CodexSessionScanner(codexDirectory: directory.path, terminalProcesses: { processes })
    }

    private func quote(_ value: String) -> String { value.replacingOccurrences(of: "'", with: "''") }

    private func database(_ name: String, sql: String) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent(name).path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        XCTAssertEqual(code, SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
    }
}
