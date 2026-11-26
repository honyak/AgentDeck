import Foundation
import Darwin

struct CodexTerminalProcess {
    let pid: Int32
    let tty: String
    let candidateSessionIDs: Set<String>
    let startedAt: Date?
    var cwd: String = ""
}

/// Matches the actual interactive native CLI, never its shared desktop app server.
enum CodexProcesses {
    static func live() -> [CodexTerminalProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let bytes = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return [] }
        var result = [CodexTerminalProcess]()
        for pid in pids.prefix(Int(bytes)) where pid > 0 {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(cString: path)
            guard URL(fileURLWithPath: executable).lastPathComponent == "codex" else { continue }
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var kp = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0,
                  kp.kp_eproc.e_tdev != -1, kp.kp_eproc.e_pgid == kp.kp_eproc.e_tpgid,
                  let tty = TerminalControl.ttyPath(device: kp.kp_eproc.e_tdev) else { continue }
            guard let arguments = arguments(pid), isInteractive(executable: executable, arguments: arguments, tty: tty) else { continue }
            let paths = rolloutPaths(pid)
            let ids = candidateIDs(arguments: arguments, rolloutPaths: paths)
            var bsd = proc_bsdinfo()
            let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.stride))
            let start = read > 0 ? Date(timeIntervalSince1970: Double(bsd.pbi_start_tvsec)) : nil
            var vnode = proc_vnodepathinfo()
            let cwdRead = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, Int32(MemoryLayout<proc_vnodepathinfo>.stride))
            let cwd = cwdRead > 0 ? withUnsafePointer(to: &vnode.pvi_cdir.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            } : ""
            result.append(CodexTerminalProcess(pid: pid, tty: tty, candidateSessionIDs: ids, startedAt: start, cwd: cwd))
        }
        return result
    }

    static func isInteractive(executable: String, arguments: [String], tty: String?) -> Bool {
        guard URL(fileURLWithPath: executable).lastPathComponent == "codex",
              let tty, tty.hasPrefix("/dev/tty"), tty != "/dev/tty" else { return false }
        let command = firstPositional(arguments)
        let nonInteractive: Set<String> = ["exec", "e", "review", "app-server", "mcp-server", "mcp", "login", "logout", "completion", "sandbox", "debug", "apply", "a", "cloud", "features", "help"]
        return !nonInteractive.contains(command ?? "") && !arguments.contains("--help") && !arguments.contains("--version")
    }

    static func candidateIDs(arguments: [String], rolloutPaths: [String]) -> Set<String> {
        let paths = Set(rolloutPaths.compactMap { path -> String? in
            guard URL(fileURLWithPath: path).lastPathComponent.hasPrefix("rollout-"), path.hasSuffix(".jsonl") else { return nil }
            return uuid(in: URL(fileURLWithPath: path).lastPathComponent)
        })
        if !paths.isEmpty { return paths }
        // `fork` creates a different UUID, so its source argument cannot identify
        // the new live chat. Explicit resume is the only argument fallback.
        guard firstPositional(arguments) == "resume", !arguments.contains("--fork"), !arguments.contains("--last"),
              let index = arguments.firstIndex(of: "resume") else { return [] }
        var position = index + 1
        while position < arguments.count {
            let value = arguments[position]
            if value == "--" { position += 1; break }
            if flagsWithValue.contains(value) { position += 2; continue }
            if value.hasPrefix("-") { position += 1; continue }
            break
        }
        // Only the SESSION_ID positional can identify the live session. Later
        // positional arguments are prompts and may themselves contain UUIDs.
        guard position < arguments.count, let id = uuid(in: arguments[position]),
              id == arguments[position].lowercased() else { return [] }
        return [id]
    }

    private static let flagsWithValue: Set<String> = ["-m", "--model", "-p", "--profile", "-c", "--config", "-s", "--sandbox", "-a", "--ask-for-approval", "-C", "--cd", "--add-dir", "-i", "--image", "--enable", "--disable", "--local-provider"]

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

    private static let idPattern = try! NSRegularExpression(pattern: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
    private static func uuid(in value: String) -> String? {
        guard let match = idPattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range, in: value) else { return nil }
        return String(value[range]).lowercased()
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

    private static func rolloutPaths(_ pid: Int32) -> [String] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0, size < 8 * 1024 * 1024 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 16)
        let read = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard read > 0 else { return [] }
        var paths = [String]()
        for fd in descriptors.prefix(Int(read) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout<vnode_fdinfowithpath>.stride)) > 0 else { continue }
            let path = withUnsafePointer(to: &info.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if path.hasSuffix(".jsonl"), path.contains("/rollout-") { paths.append(path) }
        }
        return paths
    }
}
