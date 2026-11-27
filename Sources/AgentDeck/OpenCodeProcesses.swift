import Foundation
import Darwin

/// One interactive opencode TUI that owns the foreground of a terminal.
struct OpenCodeTerminalProcess: Equatable {
    let pid: Int32
    let tty: String
    /// Folder the TUI was started in; opencode records the same path on its sessions.
    let cwd: String
    let startedAt: Date?
    /// A `--session` / `-s` id from the command line. A hint only: `/new` in the TUI moves on.
    var sessionHint: String?
    /// True when started with `--continue` / `-c`, so its session may predate the process.
    var continued = false
}

/// Finds interactive opencode terminals, never `opencode run`, `serve` or other subcommands.
enum OpenCodeProcesses {
    static func live() -> [OpenCodeTerminalProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let bytes = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }
        var result = [OpenCodeTerminalProcess]()
        for pid in pids.prefix(Int(bytes)) where pid > 0 {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
                  isExecutable(String(cString: path)) else { continue }
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var kp = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0,
                  kp.kp_eproc.e_tdev != -1, kp.kp_eproc.e_pgid == kp.kp_eproc.e_tpgid,
                  let tty = TerminalControl.ttyPath(device: kp.kp_eproc.e_tdev),
                  tty.hasPrefix("/dev/tty"), tty != "/dev/tty",
                  let arguments = arguments(pid), isInteractive(arguments: arguments) else { continue }
            var bsd = proc_bsdinfo()
            let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.stride))
            let start = read > 0 ? Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec)) : nil
            var vnode = proc_vnodepathinfo()
            let cwdRead = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, Int32(MemoryLayout<proc_vnodepathinfo>.stride))
            let cwd = cwdRead > 0 ? withUnsafePointer(to: &vnode.pvi_cdir.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            } : ""
            result.append(OpenCodeTerminalProcess(pid: pid, tty: tty, cwd: cwd, startedAt: start,
                                                  sessionHint: sessionHint(arguments: arguments),
                                                  continued: isContinued(arguments: arguments)))
        }
        return result
    }

    /// The native binary, installed directly or through npm (`opencode.exe`).
    static func isExecutable(_ path: String) -> Bool {
        ["opencode", "opencode.exe"].contains(URL(fileURLWithPath: path).lastPathComponent)
    }

    /// The TUI is opencode with no subcommand, or with only a project folder.
    static func isInteractive(arguments: [String]) -> Bool {
        let informational: Set<String> = ["-h", "--help", "-v", "--version"]
        guard !arguments.dropFirst().contains(where: informational.contains) else { return false }
        guard let command = firstPositional(arguments) else { return true }
        return !subcommands.contains(command)
    }

    /// A well-formed `--session` id, unless `--fork` makes the TUI start a new session from it.
    static func sessionHint(arguments: [String]) -> String? {
        guard !arguments.contains("--fork") else { return nil }
        var index = 1
        var hint: String?
        while index < arguments.count {
            let value = arguments[index]
            if value == "--" { break }
            if value == "-s" || value == "--session" {
                hint = index + 1 < arguments.count ? arguments[index + 1] : nil
                index += 2; continue
            }
            if value.hasPrefix("--session=") { hint = String(value.dropFirst("--session=".count)) }
            index += flagsWithValue.contains(value) ? 2 : 1
        }
        guard let hint, isSessionID(hint) else { return nil }
        return hint
    }

    static func isContinued(arguments: [String]) -> Bool {
        let flags = arguments.dropFirst().prefix { $0 != "--" }
        return !flags.contains("--fork") && (flags.contains("-c") || flags.contains("--continue"))
    }

    static func isSessionID(_ value: String) -> Bool {
        value.range(of: "^ses_[0-9a-f]{12}[0-9A-Za-z]{14}$", options: .regularExpression) != nil
    }

    private static let subcommands: Set<String> = ["run", "serve", "web", "acp", "attach", "mcp", "models", "stats",
        "export", "import", "session", "db", "debug", "upgrade", "uninstall", "providers", "auth", "agent",
        "github", "pr", "plugin", "completion", "help"]
    private static let flagsWithValue: Set<String> = ["-s", "--session", "-m", "--model", "--prompt", "--agent",
        "--port", "--hostname", "--log-level", "--mdns-domain", "--cors"]

    private static func firstPositional(_ arguments: [String]) -> String? {
        var index = 1
        while index < arguments.count {
            let value = arguments[index]
            if value == "--" { return nil }
            if flagsWithValue.contains(value) { index += 2; continue }
            if value.hasPrefix("-") { index += 1; continue }
            return value
        }
        return nil
    }

    private static func arguments(_ pid: Int32) -> [String]? {
        var maximum = 0
        var size = MemoryLayout<Int>.stride
        var argmax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&argmax, 2, &maximum, &size, nil, 0) == 0, maximum > 0, maximum <= 4 * 1024 * 1024 else { return nil }
        var buffer = [UInt8](repeating: 0, count: maximum)
        size = maximum
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, argc < 16384 else { return nil }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var result = [String]()
        for _ in 0..<argc {
            guard index < size else { return nil }
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }
}
