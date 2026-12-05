import AppKit
import Darwin

struct ControlError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Drives agent sessions through iTerm's AppleScript interface. A session is found by
/// the tty of its `claude` process, so nothing here depends on window or tab order.
/// Call from the main thread.
enum TerminalControl {
    private static let iterm = "application id \"com.googlecode.iterm2\""

    /// "/dev/ttys004" for a device number. `devname` hands back a shared buffer, and this is
    /// called from the scan queue and the main thread at once, so the reentrant form is used.
    static func ttyPath(device: dev_t) -> String? {
        guard device != -1 else { return nil }
        var buffer = [CChar](repeating: 0, count: 128)
        guard devname_r(device, S_IFCHR, &buffer, Int32(buffer.count)) != nil else { return nil }
        return "/dev/" + String(cString: buffer)
    }

    static func processStart(pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.stride)) > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
    }

    /// True while `pid` is still the process a session was recorded for. A crashed agent can
    /// leave its record behind, and the pid is later handed to something else, such as a
    /// shell: that process started after the record was written, where the real one started
    /// before it.
    static func isRecordedProcess(pid: Int32, recordedAt: Date) -> Bool {
        guard let start = processStart(pid: pid) else { return false }
        return start <= recordedAt.addingTimeInterval(60)
    }

    private static func executableName(pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: path)).lastPathComponent
    }

    private static func isCodex(pid: Int32) -> Bool { executableName(pid: pid) == "codex" }

    /// The npm package installs opencode's native binary as `opencode.exe`, even on macOS.
    private static func isOpenCode(pid: Int32) -> Bool {
        ["opencode", "opencode.exe"].contains(executableName(pid: pid))
    }

    /// Before any input or signal is sent: the session's process must still be the agent it
    /// was recorded as, and must still own the foreground of its terminal.
    static func ownsTerminal(_ session: AgentSession) -> Bool {
        guard let tty = session.tty, ownsTerminal(pid: session.pid, tty: tty) else { return false }
        switch session.provider {
        case .claude: return isRecordedProcess(pid: session.pid, recordedAt: session.startedAt)
        case .codex: return isCodex(pid: session.pid)
        case .lmStudio: return isOpenCode(pid: session.pid)
        }
    }

    static func ownsTerminal(pid: Int32, tty: String) -> Bool {
        guard pid > 1 else { return false }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0,
              info.kp_eproc.e_pgid == info.kp_eproc.e_tpgid else { return false }
        return ttyPath(device: info.kp_eproc.e_tdev) == tty
    }

    /// Line ends as the terminal expects them, and whether the text needs a bracketed paste.
    /// Text copied from a web page or a Windows file ends lines with CR or CRLF, and a bare
    /// CR typed into the terminal submits the message partway through.
    static func payload(_ text: String) -> (text: String, multiline: Bool) {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (unified, unified.unicodeScalars.contains("\n"))
    }

    /// Types `text` into the session and presses Return.
    static func send(tty: String, text: String) throws {
        let (trimmed, multiline) = payload(text)
        guard !trimmed.isEmpty else { return }
        // Multi-line text goes in as a bracketed paste so inner newlines don't submit early.
        let payload = multiline
            ? "(character id 27) & \"[200~\" & \(quote(trimmed)) & (character id 27) & \"[201~\""
            : quote(trimmed)
        try withSession(tty: tty, body: """
            tell s to write text (\(payload)) newline NO
            delay 0.25
            tell s to write text (character id 13) newline NO
            """)
    }

    /// Presses one key in the session without Return. Used to pick a numbered option.
    static func press(tty: String, key: String) throws {
        try withSession(tty: tty, body: "tell s to write text \(quote(key)) newline NO")
    }

    /// Sends Escape, which interrupts the current turn in Claude Code and Codex. opencode
    /// needs two presses: the first arms the interrupt and the second, within five seconds,
    /// aborts the turn.
    static func interrupt(tty: String, presses: Int = 1) throws {
        let press = "tell s to write text (character id 27) newline NO"
        try withSession(tty: tty, body: Array(repeating: press, count: max(1, presses)).joined(separator: "\ndelay 0.3\n"))
    }

    /// Brings the session's iTerm tab to the front.
    static func focus(tty: String) throws {
        try withSession(tty: tty, body: """
            select w
            tell t to select
            tell s to select
            activate
            """)
    }

    /// Opens a new iTerm tab in `directory` and starts `claude` there.
    /// Returns the tty of the new tab so follow-up steps can find it.
    @discardableResult
    static func launch(directory: String, prompt: String, model: String?, effort: String?,
                       permissionMode: String?, name: String?, continueLast: Bool = false) throws -> String {
        var args = ["claude"]
        if continueLast { args.append("--continue") }
        if let model { args += ["--model", shellQuote(model)] }
        if let effort { args += ["--effort", shellQuote(effort)] }
        if let permissionMode { args += ["--permission-mode", shellQuote(permissionMode)] }
        if let name, !name.isEmpty { args += ["--name", shellQuote(name)] }

        if let file = try promptFile(prompt) {
            args += ["--", "\"$(cat \(shellQuote(file)))\""]
        }
        let command = "cd \(shellQuote(directory)) && \(args.joined(separator: " "))"
        return try openTab(command: command)
    }

    static let promptDirectory = NSHomeDirectory() + "/Library/Application Support/AgentDeck/prompts"

    /// The prompt goes through a file so quoting and newlines survive the shell. Nil when blank.
    private static func promptFile(_ prompt: String, in dir: String = TerminalControl.promptDirectory) throws -> String? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = "\(dir)/\(UUID().uuidString).txt"
        try trimmed.write(toFile: file, atomically: true, encoding: .utf8)
        return file
    }

    /// Opens a new iTerm tab in `directory` and starts `opencode` there on an LM Studio model.
    /// `model` is the id as opencode's config lists it under the `lmstudio` provider.
    @discardableResult
    static func launchOpenCode(directory: String, prompt: String, model: String?) throws -> String {
        try openTab(command: try openCodeLaunchCommand(directory: directory, prompt: prompt, model: model))
    }

    /// Kept separate from `launchOpenCode` so the quoting can be tested without opening a tab.
    /// The model id comes from opencode's config file and is quoted like any other input.
    static func openCodeLaunchCommand(directory: String, prompt: String, model: String?,
                                      promptDirectory: String = TerminalControl.promptDirectory) throws -> String {
        let folder = try existingFolder(directory, missing: "The chosen folder does not exist.")
        var args = ["opencode"]
        if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            args += ["--model", shellQuote(model.hasPrefix("lmstudio/") ? model : "lmstudio/" + model)]
        }
        if let file = try promptFile(prompt, in: promptDirectory) {
            // One word, so a prompt that begins with a dash is not read as an option.
            args.append("--prompt=\"$(cat \(shellQuote(file)))\"")
        }
        return "cd \(shellQuote(folder)) && \(args.joined(separator: " "))"
    }

    /// Resume uses the provider's own CLI and leaves the terminal in charge of the chat.
    @discardableResult
    static func resume(directory: String, provider: AgentProvider, sessionId: String) throws -> String {
        let command = try resumeCommand(directory: directory, provider: provider, sessionId: sessionId)
        return try openTab(command: command)
    }

    static func resumeCommand(directory: String, provider: AgentProvider, sessionId: String) throws -> String {
        let valid: Bool
        let arguments: String
        switch provider {
        case .claude: (valid, arguments) = (UUID(uuidString: sessionId) != nil, "claude --resume")
        case .codex: (valid, arguments) = (UUID(uuidString: sessionId) != nil, "codex resume")
        case .lmStudio: (valid, arguments) = (isOpenCodeSessionId(sessionId), "opencode --session")
        }
        guard valid else { throw ControlError(message: "This saved chat has an invalid session ID.") }
        let folder = try existingFolder(directory, missing: "The chat's original folder no longer exists, so it cannot be resumed there.")
        return "cd \(shellQuote(folder)) && \(arguments) \(shellQuote(sessionId))"
    }

    /// opencode's ids: `ses_`, twelve hex digits, then fourteen base62 characters.
    static func isOpenCodeSessionId(_ id: String) -> Bool {
        id.utf8.count == 30 && id.range(of: "^ses_[0-9a-f]{12}[0-9A-Za-z]{14}$", options: .regularExpression) != nil
    }

    /// An empty path means the home folder. The path stays out of `missing`: errors are
    /// shown in Privacy Mode too.
    private static func existingFolder(_ directory: String, missing: String) throws -> String {
        let folder = directory.isEmpty ? NSHomeDirectory() : directory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ControlError(message: missing)
        }
        return folder
    }

    /// When iTerm is starting (after a restart, say), it opens its own startup window a
    /// moment after launch. Counting windows straight away found none, so a second window was
    /// made and iTerm's stayed empty beside it. While iTerm is starting, wait for its windows
    /// to settle, then use the startup window if it is a lone, fresh shell; otherwise add a
    /// tab, so a restored window with a program or old output in it is never typed into.
    private static func openTab(command: String) throws -> String {
        let starting = iTermStarting()
        defer {
            // The startup window is used once per iTerm launch: a second task launched a
            // moment later must not be typed into the first one's still-quiet shell.
            if starting { startupWindowTakenBy = itermApp()?.processIdentifier }
        }
        return try run("""
            set starting to \(starting ? "true" : "false")
            tell \(iterm)
                activate
                if starting then
                    repeat 40 times
                        if (count of windows) > 0 then exit repeat
                        delay 0.1
                    end repeat
                    -- Restored windows open one after another: wait until the count holds.
                    repeat 6 times
                        set seen to (count of windows)
                        delay 0.4
                        if (count of windows) = seen then exit repeat
                    end repeat
                end if
                set w to missing value
                if starting and (count of windows) = 1 then
                    set candidate to window 1
                    if not (is hotkey window of candidate) and (count of tabs of candidate) = 1 ¬
                        and (count of sessions of current tab of candidate) = 1 then
                        set filled to 0
                        repeat with p in paragraphs of (contents of current session of current tab of candidate)
                            if (length of p) > 0 then set filled to filled + 1
                        end repeat
                        -- A fresh shell shows at most a login line and a prompt.
                        if filled ≤ 3 then set w to candidate
                    end if
                end if
                if w is missing value and (count of windows) > 0 then
                    set w to current window
                    if w is not missing value then tell w to create tab with default profile
                end if
                if w is missing value then
                    set w to (create window with default profile)
                end if
                tell current session of current tab of w to write text \(quote(command))
                return tty of current session of current tab of w
            end tell
            """)
    }

    /// The iTerm process whose startup window a launch has already used.
    private static var startupWindowTakenBy: pid_t?

    private static func itermApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.googlecode.iterm2").first
    }

    /// True when iTerm is not running, or launched in the last ten seconds and so may not
    /// have opened its startup window yet. False when iTerm is set to open no window at
    /// startup, so a launch never waits for one that will not come.
    private static func iTermStarting() -> Bool {
        let noWindow = CFPreferencesCopyAppValue("OpenNoWindowsAtStartup" as CFString,
                                                 "com.googlecode.iterm2" as CFString) as? Bool ?? false
        if noWindow { return false }
        guard let app = itermApp() else { return true }
        guard app.processIdentifier != startupWindowTakenBy, let launched = app.launchDate else { return false }
        return Date().timeIntervalSince(launched) < 10
    }

    /// Claude Code asks "do you trust this folder" before starting in a folder it has not
    /// been approved for (and every time in the home folder). If that prompt is on screen
    /// in the given tab, choose "Yes, I trust this folder". Returns true once answered.
    static func answerTrustPrompt(tty: String) throws -> Bool {
        let result = try run("""
            tell \(iterm)
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if (tty of s) is \(quote(tty)) then
                                -- Only the foot of the screen, and only with the prompt's
                                -- "No, ..." choice there too: a resumed chat that merely
                                -- mentions the phrase must not be answered.
                                set ps to paragraphs of (contents of s)
                                set n to count of ps
                                set foot to ""
                                if n > 0 then
                                    set startAt to n - 24
                                    if startAt < 1 then set startAt to 1
                                    set AppleScript's text item delimiters to linefeed
                                    set foot to (items startAt thru n of ps) as text
                                    set AppleScript's text item delimiters to ""
                                end if
                                if foot contains "Yes, I trust this folder" and foot contains "No, " then
                                    tell s to write text ((character id 27) & "[B") newline NO
                                    delay 0.3
                                    tell s to write text (character id 13) newline NO
                                    return "answered"
                                end if
                                return "waiting"
                            end if
                        end repeat
                    end repeat
                end repeat
                return "notfound"
            end tell
            """)
        return result == "answered"
    }

    static func terminate(pid: Int32) {
        guard pid > 1 else { return }
        kill(pid, SIGTERM)
    }

    // MARK: plumbing

    private static func withSession(tty: String, body: String) throws {
        let result = try run("""
            tell \(iterm)
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if (tty of s) is \(quote(tty)) then
                                \(body)
                                return "ok"
                            end if
                        end repeat
                    end repeat
                end repeat
                return "notfound"
            end tell
            """)
        if result != "ok" {
            throw ControlError(message: "No iTerm tab found on \(tty). This session may be running in another terminal.")
        }
    }

    @discardableResult
    private static func run(_ source: String) throws -> String {
        guard let script = NSAppleScript(source: source) else {
            throw ControlError(message: "Could not build the AppleScript.")
        }
        var error: NSDictionary?
        let output = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 {
                throw ControlError(message: "AgentDeck is not allowed to control iTerm. Turn it on in System Settings → Privacy & Security → Automation.")
            }
            throw ControlError(message: error[NSAppleScript.errorMessage] as? String ?? "AppleScript error \(code)")
        }
        return output.stringValue ?? ""
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
