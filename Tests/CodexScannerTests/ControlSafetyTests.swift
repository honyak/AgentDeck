import XCTest
import Darwin
@testable import AgentDeck

final class ControlSafetyTests: XCTestCase {
    func testEveryKindOfLineEndBecomesABracketedPaste() {
        for text in ["one\ntwo", "one\r\ntwo", "one\rtwo"] {
            let payload = TerminalControl.payload(text)
            XCTAssertTrue(payload.multiline, "\(text.debugDescription) must not be typed as one line")
            XCTAssertEqual(payload.text, "one\ntwo")
            XCTAssertFalse(payload.text.unicodeScalars.contains("\r"), "a bare CR submits the message early")
        }
        XCTAssertFalse(TerminalControl.payload("  one line \r\n").multiline)
        XCTAssertEqual(TerminalControl.payload("  one line \r\n").text, "one line")
    }

    func testARecordIsOnlyTrustedForTheProcessThatWroteIt() {
        let me = getpid()
        // This process started before "now": a record written now is its own.
        XCTAssertTrue(TerminalControl.isRecordedProcess(pid: me, recordedAt: Date()))
        // A record from last week whose pid has since been handed to this process is stale.
        XCTAssertFalse(TerminalControl.isRecordedProcess(pid: me, recordedAt: Date().addingTimeInterval(-7 * 86_400)))
        XCTAssertFalse(TerminalControl.isRecordedProcess(pid: 0x3fff_fff0, recordedAt: Date()))
    }

    func testPrivacyModeHidesEverythingAUserWrote() {
        var info = TranscriptInfo()
        info.title = "Secret project"
        info.lastPrompt = "the secret"
        info.gitBranch = "secret-branch"
        info.feed = [
            FeedItem(id: "1", kind: .user, title: "", text: "the secret", time: nil),
            FeedItem(id: "2", kind: .tool, title: "Bash", text: "cat secret.txt", time: nil, failed: true),
            FeedItem(id: "3", kind: .note, title: "", text: "Conversation compacted", time: nil),
        ]
        let sub = Subagent(id: "s", description: "secret helper", agentType: "workflow · secret phase", model: "m",
                           finished: false, lastActivity: nil)
        let session = AgentSession(pid: 1, sessionId: "id", cwd: "/Users/me/secret", name: "secret-name", status: "idle",
                                   kind: "interactive", version: "0", startedAt: Date(), statusUpdatedAt: Date(), tty: nil,
                                   transcriptPath: nil, info: info, subagents: [sub])
        let masked = SessionStore.masked(session, number: 3)
        let shown = [masked.displayTitle, masked.name, masked.shortCwd, masked.info.lastPrompt ?? "", masked.info.gitBranch ?? "",
                     masked.subagents[0].description, masked.subagents[0].agentType]
            + masked.info.feed.filter { $0.kind != .note }.map(\.text)
        for text in shown {
            XCTAssertFalse(text.lowercased().contains("secret"), "\(text) leaks in Privacy Mode")
        }
        XCTAssertTrue(masked.info.feed[1].failed, "a failed step stays marked")
        XCTAssertEqual(masked.info.feed[2].text, "Conversation compacted")
    }

    func testPrivacyModeHidesAnLMStudioChat() {
        var info = TranscriptInfo()
        info.title = "Secret refactor"
        info.lastPrompt = "the secret plan"
        info.feed = [
            FeedItem(id: "1", kind: .user, title: "", text: "the secret plan", time: nil),
            FeedItem(id: "2", kind: .assistant, title: "", text: "Working on secret.swift", time: nil),
            FeedItem(id: "3", kind: .tool, title: "bash", text: "grep secret", time: nil),
        ]
        var session = AgentSession(pid: 1, sessionId: "ses_0123456789abAbCdEfGhIj0123", cwd: "/Users/me/secret-repo",
                                   name: "secret-name", status: "idle", kind: "interactive", version: "1.18.0",
                                   startedAt: Date(), statusUpdatedAt: Date(), tty: nil, transcriptPath: nil, info: info, subagents: [])
        session.provider = .lmStudio
        session.icon = "🔒"
        let masked = SessionStore.masked(session, number: 2)
        XCTAssertEqual(masked.provider, .lmStudio)
        XCTAssertNil(masked.icon)
        let shown = [masked.displayTitle, masked.plainTitle, masked.name, masked.shortCwd, masked.info.lastPrompt ?? ""]
            + masked.info.feed.map(\.text) + [masked.info.currentActivity ?? ""]
        for text in shown {
            XCTAssertFalse(text.lowercased().contains("secret"), "\(text) leaks in Privacy Mode")
        }
    }
}
