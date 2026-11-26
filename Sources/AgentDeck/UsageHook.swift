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

    static var state: State {
        guard let text = try? String(contentsOfFile: settingsPath, encoding: .utf8) else { return .notInstalled }
        if text.contains(scriptPath) || text.contains("~/.agentdeck/statusline.sh") { return .installed }
        return text.contains("\"statusLine\"") ? .otherStatusLine : .notInstalled
    }

    /// Writes the script and adds a `statusLine` entry to ~/.claude/settings.json.
    /// The settings file is edited as text so its layout and key order are untouched,
    /// and a backup is kept next to it.
    static func writeScript() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: statusDirectory, withIntermediateDirectories: true)
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
    }

    static func install() throws {
        let fm = FileManager.default
        try writeScript()

        switch state {
        case .installed:
            return
        case .otherStatusLine:
            throw ControlError(message: "settings.json already has its own status line, so AgentDeck left it alone.")
        case .notInstalled:
            break
        }
        let original = (try? String(contentsOfFile: settingsPath, encoding: .utf8)) ?? "{\n}\n"
        guard let brace = original.firstIndex(of: "{") else {
            throw ControlError(message: "settings.json is not a JSON object.")
        }
        let body = original[original.index(after: brace)...]
        let isEmpty = body.trimmingCharacters(in: .whitespacesAndNewlines) == "}"
        let entry = "\n  \"statusLine\": {\n    \"type\": \"command\",\n    \"command\": \"\(scriptPath)\"\n  }" + (isEmpty ? "" : ",")
        let updated = String(original[...brace]) + entry + body
        guard (try? JSONSerialization.jsonObject(with: Data(updated.utf8))) is [String: Any] else {
            throw ControlError(message: "Could not add the status line without breaking settings.json, so nothing was changed.")
        }
        let backup = NSHomeDirectory() + "/.claude/settings.json.agentdeck-backup"
        if !fm.fileExists(atPath: backup) { try? original.write(toFile: backup, atomically: true, encoding: .utf8) }
        try updated.write(toFile: settingsPath, atomically: true, encoding: .utf8)
    }
}
