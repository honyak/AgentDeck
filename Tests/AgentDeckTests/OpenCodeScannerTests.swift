import XCTest
import Foundation
import CSQLite
@testable import AgentDeck

final class OpenCodeScannerTests: XCTestCase {
    private var root: URL!
    private var data: URL { root.appendingPathComponent("data") }
    private var config: URL { root.appendingPathComponent("config") }
    private var cache: URL { root.appendingPathComponent("cache") }
    private let now = Date()
    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-opencode-tests-" + UUID().uuidString)
        for folder in [data.appendingPathComponent("log"), config, cache, root.appendingPathComponent("project")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    // MARK: processes

    func testArgumentClassification() {
        XCTAssertTrue(OpenCodeProcesses.isInteractive(arguments: ["opencode"]))
        XCTAssertTrue(OpenCodeProcesses.isInteractive(arguments: ["opencode", "/Users/me/project"]))
        XCTAssertTrue(OpenCodeProcesses.isInteractive(arguments: ["opencode", "-m", "lmstudio/qwen", "--prompt", "run tests"]))
        XCTAssertTrue(OpenCodeProcesses.isInteractive(arguments: ["opencode", "--agent", "run", "-c"]))
        for subcommand in ["run", "serve", "web", "acp", "attach", "mcp", "models", "session", "export", "auth", "upgrade"] {
            XCTAssertFalse(OpenCodeProcesses.isInteractive(arguments: ["opencode", subcommand]), subcommand)
        }
        XCTAssertFalse(OpenCodeProcesses.isInteractive(arguments: ["opencode", "-m", "lmstudio/qwen", "run", "hello"]))
        XCTAssertFalse(OpenCodeProcesses.isInteractive(arguments: ["opencode", "--version"]))
        XCTAssertFalse(OpenCodeProcesses.isInteractive(arguments: ["opencode", "-h"]))
        XCTAssertTrue(OpenCodeProcesses.isExecutable("/opt/homebrew/bin/opencode"))
        XCTAssertTrue(OpenCodeProcesses.isExecutable("/usr/local/lib/node_modules/opencode-ai/bin/opencode.exe"))
        XCTAssertFalse(OpenCodeProcesses.isExecutable("/usr/local/bin/node"))
        XCTAssertFalse(OpenCodeProcesses.isExecutable("/usr/local/bin/opencode-helper"))
    }

    func testSessionHintAndContinue() {
        let id = sid(1)
        XCTAssertEqual(OpenCodeProcesses.sessionHint(arguments: ["opencode", "-s", id]), id)
        XCTAssertEqual(OpenCodeProcesses.sessionHint(arguments: ["opencode", "-m", "lmstudio/x", "--session", id]), id)
        XCTAssertEqual(OpenCodeProcesses.sessionHint(arguments: ["opencode", "--session=\(id)"]), id)
        XCTAssertNil(OpenCodeProcesses.sessionHint(arguments: ["opencode", "-s", id, "--fork"]))
        XCTAssertNil(OpenCodeProcesses.sessionHint(arguments: ["opencode", "-s", "ses_'; DROP TABLE session; --"]))
        XCTAssertNil(OpenCodeProcesses.sessionHint(arguments: ["opencode", "--prompt", id]))
        XCTAssertNil(OpenCodeProcesses.sessionHint(arguments: ["opencode", "-s"]))
        XCTAssertTrue(OpenCodeProcesses.isContinued(arguments: ["opencode", "-c"]))
        XCTAssertTrue(OpenCodeProcesses.isContinued(arguments: ["opencode", "--continue", "/project"]))
        XCTAssertFalse(OpenCodeProcesses.isContinued(arguments: ["opencode", "--continue", "--fork"]))
        XCTAssertFalse(OpenCodeProcesses.isContinued(arguments: ["opencode"]))
        XCTAssertTrue(OpenCodeProcesses.isSessionID(id))
        XCTAssertFalse(OpenCodeProcesses.isSessionID("ses_short"))
    }

    // MARK: matching

    func testNoProcessesMeansNoDatabaseWork() throws {
        // A store that cannot be opened would make any read fail; with nothing running none is attempted.
        try Data("not a database".utf8).write(to: data.appendingPathComponent("opencode.db"))
        var calls = 0
        let scanner = OpenCodeSessionScanner(dataDirectory: data.path, configDirectory: config.path, cacheDirectory: cache.path,
                                             terminalProcesses: { calls += 1; return [] })
        XCTAssertTrue(scanner.scan().isEmpty)
        XCTAssertEqual(calls, 1)
        let missing = root.appendingPathComponent("missing").path
        XCTAssertTrue(OpenCodeSessionScanner(dataDirectory: missing, terminalProcesses: { [] }).scan().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
    }

    func testSameFolderNewestSessionAndTwoProcessesClaimDistinctSessions() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 60_000)
        try session(sid(2), updated: nowMs - 30_000)
        try session(sid(3), updated: nowMs - 3_600_000)            // older than both processes
        try session(sid(4), updated: nowMs - 10_000, directory: "/elsewhere")
        let older = process(1, startedSecondsAgo: 900)
        let newer = process(2, startedSecondsAgo: 300)
        let sessions = scanner([older, newer]).scan()
        XCTAssertEqual(sessions.first { $0.pid == 2 }?.sessionId, sid(2))
        XCTAssertEqual(sessions.first { $0.pid == 1 }?.sessionId, sid(1))
        let live = try XCTUnwrap(sessions.first { $0.pid == 2 })
        XCTAssertEqual(live.provider, .lmStudio)
        XCTAssertEqual(live.kind, "opencode")
        XCTAssertEqual(live.id, "lmstudio:\(sid(2))")
        XCTAssertEqual(live.tty, "/dev/ttys002")
        XCTAssertNil(live.transcriptPath)
        XCTAssertEqual(live.version, "1.18.2")
        XCTAssertEqual(live.plainTitle, "Chat \(sid(2).suffix(4))")
    }

    /// The other terminal wrote last; each terminal still shows the chat it started.
    func testTwoTerminalsInOneFolderKeepTheirOwnChatsWhateverWasWrittenLast() throws {
        try makeStore()
        try session(sid(1), created: nowMs - 500_000, updated: nowMs - 10_000)
        try session(sid(2), created: nowMs - 200_000, updated: nowMs - 20_000)
        let sessions = scanner([process(1, startedSecondsAgo: 600), process(2, startedSecondsAgo: 300)]).scan()
        XCTAssertEqual(sessions.first { $0.pid == 1 }?.sessionId, sid(1))
        XCTAssertEqual(sessions.first { $0.pid == 2 }?.sessionId, sid(2))
    }

    /// Notes are not masked in Privacy Mode, so an error's own words must not reach one.
    func testAFailedReplyNotesOnlyTheKindOfError() throws {
        try makeStore()
        try session(sid(1), created: nowMs - 50_000, updated: nowMs - 5_000)
        try message("msg_1", session: sid(1), created: nowMs - 40_000, ["role": "user", "time": ["created": nowMs - 40_000]])
        try part("prt_1", message: "msg_1", session: sid(1), created: nowMs - 40_000, ["type": "text", "text": "Run it"])
        try message("msg_2", session: sid(1), created: nowMs - 30_000, [
            "role": "assistant", "time": ["created": nowMs - 30_000, "completed": nowMs - 5_000],
            "error": ["name": "UnknownError", "data": ["message": "could not read /Users/someone/private/plan.txt"]],
        ])
        let session = try XCTUnwrap(scanner([process(1, startedSecondsAgo: 60)]).scan().first)
        let note = try XCTUnwrap(session.info.feed.last { $0.kind == .note })
        XCTAssertEqual(note.text, "Stopped: UnknownError")
        XCTAssertEqual(session.state, .idle)
    }

    func testSessionOlderThanProcessGivesPlaceholderUnlessContinued() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 3_600_000)
        let fresh = try XCTUnwrap(scanner([process(7, startedSecondsAgo: 60)]).scan().first)
        XCTAssertEqual(fresh.sessionId, "terminal-7")
        XCTAssertEqual(fresh.status, "unknown")
        XCTAssertEqual(fresh.provider, .lmStudio)
        XCTAssertEqual(fresh.name, "opencode · project")
        var continued = process(7, startedSecondsAgo: 60)
        continued.continued = true
        XCTAssertEqual(scanner([continued]).scan().first?.sessionId, sid(1))
    }

    func testHintWinsUntilNewSessionIsStartedInTheTerminal() throws {
        try makeStore()
        try session(sid(1), created: nowMs - 7_200_000, updated: nowMs - 7_200_000)
        try session(sid(2), created: nowMs - 3_600_000, updated: nowMs - 3_000_000)
        var hinted = process(3, startedSecondsAgo: 600)
        hinted.sessionHint = sid(1)
        XCTAssertEqual(scanner([hinted]).scan().first?.sessionId, sid(1))
        // `/new` after the process started: the newer session in the folder takes over.
        try session(sid(5), created: nowMs - 120_000, updated: nowMs - 60_000)
        XCTAssertEqual(scanner([hinted]).scan().first?.sessionId, sid(5))
        // A hint that names no session falls back to the folder.
        hinted.sessionHint = sid(99)
        XCTAssertEqual(scanner([hinted]).scan().first?.sessionId, sid(5))
    }

    func testOtherProvidersAreDroppedAndProviderFallsBackToMessages() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 60_000, provider: "anthropic")
        try session(sid(2), updated: nowMs - 60_000, directory: root.appendingPathComponent("other").path, provider: nil)
        try message("msg_a", session: sid(2), created: nowMs - 70_000, assistant(provider: "lmstudio", completed: nowMs - 65_000, finish: "stop"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("other"), withIntermediateDirectories: true)
        let other = OpenCodeTerminalProcess(pid: 9, tty: "/dev/ttys009", cwd: root.appendingPathComponent("other").path,
                                            startedAt: now.addingTimeInterval(-600))
        let sessions = scanner([process(1, startedSecondsAgo: 600), other]).scan()
        XCTAssertNil(sessions.first { $0.pid == 1 }, "an Anthropic session is not LM Studio's")
        XCTAssertEqual(sessions.first { $0.pid == 9 }?.sessionId, sid(2))
        XCTAssertEqual(sessions.first { $0.pid == 9 }?.info.model, "qwen/test-model")
    }

    func testSharedTerminalIsSkipped() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 60_000)
        let a = process(1, startedSecondsAgo: 600)
        let b = OpenCodeTerminalProcess(pid: 2, tty: a.tty, cwd: a.cwd, startedAt: a.startedAt)
        XCTAssertTrue(scanner([a, b]).scan().isEmpty)
    }

    // MARK: state

    func testStateFromMessagesAndParts() throws {
        try makeStore()
        let start = process(1, startedSecondsAgo: 600)
        func status(_ setup: () throws -> Void) throws -> String? {
            try makeStore()
            try session(sid(1), updated: nowMs - 5_000)
            try setup()
            return scanner([start]).scan().first?.status
        }
        XCTAssertEqual(try status {}, "idle")
        XCTAssertEqual(try status {
            try message("msg_1", session: sid(1), created: nowMs - 9_000, user())
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nil))
        }, "working")
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nowMs - 7_000, finish: "tool-calls"))
        }, "working")
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nowMs - 7_000, finish: "stop"))
        }, "idle")
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nowMs - 7_000, finish: "length"))
        }, "idle")
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nowMs - 7_000, error: "MessageAbortedError"))
        }, "idle")
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nowMs - 7_000, finish: "stop"))
            try message("msg_3", session: sid(1), created: nowMs - 6_000, user())
        }, "working", "a new prompt is waiting for its reply")
        XCTAssertEqual(try status {
            try message("msg_1", session: sid(1), created: nowMs - 9_000, user())
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nowMs - 5_000, error: "UnknownError"))
            try message("msg_3", session: sid(1), created: nowMs - 7_000, user())
        }, "idle", "opencode stops after an error, leaving a queued prompt unanswered")
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 8_000, assistant(completed: nil))
            try part("prt_1", message: "msg_2", session: sid(1), created: nowMs - 7_000, tool("bash", status: "running", input: ["command": "make"]))
        }, "working")
        // Left unfinished by a process that was killed before this one started.
        XCTAssertEqual(try status {
            try message("msg_2", session: sid(1), created: nowMs - 3_600_000, assistant(completed: nil))
            try sqlite("UPDATE session SET time_updated = ?", [nowMs])
        }, "idle")
    }

    // MARK: feed and usage

    func testFeedToolsNotesAndUsage() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 5_000, tokens: (input: 900, output: 100, reasoning: 20, cacheRead: 50, cacheWrite: 5))
        try message("msg_1", session: sid(1), created: nowMs - 60_000, user())
        try part("prt_01", message: "msg_1", session: sid(1), created: nowMs - 60_000, ["type": "text", "text": "Fix the failing build"])
        try part("prt_02", message: "msg_1", session: sid(1), created: nowMs - 60_000, ["type": "text", "text": "injected", "synthetic": true])
        try message("msg_2", session: sid(1), created: nowMs - 59_000, assistant(completed: nowMs - 50_000, finish: "tool-calls",
                    tokens: ["total": 4321, "input": 4000, "output": 300, "reasoning": 21, "cache": ["read": 0, "write": 0]]))
        try part("prt_03", message: "msg_2", session: sid(1), created: nowMs - 58_000, ["type": "reasoning", "text": "thinking"])
        try part("prt_04", message: "msg_2", session: sid(1), created: nowMs - 57_000, ["type": "text", "text": "Looking at the build."])
        try part("prt_05", message: "msg_2", session: sid(1), created: nowMs - 56_000, tool("bash", status: "completed", input: ["command": "swift build"]))
        try part("prt_06", message: "msg_2", session: sid(1), created: nowMs - 55_000,
                 tool("read", status: "error", input: ["filePath": "/Users/me/repo/Sources/App/View.swift"]))
        try part("prt_07", message: "msg_2", session: sid(1), created: nowMs - 54_000,
                 tool("duckduckgo_search", status: "completed", input: ["query": "swift concurrency"]))
        try part("prt_08", message: "msg_2", session: sid(1), created: nowMs - 50_000,
                 ["type": "step-finish", "reason": "tool-calls", "tokens": ["output": 300, "reasoning": 21]])
        try message("msg_3", session: sid(1), created: nowMs - 40_000, assistant(completed: nowMs - 30_000, error: "MessageAbortedError"))
        try message("msg_4", session: sid(1), created: nowMs - 20_000, assistant(completed: nowMs - 10_000, finish: "stop"))
        try part("prt_09", message: "msg_4", session: sid(1), created: nowMs - 15_000, ["type": "text", "text": "Done."])
        try part("prt_10", message: "msg_4", session: sid(1), created: nowMs - 12_000, ["type": "step-start"])

        let session = try XCTUnwrap(scanner([process(1, startedSecondsAgo: 600)]).scan().first)
        let feed = session.info.feed
        XCTAssertEqual(feed.map(\.kind), [.user, .assistant, .tool, .tool, .tool, .note, .assistant])
        XCTAssertEqual(feed.map(\.id), ["prt_01", "prt_04", "prt_05", "prt_06", "prt_07", "msg_3-error", "prt_09"])
        XCTAssertEqual(feed[2].title, "Bash")
        XCTAssertEqual(feed[2].text, "swift build")
        XCTAssertFalse(feed[2].failed)
        XCTAssertEqual(feed[3].title, "Read")
        XCTAssertEqual(feed[3].text, "App/View.swift")
        XCTAssertTrue(feed[3].failed)
        XCTAssertEqual(feed[4].title, "duckduckgo_search")
        XCTAssertEqual(feed[5].text, "Interrupted")
        XCTAssertEqual(session.info.lastPrompt, "Fix the failing build")
        XCTAssertEqual(session.info.contextTokens, 4321)
        XCTAssertEqual(session.info.model, "qwen/test-model")
        XCTAssertEqual(session.status, "idle")
        XCTAssertEqual(session.usage.main, TokenUsage(input: 900, output: 120, cacheRead: 50, cacheWrite: 5, messages: 3))
        XCTAssertEqual(session.usage.outputLastHour, 321)
        XCTAssertEqual(session.usage.perMinuteOutput.count, 60)
        XCTAssertEqual(Set(session.usage.tools.map(\.name)), ["Bash", "Read", "duckduckgo_search"])
    }

    func testOversizedPartAndMalformedRowsAreSkipped() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 5_000)
        try message("msg_1", session: sid(1), created: nowMs - 9_000, user())
        try part("prt_1", message: "msg_1", session: sid(1), created: nowMs - 9_000, ["type": "text", "text": String(repeating: "x", count: 300 * 1024)])
        try part("prt_2", message: "msg_1", session: sid(1), created: nowMs - 8_900, ["type": "text", "text": "kept"])
        try sqlite("INSERT INTO part VALUES ('prt_3', 'msg_1', ?, ?, ?, '{not json')", [sid(1), nowMs - 8_800, nowMs - 8_800])
        try sqlite("INSERT INTO message VALUES ('msg_0', ?, ?, ?, 'garbage')", [sid(1), nowMs - 9_500, nowMs - 9_500])
        let session = try XCTUnwrap(scanner([process(1, startedSecondsAgo: 600)]).scan().first)
        XCTAssertEqual(session.info.feed.map(\.text), ["kept"])
        XCTAssertEqual(session.status, "working")
    }

    func testMinimalSchemaIsTolerated() throws {
        try sqlite("""
            CREATE TABLE session (id TEXT, directory TEXT, title TEXT, time_updated INTEGER);
            CREATE TABLE message (id TEXT, session_id TEXT, data TEXT);
            """, [])
        try sqlite("INSERT INTO session VALUES (?, ?, 'Bare', ?)", [sid(1), root.appendingPathComponent("project").path, nowMs - 5_000])
        try sqlite("INSERT INTO message VALUES ('msg_1', ?, ?)", [sid(1), json(assistant(provider: "lmstudio", completed: nowMs - 6_000, finish: "stop"))])
        let sessions = scanner([process(1, startedSecondsAgo: 600)]).scan()
        XCTAssertEqual(sessions.first?.sessionId, sid(1))
        XCTAssertEqual(sessions.first?.plainTitle, "Bare")
        XCTAssertEqual(scanner([]).history(limit: nil).map(\.sessionId), [sid(1)])
    }

    func testSubagentsComeFromChildSessions() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 5_000)
        try session(sid(2), updated: nowMs - 4_000, parent: sid(1), title: "Explore the tests", agent: "general",
                    tokens: (input: 10, output: 5, reasoning: 0, cacheRead: 0, cacheWrite: 0))
        try message("msg_c1", session: sid(2), created: nowMs - 4_500, assistant(completed: nil))
        try part("prt_c1", message: "msg_c1", session: sid(2), created: nowMs - 4_400, tool("grep", status: "running", input: ["pattern": "XCTest"]))
        try session(sid(3), updated: nowMs - 100_000, parent: sid(1), title: "Done child")
        try message("msg_c2", session: sid(3), created: nowMs - 110_000, assistant(completed: nowMs - 100_000, finish: "stop"))
        let session = try XCTUnwrap(scanner([process(1, startedSecondsAgo: 600)]).scan().first)
        XCTAssertEqual(session.subagents.map(\.id), [sid(2), sid(3)])
        XCTAssertEqual(session.runningSubagents, 1)
        XCTAssertEqual(session.subagents.first?.description, "Explore the tests")
        XCTAssertEqual(session.subagents.first?.agentType, "general")
        XCTAssertEqual(session.subagents.first?.lastTool, "Grep")
        XCTAssertEqual(session.usage.subagents.total, 15)
        // Child sessions never claim a terminal of their own.
        XCTAssertEqual(scanner([process(1, startedSecondsAgo: 600)]).scan().count, 1)
    }

    // MARK: history

    func testHistoryOrderingFiltersAndLimit() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 30_000, title: "Middle")
        try session(sid(2), updated: nowMs - 10_000, title: "Newest")
        try session(sid(3), updated: nowMs - 50_000, title: "Oldest")
        try session(sid(4), updated: nowMs - 5_000, parent: sid(2), title: "Child")
        try session(sid(5), updated: nowMs - 5_000, title: "Archived", archived: nowMs)
        try session(sid(6), updated: nowMs - 5_000, title: "Claude", provider: "anthropic")
        let all = scanner([]).history(limit: nil)
        XCTAssertEqual(all.map(\.plainTitle), ["Newest", "Middle", "Oldest"])
        XCTAssertEqual(scanner([]).history(limit: 2).map(\.sessionId), [sid(2), sid(1)])
        XCTAssertTrue(scanner([]).history(limit: 0).isEmpty)
        let first = try XCTUnwrap(all.first)
        XCTAssertEqual(first.pid, 0)
        XCTAssertNil(first.tty)
        XCTAssertFalse(first.isLiveTerminal)
        XCTAssertEqual(first.provider, .lmStudio)
        XCTAssertEqual(first.info.model, "qwen/test-model")
        XCTAssertEqual(first.cwd, root.appendingPathComponent("project").path)
        XCTAssertEqual(Int(first.statusUpdatedAt.timeIntervalSince1970), Int((nowMs - 10_000) / 1000))
    }

    // MARK: context window

    func testContextWindowFromConfigThenCatalogue() throws {
        try JSONSerialization.data(withJSONObject: ["provider": ["lmstudio": ["models": [
            "qwen/test-model": ["name": "Test", "limit": ["context": 32768]], "other/model": ["name": "No limit"]]]]])
            .write(to: config.appendingPathComponent("opencode.json"))
        try JSONSerialization.data(withJSONObject: ["lmstudio": ["models": [
            "qwen/test-model": ["limit": ["context": 999]], "other/model": ["limit": ["context": 131072]]]]])
            .write(to: cache.appendingPathComponent("models.json"))
        func window(_ model: String) throws -> Int? {
            try makeStore()
            try session(sid(1), updated: nowMs - 5_000, model: model)
            return scanner([process(1, startedSecondsAgo: 600)]).scan().first?.info.contextWindowTokens
        }
        XCTAssertEqual(try window("qwen/test-model"), 32768)
        XCTAssertEqual(try window("other/model"), 131072)
        XCTAssertNil(try window("unknown/model"))
    }

    // MARK: permission prompts

    func testPermissionPromptInLogMakesWorkingSessionWait() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 20_000)
        try message("msg_1", session: sid(1), created: nowMs - 30_000, assistant(completed: nil))
        let logURL = data.appendingPathComponent("log/opencode.log")
        try line("message=loop session.id=\(sid(1)) step=1", secondsAgo: 25, run: "aaaa1111").write(to: logURL)
        let scanner = scanner([process(1, startedSecondsAgo: 600)])
        XCTAssertEqual(scanner.scan().first?.status, "working")

        // A prompt line without its newline is still being written.
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("timestamp=\(iso(secondsAgo: 10)) level=INFO run=aaaa1111 message=asking id=per_1 permission=bash patterns=[\"make\"]".utf8))
        XCTAssertEqual(scanner.scan().first?.status, "working")
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        XCTAssertEqual(scanner.scan().first?.status, "waiting")
        XCTAssertEqual(scanner.scan().first?.state, .needsYou)

        // Answering lets the tool run, which writes to the database after the prompt.
        try sqlite("UPDATE message SET time_updated = ?", [nowMs - 1_000])
        try sqlite("INSERT INTO part VALUES ('prt_9', 'msg_1', ?, ?, ?, ?)",
                   [sid(1), nowMs - 1_000, nowMs - 1_000, json(tool("bash", status: "running", input: ["command": "make"]))])
        XCTAssertEqual(scanner.scan().first?.status, "working")
    }

    func testLogTailAttributionShrinkAndUnattributedPrompts() throws {
        let logURL = data.appendingPathComponent("log/opencode.log")
        try (line("message=loop session.id=\(sid(1)) step=1", secondsAgo: 30, run: "aaaa1111")
             + line("message=asking id=per_1 permission=edit patterns=[\"x y\"]", secondsAgo: 20, run: "aaaa1111")
             + line("message=asking id=per_2 permission=bash", secondsAgo: 15, run: "bbbb2222")).write(to: logURL)
        let log = OpenCodeLog(path: logURL.path)
        log.update()
        XCTAssertNotNil(log.asking[sid(1)])
        XCTAssertNotNil(log.unattributedAsking)
        // A rotated or truncated log starts over.
        try line("message=stream session.id=\(sid(2))", secondsAgo: 5, run: "cccc3333").write(to: logURL)
        log.update()
        XCTAssertTrue(log.asking.isEmpty)
        XCTAssertNil(log.unattributedAsking)

        XCTAssertEqual(OpenCodeLog.fields("timestamp=t level=INFO run=ab message=\"duplicate skill\" name=\"a \\\"b\\\"\" x=1"),
                       ["timestamp": "t", "level": "INFO", "run": "ab", "message": "duplicate skill", "name": "a \"b\"", "x": "1"])
    }

    func testUnattributedPromptOnlyCountsWithOneTerminal() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 20_000)
        try message("msg_1", session: sid(1), created: nowMs - 30_000, assistant(completed: nil))
        try line("message=asking id=per_1 permission=bash", secondsAgo: 10, run: "dddd4444")
            .write(to: data.appendingPathComponent("log/opencode.log"))
        XCTAssertEqual(scanner([process(1, startedSecondsAgo: 600)]).scan().first?.status, "waiting")
        let second = OpenCodeTerminalProcess(pid: 2, tty: "/dev/ttys002", cwd: "/elsewhere", startedAt: now.addingTimeInterval(-60))
        XCTAssertEqual(scanner([process(1, startedSecondsAgo: 600), second]).scan().first { $0.pid == 1 }?.status, "working")
    }

    // MARK: caching

    func testChangedStoreIsReReadAndFailedReadKeepsLastResult() throws {
        try makeStore()
        try session(sid(1), updated: nowMs - 5_000, title: "First title")
        let scanner = scanner([process(1, startedSecondsAgo: 600)])
        XCTAssertEqual(scanner.scan().first?.plainTitle, "First title")
        try sqlite("UPDATE session SET title = 'Second title'", [])
        XCTAssertEqual(scanner.scan().first?.plainTitle, "Second title")
        // A store that cannot be read keeps the last good result for a while.
        let path = data.appendingPathComponent("opencode.db")
        try FileManager.default.removeItem(at: path)
        try Data("not a database".utf8).write(to: path)
        XCTAssertEqual(scanner.scan().first?.plainTitle, "Second title")
    }

    // MARK: fixtures

    private func sid(_ n: Int) -> String { "ses_" + String(format: "%012x", n) + "FixtureSession" }

    private func process(_ pid: Int32, startedSecondsAgo: TimeInterval) -> OpenCodeTerminalProcess {
        OpenCodeTerminalProcess(pid: pid, tty: String(format: "/dev/ttys%03d", pid), cwd: root.appendingPathComponent("project").path,
                                startedAt: now.addingTimeInterval(-startedSecondsAgo))
    }

    private func scanner(_ processes: [OpenCodeTerminalProcess]) -> OpenCodeSessionScanner {
        OpenCodeSessionScanner(dataDirectory: data.path, configDirectory: config.path, cacheDirectory: cache.path,
                               terminalProcesses: { processes })
    }

    private func makeStore() throws {
        let path = data.appendingPathComponent("opencode.db")
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path.path + suffix) }
        try sqlite("""
            CREATE TABLE session (id TEXT PRIMARY KEY, project_id TEXT, parent_id TEXT, slug TEXT, directory TEXT, title TEXT,
              version TEXT, cost REAL, tokens_input INTEGER DEFAULT 0, tokens_output INTEGER DEFAULT 0, tokens_reasoning INTEGER DEFAULT 0,
              tokens_cache_read INTEGER DEFAULT 0, tokens_cache_write INTEGER DEFAULT 0, agent TEXT, model TEXT,
              time_created INTEGER, time_updated INTEGER, time_compacting INTEGER, time_archived INTEGER);
            CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
            CREATE TABLE part (id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);
            """, [])
    }

    private func session(_ id: String, created: Int64? = nil, updated: Int64, directory: String? = nil, parent: String? = nil,
                         title: String? = nil, agent: String = "build", provider: String? = "lmstudio",
                         model: String = "qwen/test-model", archived: Int64? = nil,
                         tokens: (input: Int, output: Int, reasoning: Int, cacheRead: Int, cacheWrite: Int) = (0, 0, 0, 0, 0)) throws {
        let modelJSON: Any? = provider.map { json(["id": model, "providerID": $0]) }
        try sqlite("""
            INSERT INTO session (id, project_id, parent_id, slug, directory, title, version, tokens_input, tokens_output,
              tokens_reasoning, tokens_cache_read, tokens_cache_write, agent, model, time_created, time_updated, time_archived)
            VALUES (?, 'prj', ?, 'slug', ?, ?, '1.18.2', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [id, parent, directory ?? root.appendingPathComponent("project").path, title ?? "Chat \(id.suffix(4))",
                  tokens.input, tokens.output, tokens.reasoning, tokens.cacheRead, tokens.cacheWrite, agent, modelJSON,
                  created ?? updated - 1_000, updated, archived])
    }

    private func message(_ id: String, session: String, created: Int64, _ body: [String: Any]) throws {
        try sqlite("INSERT INTO message VALUES (?, ?, ?, ?, ?)", [id, session, created, created, json(body)])
    }

    private func part(_ id: String, message: String, session: String, created: Int64, _ body: Any) throws {
        try sqlite("INSERT INTO part VALUES (?, ?, ?, ?, ?, ?)", [id, message, session, created, created, json(body)])
    }

    private func user() -> [String: Any] {
        ["role": "user", "time": ["created": nowMs], "agent": "build", "model": ["providerID": "lmstudio", "modelID": "qwen/test-model"]]
    }

    private func assistant(provider: String = "lmstudio", completed: Int64?, finish: String? = nil, error: String? = nil,
                           tokens: [String: Any] = ["input": 0, "output": 0, "reasoning": 0, "cache": ["read": 0, "write": 0]]) -> [String: Any] {
        var body: [String: Any] = ["role": "assistant", "parentID": "msg_0", "mode": "build", "agent": "build",
                                   "modelID": "qwen/test-model", "providerID": provider, "tokens": tokens, "cost": 0,
                                   "time": completed.map { ["created": nowMs, "completed": $0] } ?? ["created": nowMs]]
        if let finish { body["finish"] = finish }
        if let error { body["error"] = ["name": error, "data": ["message": "stopped"]] }
        return body
    }

    /// Written in opencode's own key order, which the tool counts rely on.
    private func tool(_ name: String, status: String, input: [String: Any]) -> String {
        var state: [String: Any] = ["status": status, "input": input, "time": ["start": nowMs]]
        if status == "completed" { state["output"] = String(repeating: "ok ", count: 200); state["title"] = "title" }
        if status == "error" { state["error"] = "File not found" }
        return "{\"type\":\"tool\",\"tool\":\"\(name)\",\"callID\":\"call_1\",\"state\":\(json(state))}"
    }

    private func json(_ object: Any) -> String {
        if let text = object as? String { return text }
        return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private func iso(secondsAgo: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(-secondsAgo))
    }

    private func line(_ body: String, secondsAgo: TimeInterval, run: String) -> Data {
        Data("timestamp=\(iso(secondsAgo: secondsAgo)) level=INFO run=\(run) \(body)\n".utf8)
    }

    private func sqlite(_ sql: String, _ values: [Any?]) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(data.appendingPathComponent("opencode.db").path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        if values.isEmpty {
            XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
            return
        }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &statement, nil), SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, position, text, -1, transient)
            case let number as Int64: sqlite3_bind_int64(statement, position, number)
            case let number as Int: sqlite3_bind_int64(statement, position, Int64(number))
            default: sqlite3_bind_null(statement, position)
            }
        }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE, String(cString: sqlite3_errmsg(handle)))
    }
}
