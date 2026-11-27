import Foundation
import AppKit

/// What AgentDeck knows about LM Studio at a glance. Model names are not private text.
struct LMStudioStatus: Equatable {
    /// False when neither the app nor its `lms` command line tool is on this Mac.
    var installed = false
    var appRunning = false
    var serverRunning = false
    var port: Int?
    /// Identifiers of the models in memory, as `lms ps` names them.
    var loadedModels: [String] = []
}

/// Starts and inspects LM Studio through its own `lms` tool. Makes no model request and no
/// network request; every argument list is fixed, nothing goes through a shell.
/// Everything here blocks: call it from a background queue.
enum LMStudioControl {
    static let bundleIdentifier = "ai.elementlabs.lmstudio"

    /// The copy `lms bootstrap` installs, then the one inside the app bundle.
    static var lmsPath: String? {
        [NSHomeDirectory() + "/.lmstudio/bin/lms",
         "/Applications/LM Studio.app/Contents/Resources/app/.webpack/lms"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var appRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    /// `lms` is only run while the app is up: with the app closed it may wake LM Studio's
    /// background service, and a status check must not start anything.
    static func status() -> LMStudioStatus {
        var status = LMStudioStatus()
        let lms = lmsPath
        status.installed = lms != nil || NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
        status.appRunning = appRunning
        guard status.appRunning, let lms else { return status }
        if let out = try? run(lms, ["server", "status", "--json"]).output, let server = parseServerStatus(out) {
            status.serverRunning = server.running
            status.port = server.port
        }
        if status.port == nil { status.port = configuredPort() }
        if let out = try? run(lms, ["ps", "--json"]).output { status.loadedModels = parseLoadedModels(out) }
        return status
    }

    /// Opens the app if it is not running, then starts the local server.
    static func start() throws {
        guard let lms = lmsPath else {
            throw ControlError(message: "LM Studio's lms tool was not found. Install LM Studio and open it once, then try again.")
        }
        if !appRunning {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
                throw ControlError(message: "LM Studio is not installed.")
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            let deadline = Date().addingTimeInterval(30)
            while !appRunning {
                guard Date() < deadline else { throw ControlError(message: "LM Studio did not open within 30 seconds.") }
                Thread.sleep(forTimeInterval: 0.5)
            }
            // The app answers `lms` a moment after its process appears.
            Thread.sleep(forTimeInterval: 2)
        }
        try runChecked(lms, ["server", "start"], action: "start LM Studio's server")
    }

    static func stopServer() throws {
        guard let lms = lmsPath else { throw ControlError(message: "LM Studio's lms tool was not found.") }
        try runChecked(lms, ["server", "stop"], action: "stop LM Studio's server")
    }

    /// Model ids under the `lmstudio` provider in opencode's config, in the order written.
    static func configuredModels(configDirectory: String = NSHomeDirectory() + "/.config/opencode") -> [String] {
        guard let data = FileManager.default.contents(atPath: configDirectory + "/opencode.json") else { return [] }
        return parseConfiguredModels(data)
    }

    // MARK: parsing

    /// `lms server status --json`, e.g. `{"running":false,"port":1234}`.
    static func parseServerStatus(_ data: Data) -> (running: Bool, port: Int?)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let running = object["running"] as? Bool else { return nil }
        return (running, port(object["port"]))
    }

    /// `lms ps --json`: an array of loaded models. Each is named by `identifier`, else
    /// `modelKey`, else `path`; entries with none of these are skipped.
    static func parseLoadedModels(_ data: Data) -> [String] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return list.compactMap { item in
            guard let model = item as? [String: Any] else { return nil }
            return ["identifier", "modelKey", "path"].lazy
                .compactMap { model[$0] as? String }.first { !$0.isEmpty }
        }
    }

    /// Ids under `provider.lmstudio.models` in `opencode.json`. `JSONSerialization` drops key
    /// order, so the ids are put back in the order their keys appear in the file text; any not
    /// found there go last, alphabetically. A file that is not plain JSON (comments, trailing
    /// commas) gives no ids.
    static func parseConfiguredModels(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let provider = root["provider"] as? [String: Any],
              let lmstudio = provider["lmstudio"] as? [String: Any],
              let models = lmstudio["models"] as? [String: Any] else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let start = text.range(of: "\"lmstudio\"")?.upperBound ?? text.startIndex
        func position(_ id: String) -> String.Index? {
            guard let encoded = try? JSONSerialization.data(withJSONObject: id,
                                                            options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return nil }
            return text.range(of: String(decoding: encoded, as: UTF8.self), range: start..<text.endIndex)?.lowerBound
        }
        return models.keys.map { ($0, position($0)) }.sorted { a, b in
            switch (a.1, b.1) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.0 < b.0
            }
        }.map(\.0)
    }

    private static func port(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, let port = Int(exactly: number.doubleValue),
              (1...65_535).contains(port) else { return nil }
        return port
    }

    /// The port LM Studio's server is set to use, from the app's own settings.
    private static func configuredPort() -> Int? {
        let path = NSHomeDirectory() + "/.lmstudio/.internal/http-server-config.json"
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return port(object["port"])
    }

    // MARK: processes

    private static func runChecked(_ executable: String, _ arguments: [String], action: String) throws {
        let result = try run(executable, arguments, timeout: 30)
        guard result.status == 0 else {
            let tail = String(result.error.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200))
            throw ControlError(message: "Could not \(action)" + (tail.isEmpty ? "." : ": \(tail)"))
        }
    }

    /// Runs `executable` with a fixed argument list and kills it after `timeout` seconds.
    /// Output goes to temporary files, so a full pipe can never stall the process.
    private static func run(_ executable: String, _ arguments: [String],
                            timeout: TimeInterval = 5) throws -> (status: Int32, output: Data, error: String) {
        let base = NSTemporaryDirectory() + "agentdeck-lms-" + UUID().uuidString
        let outPath = base + ".out", errPath = base + ".err"
        FileManager.default.createFile(atPath: outPath, contents: nil)
        FileManager.default.createFile(atPath: errPath, contents: nil)
        defer {
            try? FileManager.default.removeItem(atPath: outPath)
            try? FileManager.default.removeItem(atPath: errPath)
        }
        guard let out = FileHandle(forWritingAtPath: outPath), let err = FileHandle(forWritingAtPath: errPath) else {
            throw ControlError(message: "Could not run LM Studio's lms tool.")
        }
        defer { try? out.close(); try? err.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw ControlError(message: "LM Studio's lms tool did not answer within \(Int(timeout)) seconds.")
        }
        let output = FileManager.default.contents(atPath: outPath) ?? Data()
        let error = FileManager.default.contents(atPath: errPath) ?? Data()
        return (process.terminationStatus, output, String(decoding: error, as: UTF8.self))
    }
}
