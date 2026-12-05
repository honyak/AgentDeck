import Foundation

/// Plan usage (the 5-hour and weekly limits) is not stored anywhere on disk. Claude Code
/// does pass it to a status line script, so AgentDeck installs a small one that saves
/// each payload to ~/.agentdeck/status/<session>.json. No network call, no login token.
enum UsageHook {
    static let directory = NSHomeDirectory() + "/.agentdeck"
    static let statusDirectory = directory + "/status"
    static let scriptPath = directory + "/statusline.sh"
    private static let settingsPath = NSHomeDirectory() + "/.claude/settings.json"

    private static let script = """
    #!/bin/sh
    # Installed by AgentDeck. Saves the status payload Claude Code sends on stdin so the
    # app can show plan usage, cost and context size. Prints one short line for the terminal.
    dir="$HOME/.agentdeck/status"
    mkdir -p "$dir"
    tmp="$dir/.tmp.$$"
    cat > "$tmp"
    id=$(/usr/bin/sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\\([^"]*\\)".*/\\1/p' "$tmp" | /usr/bin/head -1)
    mv -f "$tmp" "$dir/${id:-unknown}.json"
    if [ -x /usr/bin/jq ]; then
      /usr/bin/jq -r '[
        (.model.display_name // empty),
        (if .context_window.used_percentage != null then "ctx \\(.context_window.used_percentage | floor)%" else empty end),
        (if .rate_limits.five_hour.used_percentage != null then "5h \\(.rate_limits.five_hour.used_percentage | floor)%" else empty end),
        (if .rate_limits.seven_day.used_percentage != null then "week \\(.rate_limits.seven_day.used_percentage | floor)%" else empty end)
      ] | join(" · ")' "$dir/${id:-unknown}.json" 2>/dev/null
    fi
    """

    enum State: Equatable {
        case installed
        case notInstalled
        case otherStatusLine   // the user already has their own; leave it alone
    }

    static var state: State { state(settingsPath: settingsPath, command: scriptPath) }

    static func state(settingsPath: String, command: String) -> State {
        guard let text = try? String(contentsOfFile: settingsPath, encoding: .utf8) else { return .notInstalled }
        if text.contains(command) || text.contains("~/.agentdeck/statusline.sh") { return .installed }
        return text.contains("\"statusLine\"") ? .otherStatusLine : .notInstalled
    }

    static func writeScript() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: statusDirectory, withIntermediateDirectories: true)
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
    }

    /// Writes the script and adds a `statusLine` entry to ~/.claude/settings.json.
    static func install() throws {
        try writeScript()
        try addStatusLine(settingsPath: settingsPath, command: scriptPath)
    }

    /// The settings file is edited as text so its layout and key order are untouched. A
    /// symlinked settings file (kept in a dotfiles repo, say) stays a link: the file it points
    /// to is the one rewritten, and it keeps its permissions. The backup next to `settingsPath`
    /// is refreshed on every edit.
    static func addStatusLine(settingsPath: String, command: String) throws {
        switch state(settingsPath: settingsPath, command: command) {
        case .installed:
            return
        case .otherStatusLine:
            throw ControlError(message: "settings.json already has its own status line, so AgentDeck left it alone.")
        case .notInstalled:
            break
        }
        let fm = FileManager.default
        let target = try realFile(settingsPath)
        let original = (try? String(contentsOfFile: target, encoding: .utf8)) ?? "{\n}\n"
        guard let brace = original.firstIndex(of: "{") else {
            throw ControlError(message: "settings.json is not a JSON object.")
        }
        let body = original[original.index(after: brace)...]
        let isEmpty = body.trimmingCharacters(in: .whitespacesAndNewlines) == "}"
        let entry = "\n  \"statusLine\": {\n    \"type\": \"command\",\n    \"command\": \"\(command)\"\n  }" + (isEmpty ? "" : ",")
        let updated = String(original[...brace]) + entry + body
        guard (try? JSONSerialization.jsonObject(with: Data(updated.utf8))) is [String: Any] else {
            throw ControlError(message: "Could not add the status line without breaking settings.json, so nothing was changed.")
        }
        let permissions = (try? fm.attributesOfItem(atPath: target))?[.posixPermissions] as? NSNumber
        let backup = settingsPath + ".agentdeck-backup"
        try original.write(toFile: backup, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: backup)
        try updated.write(toFile: target, atomically: true, encoding: .utf8)
        if let permissions { try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target) }
    }

    /// The file a path finally points to. A link to a missing file is refused rather than
    /// replaced by a regular file.
    private static func realFile(_ path: String) throws -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil {
            throw ControlError(message: "settings.json is a link to a file that does not exist, so nothing was changed.")
        }
        return path
    }
}
