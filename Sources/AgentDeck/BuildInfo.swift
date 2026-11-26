import Foundation

/// Which build this is. `build.sh` stamps the version, commit and time into Info.plist,
/// so the installed app can always be matched to a commit.
enum BuildInfo {
    private static func value(_ key: String) -> String? {
        (Bundle.main.infoDictionary?[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var version: String { value("CFBundleShortVersionString") ?? "dev" }
    /// Short commit hash, with "+dirty" when built from uncommitted changes.
    static var commit: String? { value("AgentDeckCommit") }
    static var branch: String? { value("AgentDeckBranch") }
    static var builtAt: String? { value("AgentDeckBuiltAt") }

    /// "0.7.0 (fad64e3)"
    static var short: String { commit.map { "\(version) (\($0))" } ?? version }

    /// "AgentDeck 0.7.0 (fad64e3) · main · built 2026-11-26 09:10"
    static var full: String {
        (["AgentDeck \(short)"] + [branch, builtAt.map { "built \($0)" }].compactMap { $0 }).joined(separator: " · ")
    }

    /// True for anything but a clean build of main: worth saying so on screen.
    static var isUnreleased: Bool { commit?.hasSuffix("+dirty") == true || (branch != nil && branch != "main") }
}
