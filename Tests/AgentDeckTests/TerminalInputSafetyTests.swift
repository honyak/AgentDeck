import XCTest
@testable import AgentDeck

final class TerminalInputSafetyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-input-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> String {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    private func permissions(_ path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // MARK: typed commands

    func testCommandsRefuseFoldersThatWouldActAsKeyPresses() throws {
        let prompts = root.appendingPathComponent("prompts").path
        let names = ["erase\u{15}line", "submit\rnow", "new\nline", "escape\u{1b}[201~", "fish\\'quote", "del\u{7f}", "sep\u{2028}x"]
        for name in names {
            let path = try folder(name)
            for build in [
                { try TerminalControl.resumeCommand(directory: path, provider: .claude, sessionId: UUID().uuidString) },
                { try TerminalControl.resumeCommand(directory: path, provider: .codex, sessionId: UUID().uuidString) },
                { try TerminalControl.openCodeLaunchCommand(directory: path, prompt: "hi", model: nil, promptDirectory: prompts) },
            ] {
                XCTAssertThrowsError(try build(), name.debugDescription) { error in
                    XCTAssertTrue(error.localizedDescription.contains("control character"), error.localizedDescription)
                }
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: prompts), "no prompt file is written for a refused command")
    }

    func testCommandsRefuseOtherValuesThatWouldActAsKeyPresses() throws {
        let path = try folder("plain")
        let prompts = root.appendingPathComponent("prompts").path
        for model in ["qwen\u{15}", "qw\ren", "qw\nen", "qwen\u{1b}", "qwen\\'"] {
            XCTAssertThrowsError(try TerminalControl.openCodeLaunchCommand(directory: path, prompt: "", model: model, promptDirectory: prompts))
        }
        for value in ["name\u{15}", "name\r", "name\n", "name\u{1b}", "it\\'s", "\u{9b}"] {
            XCTAssertThrowsError(try TerminalControl.checkTypable(value, "The name"), value.debugDescription)
        }
    }

    func testOrdinaryPathsWithSpacesQuotesAndAccentsStillWork() throws {
        let path = try folder("My 'Project' café 日本 (2)")
        let id = UUID().uuidString
        let resume = try TerminalControl.resumeCommand(directory: path, provider: .claude, sessionId: id)
        XCTAssertTrue(resume.contains("My '\\''Project'\\'' café 日本 (2)"))
        XCTAssertTrue(resume.hasSuffix("&& claude --resume '\(id)'"))
        let launch = try TerminalControl.openCodeLaunchCommand(directory: path, prompt: "fix \\ this\nplease", model: "qwen/qwen3",
                                                               promptDirectory: root.appendingPathComponent("prompts").path)
        XCTAssertTrue(launch.contains("café 日本"))
        XCTAssertNoThrow(try TerminalControl.checkTypable("refactor-2 ünïcode 'quoted'", "The name"))
    }

    func testPromptFilesAreReadableOnlyByTheUser() throws {
        let prompts = root.appendingPathComponent("prompts").path
        _ = try TerminalControl.openCodeLaunchCommand(directory: try folder("p"), prompt: "secret plan", model: nil, promptDirectory: prompts)
        let files = try FileManager.default.contentsOfDirectory(atPath: prompts)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try permissions(prompts), 0o700)
        XCTAssertEqual(try permissions(prompts + "/" + files[0]), 0o600)
        XCTAssertEqual(try String(contentsOfFile: prompts + "/" + files[0], encoding: .utf8), "secret plan")
    }

    // MARK: typed line

    func testOnlyAFixedASCIILineIsTypedAndTheCommandGoesInAPrivateScript() throws {
        let path = try folder("nbsp\u{a0}\u{a0}\u{a0} café 日本 'q'")
        let command = try TerminalControl.resumeCommand(directory: path, provider: .claude, sessionId: UUID().uuidString)
        let run = root.appendingPathComponent("run").path
        let line = try TerminalControl.scriptLine(for: command, in: run, typedAs: "~/.agentdeck/run")

        XCTAssertTrue(line.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 && $0.value < 0x7f }, line)
        XCTAssertTrue(line.range(of: "^source ~/\\.agentdeck/run/[0-9A-F-]{36}\\.sh$", options: .regularExpression) != nil, line)
        XCTAssertFalse(line.contains("café") || line.contains("日本") || line.contains("nbsp"), "no byte of the folder is typed")

        let files = try FileManager.default.contentsOfDirectory(atPath: run)
        XCTAssertEqual(files.count, 1)
        XCTAssertTrue(line.hasSuffix("/" + files[0]))
        let script = run + "/" + files[0]
        XCTAssertEqual(try String(contentsOfFile: script, encoding: .utf8), command + "\n")
        XCTAssertTrue(command.hasPrefix("cd '" + path.replacingOccurrences(of: "'", with: "'\\''") + "' && claude --resume '"))
        XCTAssertEqual(try permissions(script), 0o600)
        XCTAssertEqual(try permissions(run), 0o700)
    }

    func testScriptLineRefusesControlCharactersAndSweepsOldScripts() throws {
        let run = root.appendingPathComponent("run").path
        XCTAssertThrowsError(try TerminalControl.scriptLine(for: "cd '/tmp/a\u{15}' && claude", in: run, typedAs: "~/r"))
        XCTAssertThrowsError(try TerminalControl.scriptLine(for: "claude", in: run, typedAs: "~/café"), "the typed line must be ASCII")
        try FileManager.default.createDirectory(atPath: run, withIntermediateDirectories: true)
        let old = run + "/old.sh"
        let recent = run + "/recent.sh"
        for file in [old, recent] { FileManager.default.createFile(atPath: file, contents: Data("true\n".utf8)) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: old)
        _ = try TerminalControl.scriptLine(for: "claude", in: run, typedAs: "~/r")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent), "a script that may not have been read yet is kept")
    }

    // MARK: trust prompt

    private func dialog(_ folder: String) -> String {
        """
        nick@mac ~ % cd '\(folder)' && claude
        ────────────────────────────────────────────────────────────
         Accessing workspace:

         \(folder)

         Quick safety check: Is this a project you created or one you trust? (Like your own
         code, a well-known open source project, or work from your team). If not, take a
         moment to review what's in this folder first.

         Claude Code'll be able to read, edit, and execute files here.

         ❯ 1. Yes, I trust this folder
           2. No, exit

         Enter to confirm · Esc to cancel
        """
    }

    func testTrustDialogForTheLaunchedFolderIsAnswered() {
        let folder = "/Users/someone/repos/project"
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: dialog(folder), folder: folder), .answer(moves: 0))
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: dialog(folder), folder: folder + "/"), .answer(moves: 0))
        // Older boxed layout.
        let boxed = """
        ╭──────────────────────────────────────────╮
        │ Do you trust the files in this folder?   │
        │                                          │
        │ \(folder)             │
        │                                          │
        │ ❯ 1. Yes, I trust this folder            │
        │   2. No, exit                            │
        ╰──────────────────────────────────────────╯
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: boxed, folder: folder), .answer(moves: 0))
    }

    /// Claude Code 2.1.3xx: unnumbered options, No first and selected, and a link line.
    private func currentDialog(_ folder: String, cursorOnYes: Bool = false) -> String {
        """
        Last login: Sun Dec  6 14:08:05 on ttys000
        source ~/.agentdeck/run/x.sh
        ➜  ~ source ~/.agentdeck/run/x.sh

        ────────────────────────────────────────────────────────────
         Accessing workspace:

         \(folder)

         Quick safety check: Is this a project you created or one you trust? (Like your own
         code, a well-known open source project, or work from your team). If not, take a
         moment to review what's in this folder first.

         Claude Code'll be able to read, edit, and execute files here. This is your home
         folder, so Yes lasts for this session only.

         Security guide

         \(cursorOnYes ? "  No, exit" : "❯ No, exit")
         \(cursorOnYes ? "❯ Yes, I trust this folder" : "  Yes, I trust this folder")

         Enter to confirm · Esc to cancel


        """
    }

    func testCurrentDialogMovesTheCursorFromNoToYes() {
        let home = NSHomeDirectory()
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: currentDialog(home), folder: home), .answer(moves: 1))
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: currentDialog("~"), folder: home), .answer(moves: 1))
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: currentDialog(home, cursorOnYes: true), folder: home), .answer(moves: 0))
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: currentDialog("/Users/someone/elsewhere"), folder: home), .unsure)
        // Without a cursor on either option it is not certain which one Return would pick.
        let noCursor = currentDialog(home).replacingOccurrences(of: "❯ No, exit", with: "  No, exit")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: noCursor, folder: home), .unsure)
        // The options must be next to each other.
        let apart = currentDialog(home).replacingOccurrences(of: "❯ No, exit\n", with: "❯ No, exit\n\n")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: apart, folder: home), .wait)
        for footer in ["  ? for shortcuts", "  ⏵⏵ auto mode on (shift+tab to cycle)"] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: currentDialog(home) + footer, folder: home), .stop)
        }
    }

    /// The screen as iTerm reports it: every row, the empty ones as a single space.
    private func iTermScreen(_ printed: String, rows: Int) -> String {
        let lines = printed.components(separatedBy: "\n")
        return (lines + Array(repeating: " ", count: max(0, rows - lines.count))).joined(separator: "\n") + "\n"
    }

    func testDialogAtTheTopOfATallNewTabIsAnswered() {
        let home = NSHomeDirectory()
        let folder = "/Users/someone/repos/project"
        for rows in [24, 40, 78, 120] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(currentDialog(home), rows: rows), folder: home),
                           .answer(moves: 1), "\(rows) rows")
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(currentDialog(home, cursorOnYes: true), rows: rows), folder: home),
                           .answer(moves: 0), "\(rows) rows")
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(dialog(folder), rows: rows), folder: folder),
                           .answer(moves: 0), "\(rows) rows")
        }
        // The empty rows change nothing else: another folder's dialog, a session that has
        // started, and a screen with no dialog are all left alone.
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(currentDialog(folder), rows: 78), folder: home), .unsure)
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(currentDialog(home) + "\n────\n❯\n────\n  ? for shortcuts", rows: 78), folder: home), .stop)
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen("Last login: Sun Dec  6 14:08:05 on ttys000\nsomeone@mac ~ % ", rows: 78), folder: home), .wait)
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen("", rows: 78), folder: home), .wait)
    }

    func testADismissedDialogAboveAShellPromptIsLeftAlone() {
        // Answered with No or Esc by hand: the last frame stays, and keys would go to the shell.
        let home = NSHomeDirectory()
        let folder = "/Users/someone/repos/project"
        for prompt in ["someone@mac ~ % ", "➜  ~ ", "$ ", "someone@mac ~ % ls"] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(currentDialog(home) + prompt, rows: 78), folder: home), .wait, prompt)
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(currentDialog(home, cursorOnYes: true) + prompt, rows: 78), folder: home), .wait, prompt)
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(dialog(folder) + "\n" + prompt, rows: 78), folder: folder), .wait, prompt)
        }
        // The hint wrapped onto two lines in a narrow tab is still the dialog's own.
        let wrapped = currentDialog(home).replacingOccurrences(of: "Enter to confirm · Esc to cancel", with: "Enter to confirm · Esc to\n cancel")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(wrapped, rows: 78), folder: home), .answer(moves: 1))
    }

    /// Claude Code 2.1.352: the hint in lower case and one more line above the options.
    private func lowercaseHintDialog(_ folder: String, cursorOnYes: Bool = false) -> String {
        """
        Last login: Fri Dec 18 09:12:44 on ttys003
        ➜  ~ source ~/.agentdeck/run/x.sh

        ────────────────────────────────────────────────────────────
         Accessing workspace:

         \(folder)

         Quick safety check: Is this a project you created or one you trust? (Like your own
         code, a well-known open source project, or work from your team). If not, take a
         moment to review what's in this folder first.

         Claude Code'll be able to read, edit, and execute files here.

         Files here can run code and change settings without asking. Security guide

         \(cursorOnYes ? "  No, exit" : "❯ No, exit")
         \(cursorOnYes ? "❯ Yes, I trust this folder" : "  Yes, I trust this folder")

         enter to confirm · esc to cancel
        """
    }

    func testTheLowercaseHintDialogIsAnswered() {
        let home = NSHomeDirectory()
        let folder = "/Users/someone/repos/project"
        for rows in [24, 50, 78] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(lowercaseHintDialog(folder), rows: rows), folder: folder),
                           .answer(moves: 1), "\(rows) rows")
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(lowercaseHintDialog(home, cursorOnYes: true), rows: rows), folder: home),
                           .answer(moves: 0), "\(rows) rows")
        }
        // Dismissed by hand, with the shell's prompt back under it: nobody is waiting.
        for prompt in ["someone@mac ~ % ", "➜  ~ ", "$ "] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(lowercaseHintDialog(folder) + "\n" + prompt, rows: 78), folder: folder),
                           .wait, prompt)
        }
    }

    func testADismissedLowercaseHintDialogIsNeitherAnsweredNorReported() {
        // What Claude Code 2.1.352 leaves behind after Esc.
        let folder = "/Users/someone/repos/project"
        let left = """

        Claude Code didn't start because this folder isn't trusted.
        Run claude again and choose Yes, or run it in another folder.
        someone@mac ~ %
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(lowercaseHintDialog(folder) + left, rows: 50), folder: folder), .wait)
        // The same with the cursor no longer drawn.
        let noCursor = lowercaseHintDialog(folder).replacingOccurrences(of: "❯ No, exit", with: "  No, exit")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(noCursor + "\nsomeone@mac ~ % ", rows: 50), folder: folder), .wait)
    }

    func testAnUnknownHintIsNotAnsweredButIsNoticed() {
        let folder = "/Users/someone/repos/project"
        let reworded = lowercaseHintDialog(folder).replacingOccurrences(of: "enter to confirm · esc to cancel", with: "return to choose")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(reworded, rows: 78), folder: folder), .unsure)
    }

    func testAnUnrecognisedDialogIsReportedAfterFiveLooksInARow() {
        var step = SessionStore.trustWatchStep(.unsure, unsureLooks: 0)
        for looks in 1...4 {
            XCTAssertEqual(step, .lookAgain(unsureLooks: looks))
            step = SessionStore.trustWatchStep(.unsure, unsureLooks: looks)
        }
        XCTAssertEqual(step, .report)
        // A look that finds nothing, such as a frame half drawn, starts the count again.
        XCTAssertEqual(SessionStore.trustWatchStep(.wait, unsureLooks: 4), .lookAgain(unsureLooks: 0))
        XCTAssertEqual(SessionStore.trustWatchStep(.stop, unsureLooks: 4), .finish)
        XCTAssertEqual(SessionStore.trustWatchStep(.answer(moves: 0), unsureLooks: 4), .finish)
        // The notice is shown in Privacy Mode too, so it names no folder.
        XCTAssertFalse(SessionStore.trustPromptNotAnswered.contains("/"))
    }

    func testANarrowTabsLongerDialogIsAnswered() {
        // At forty columns the same dialog wraps onto about thirty lines.
        let home = NSHomeDirectory()
        let narrow = """
        Last login: Sun Dec  6 14:08:05 on ttys000
        someone@mac ~ % source ~/.agentdeck/run/
        x.sh

        ────────────────────────────────────────
         Accessing workspace:

         \(home)

         Quick safety check: Is this a project
         you created or one you trust? (Like
         your own code, a well-known open
         source project, or work from your
         team). If not, take a moment to
         review what's in this folder first.

         Claude Code'll be able to read, edit,
         and execute files here. This is your
         home folder, so Yes lasts for this
         session only.

         Security guide

         ❯ No, exit
           Yes, I trust this folder

         Enter to confirm · Esc to cancel
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: iTermScreen(narrow, rows: 78), folder: home), .answer(moves: 1))
    }

    func testReturnIsSentOnlyOnceTheCursorIsOnYes() {
        let down = "tell s to write text ((character id 27) & \"[B\") newline NO"
        let up = "tell s to write text ((character id 27) & \"[A\") newline NO"
        let enter = "tell s to write text (character id 13) newline NO"
        XCTAssertEqual(TerminalControl.trustAnswerKeys(moves: 0), enter)
        let one = TerminalControl.trustAnswerKeys(moves: 1)
        XCTAssertEqual(one, down)
        XCTAssertFalse(one.contains(enter), "an arrow and Return never go out together")
        let two = TerminalControl.trustAnswerKeys(moves: -2)
        XCTAssertEqual(two.components(separatedBy: up).count - 1, 2)
        XCTAssertFalse(two.contains(enter) || two.contains(down))
    }

    func testCursorFormsAndLayoutsGiveTheMovesToYes() {
        let folder = "/Users/someone/repos/project"
        // Numbered layout with the cursor moved down to No.
        let onNo = dialog(folder).replacingOccurrences(of: "❯ 1. Yes", with: "  1. Yes").replacingOccurrences(of: "  2. No, exit", with: "❯ 2. No, exit")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: onNo, folder: folder), .answer(moves: -1))
        for cursor in ["›", ">"] {
            let other = currentDialog(folder).replacingOccurrences(of: "❯ No, exit", with: "\(cursor) No, exit")
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: other, folder: folder), .answer(moves: 1), cursor)
        }
        // The current options inside the older box.
        let boxed = """
        ╭──────────────────────────────────────────╮
        │ Do you trust the files in this folder?   │
        │                                          │
        │ \(folder)             │
        │                                          │
        │ ❯ No, exit                               │
        │   Yes, I trust this folder               │
        ╰──────────────────────────────────────────╯
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: boxed, folder: folder), .answer(moves: 1))
    }

    func testMoreLinesUnderTheOptionsStopTheMatch() {
        // Fails safe: if Claude Code adds lines below the menu, nothing is answered.
        let home = NSHomeDirectory()
        let longer = currentDialog(home).replacingOccurrences(of: "Enter to confirm · Esc to cancel",
                                                             with: "Enter to confirm · Esc to cancel\n one\n two\n three")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: longer, folder: home), .wait)
    }

    func testAnUnnumberedReplyShowingTheOptionsIsNotAnswered() {
        let folder = "/Users/someone/repos/project"
        let reply = """
        ⏺ It now looks like this:

          \(folder)

          No, exit
          Yes, I trust this folder
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: reply, folder: folder), .unsure)
        // The same reply drawn with a cursor, inside a live session: its input box stops the check.
        let withCursor = reply.replacingOccurrences(of: "  No, exit", with: "❯ No, exit")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: withCursor + "\n────\n❯\n────\n  ? for shortcuts", folder: folder), .stop)
    }

    func testTrustDialogMatchesAWrappedPathAndTheHomeShorthand() {
        let long = "/Users/someone/" + String(repeating: "deeply-nested-folder/", count: 4) + "project"
        let wrapped = dialog(long).replacingOccurrences(of: " " + long, with: " " + long.prefix(40) + "\n " + long.dropFirst(40))
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: wrapped, folder: long), .answer(moves: 0))
        let home = NSHomeDirectory()
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: dialog("~/repos/app"), folder: home + "/repos/app"), .answer(moves: 0))
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: dialog("~"), folder: home), .answer(moves: 0))
    }

    func testTrustDialogForAnotherFolderIsNotAnswered() {
        let screen = dialog("/Users/someone/repos/other")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: screen, folder: "/Users/someone/repos/project"), .unsure)
        // A parent folder is not the folder in the dialog either.
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: screen, folder: "/Users/someone/repos"), .unsure)
    }

    func testATranscriptThatQuotesThePhrasesIsNotAnswered() {
        let folder = "/Users/someone/repos/project"
        let quoted = """
        > How does the trust dialog work?
        ⏺ It shows the folder:

          \(folder)

          and then the choices "1. Yes, I trust this folder" and "2. No, exit".
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: quoted, folder: folder), .wait)
        // Once Claude Code's own prompt or footer is up, nothing on screen counts any more,
        // even an exact copy of the dialog printed by the model.
        for footer in ["  ? for shortcuts", "  ✻ Thinking… (esc to interrupt)"] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: dialog(folder) + "\n" + footer, folder: folder), .stop)
        }
        // The dialog must be at the foot of the screen.
        let scrolled = dialog(folder) + String(repeating: "\nlater output", count: 30)
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: scrolled, folder: folder), .wait)
        // Only the Yes option, without the No option after it, is not the dialog.
        let noNo = dialog(folder).replacingOccurrences(of: "2. No, exit", with: "")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: noNo, folder: folder), .wait)
    }

    func testTheSessionsOwnInputBoxOrModeFooterStopsTheCheck() {
        let folder = "/Users/someone/repos/project"
        for chrome in ["  ⏵⏵ accept edits on (shift+tab to cycle)", "  ⏸ plan mode on (shift+tab to cycle)",
                       "  ⏵⏵ bypass permissions on", "  auto mode on", "│ >                                        │",
                       "❯", "> Try \"fix lint errors\""] {
            XCTAssertEqual(TerminalControl.trustPromptCheck(screen: dialog(folder) + "\n" + chrome, folder: folder), .stop, chrome)
        }
        // A starship or pure shell prompt with the typed line on it is not the input box.
        let shell = dialog(folder).replacingOccurrences(of: "nick@mac ~ % cd '\(folder)' && claude", with: "❯ source ~/.agentdeck/run/x.sh")
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: shell, folder: folder), .answer(moves: 0))
    }

    func testAReplyShowingTheDialogAboveOtherOutputIsNotAnswered() {
        let folder = "/Users/someone/repos/project"
        // A re-shown reply with the folder alone on a line and both options, then more text,
        // under a custom status line instead of Claude Code's usual footer.
        let reply = """
        ⏺ The dialog looks like this:

          \(folder)

          1. Yes, I trust this folder
          2. No, exit

          That is all it shows.
          Hope that helps.
          Let me know if you want more.
        opus · ctx 12% · 5h 30%
        """
        XCTAssertEqual(TerminalControl.trustPromptCheck(screen: reply, folder: folder), .wait)
    }

    func testResumeAnswersTheTrustPromptOnlyInTheHomeFolder() {
        let home = "/Users/someone"
        XCTAssertTrue(SessionStore.answersTrustOnResume(cwd: home, enabled: true, home: home))
        XCTAssertTrue(SessionStore.answersTrustOnResume(cwd: home + "/", enabled: true, home: home))
        XCTAssertTrue(SessionStore.answersTrustOnResume(cwd: "", enabled: true, home: home))
        XCTAssertFalse(SessionStore.answersTrustOnResume(cwd: home, enabled: false, home: home))
        XCTAssertFalse(SessionStore.answersTrustOnResume(cwd: home + "/repos/cloned", enabled: true, home: home))
        XCTAssertFalse(SessionStore.answersTrustOnResume(cwd: "/Users/someoneelse", enabled: true, home: home))
    }

    // MARK: dropped files

    func testDroppedNamesWithControlCharactersAreSkipped() {
        let paths = ["/tmp/ok file.png", "/tmp/evil\u{1b}[201~\nrm -rf ~.png", "/tmp/bell\u{7}.txt", "/tmp/café (1).txt"]
        let (safe, refused) = DropSupport.typable(paths)
        XCTAssertEqual(safe, ["/tmp/ok file.png", "/tmp/café (1).txt"])
        XCTAssertEqual(refused, 2)
        XCTAssertTrue(DropSupport.refusedMessage(refused).hasPrefix("2 dropped files"))
        // The message is built from the count alone, so no part of a name can reach the screen.
        XCTAssertEqual(DropSupport.refusedMessage(1),
                       "A dropped file was skipped: the name contains control characters, which would act as key presses in the terminal.")
    }

    // MARK: status line installer

    private func settingsFixture(_ text: String, mode: Int = 0o600) throws -> (link: String, real: String) {
        let dotfiles = try folder("dotfiles")
        let claude = try folder("claude")
        let real = dotfiles + "/settings.json"
        try text.write(toFile: real, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: real)
        let link = claude + "/settings.json"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        return (link, real)
    }

    func testInstallerKeepsASymlinkedSettingsFileAndItsPermissions() throws {
        let original = "{\n  \"model\": \"opus\"\n}\n"
        let (link, real) = try settingsFixture(original)
        let backup = link + ".agentdeck-backup"
        try "stale".write(toFile: backup, atomically: true, encoding: .utf8)
        let command = root.appendingPathComponent("statusline.sh").path

        try UsageHook.addStatusLine(settingsPath: link, command: command)

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), real, "the link is still a link")
        let updated = try String(contentsOfFile: real, encoding: .utf8)
        let json = try JSONSerialization.jsonObject(with: Data(updated.utf8)) as? [String: Any]
        XCTAssertEqual((json?["statusLine"] as? [String: Any])?["command"] as? String, command)
        XCTAssertEqual(json?["model"] as? String, "opus")
        XCTAssertEqual(try permissions(real), 0o600)
        XCTAssertEqual(try String(contentsOfFile: backup, encoding: .utf8), original, "the backup is refreshed")
        XCTAssertEqual(try permissions(backup), 0o600)
        XCTAssertEqual(UsageHook.state(settingsPath: link, command: command), .installed)

        // A second install changes nothing.
        try UsageHook.addStatusLine(settingsPath: link, command: command)
        XCTAssertEqual(try String(contentsOfFile: real, encoding: .utf8), updated)
    }

    func testInstallerKeepsWiderPermissionsToo() throws {
        let (link, real) = try settingsFixture("{\n}\n", mode: 0o644)
        try UsageHook.addStatusLine(settingsPath: link, command: "/x/statusline.sh")
        XCTAssertEqual(try permissions(real), 0o644)
    }

    func testInstallerLeavesOtherStatusLinesBrokenJSONAndDanglingLinksAlone() throws {
        let (link, real) = try settingsFixture("{\n  \"statusLine\": {\"type\": \"command\", \"command\": \"mine.sh\"}\n}\n")
        XCTAssertThrowsError(try UsageHook.addStatusLine(settingsPath: link, command: "/x/statusline.sh"))
        XCTAssertFalse(try String(contentsOfFile: real, encoding: .utf8).contains("/x/statusline.sh"))

        try "{ not json".write(toFile: real, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try UsageHook.addStatusLine(settingsPath: link, command: "/x/statusline.sh"))
        XCTAssertEqual(try String(contentsOfFile: real, encoding: .utf8), "{ not json")

        try FileManager.default.removeItem(atPath: real)
        XCTAssertThrowsError(try UsageHook.addStatusLine(settingsPath: link, command: "/x/statusline.sh"))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link), "a dangling link is not replaced")
    }
}
