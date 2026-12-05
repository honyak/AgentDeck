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

    func testLMStudioResumesWithOpencodeSessionAndQuotesEverything() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck lms ' quote " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = "ses_0123456789abAbCdEfGhIj0123"
        let command = try TerminalControl.resumeCommand(directory: folder.path, provider: .lmStudio, sessionId: id)
        XCTAssertTrue(command.hasSuffix("&& opencode --session '" + id + "'"))
        XCTAssertTrue(command.hasPrefix("cd '"))
        XCTAssertTrue(command.contains("'\\''"))
    }

    func testLMStudioResumeRejectsAnythingButAnOpencodeId() {
        let folder = NSTemporaryDirectory()
        for bad in [UUID().uuidString, "garbage", "", "ses_0123456789abAbCdEfGhIj012",   // one short
                    "ses_0123456789abAbCdEfGhIj01234", "ses_0123456789ABAbCdEfGhIj0123", // upper-case hex
                    "ses_0123456789abAbCdEfGhIj0123\n", "ses_0123456789ab'; rm -rf ~; '",
                    "ses_0123456789abAbCdEfGhIj012'"] {
            XCTAssertThrowsError(try TerminalControl.resumeCommand(directory: folder, provider: .lmStudio, sessionId: bad), bad)
        }
        // Claude and Codex ids stay UUIDs.
        XCTAssertThrowsError(try TerminalControl.resumeCommand(directory: folder, provider: .claude, sessionId: "ses_0123456789abAbCdEfGhIj0123"))
        XCTAssertThrowsError(try TerminalControl.resumeCommand(directory: folder, provider: .codex, sessionId: "ses_0123456789abAbCdEfGhIj0123"))
    }

    func testOpenCodeLaunchQuotesModelAndPromptAndAddsTheProviderPrefixOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-launch-" + UUID().uuidString)
        let folder = root.appendingPathComponent("my ' folder")
        let prompts = root.appendingPathComponent("prompts").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let hostile = try TerminalControl.openCodeLaunchCommand(directory: folder.path, prompt: "say 'hi' $(whoami)\nthen stop",
                                                                model: "evil' model; rm -rf ~", promptDirectory: prompts)
        XCTAssertTrue(hostile.hasPrefix("cd '"))
        XCTAssertTrue(hostile.contains("my '\\'' folder"))
        XCTAssertTrue(hostile.contains("opencode --model 'lmstudio/evil'\\'' model; rm -rf ~'"))
        XCTAssertFalse(hostile.contains("whoami"), "the prompt goes through a file, never the command line")
        let files = try FileManager.default.contentsOfDirectory(atPath: prompts)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(hostile.hasSuffix("--prompt=\"$(cat '\(prompts)/\(files[0])')\""))
        XCTAssertEqual(try String(contentsOfFile: prompts + "/" + files[0], encoding: .utf8), "say 'hi' $(whoami)\nthen stop")

        let prefixed = try TerminalControl.openCodeLaunchCommand(directory: folder.path, prompt: "  ", model: "lmstudio/qwen/qwen3",
                                                                 promptDirectory: prompts)
        XCTAssertTrue(prefixed.hasSuffix("&& opencode --model 'lmstudio/qwen/qwen3'"))
        XCTAssertFalse(prefixed.contains("lmstudio/lmstudio"))
        XCTAssertFalse(prefixed.contains("--prompt"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: prompts).count, 1, "a blank prompt writes no file")

        let bare = try TerminalControl.openCodeLaunchCommand(directory: folder.path, prompt: "", model: nil, promptDirectory: prompts)
        XCTAssertTrue(bare.hasSuffix("&& opencode"))
        XCTAssertTrue(try TerminalControl.openCodeLaunchCommand(directory: folder.path, prompt: "", model: " ", promptDirectory: prompts)
            .hasSuffix("&& opencode"))

        XCTAssertThrowsError(try TerminalControl.openCodeLaunchCommand(directory: "/missing/agentdeck/" + UUID().uuidString,
                                                                       prompt: "hi", model: nil, promptDirectory: prompts))
    }
}
