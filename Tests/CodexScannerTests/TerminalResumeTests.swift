import XCTest
@testable import AgentDeck

final class TerminalResumeTests: XCTestCase {
    func testResumeUsesEachProvidersCLIAndQuotesOriginalFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck folder ' quote " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID().uuidString
        let claude = try TerminalControl.resumeCommand(directory: folder.path, provider: .claude, sessionId: id)
        let codex = try TerminalControl.resumeCommand(directory: folder.path, provider: .codex, sessionId: id)
        XCTAssertTrue(claude.contains("claude --resume '" + id + "'"))
        XCTAssertTrue(codex.contains("codex resume '" + id + "'"))
        XCTAssertTrue(codex.contains("'\\''"))
    }

    func testResumeRejectsInvalidSessionAndMissingFolder() {
        XCTAssertThrowsError(try TerminalControl.resumeCommand(directory: NSTemporaryDirectory(), provider: .codex, sessionId: "bad; command"))
        XCTAssertThrowsError(try TerminalControl.resumeCommand(directory: "/missing/agentdeck/" + UUID().uuidString, provider: .claude, sessionId: UUID().uuidString))
    }
}
