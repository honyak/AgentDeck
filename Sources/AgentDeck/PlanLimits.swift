import Foundation

/// One plan limit as Anthropic reports it: the 5-hour session, the weekly total, or a
/// weekly cap scoped to one model (for example Fable).
struct PlanLimit: Identifiable, Equatable {
    let id: String
    let title: String
    let percent: Double
    let resetsAt: Date?
}

struct PlanBreakdownRow: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let percentOfLimit: Double
}

struct PlanLimitsReport: Equatable {
    var limits: [PlanLimit] = []
    var breakdown: [PlanBreakdownRow] = []
    var fetched = Date()
}

/// Asks Anthropic's usage endpoint for the same numbers `/usage` shows. This is the only
/// source of model-specific caps. It reads the Claude Code login token from the keychain
/// (through /usr/bin/security, as Claude Code does) and never refreshes or stores it.
/// Reading usage is free and does not count against the plan.
enum PlanLimitsFetcher {
    static func fetch() async throws -> PlanLimitsReport {
        // This endpoint is undocumented and may change or stop working at any time. The token
        // is sent with this one request only and is not kept or logged.
        let token = try accessToken()
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("AgentDeck", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw ControlError(message: code == 401
                ? "Claude login has expired; it renews the next time a Claude session makes a request."
                : "Usage request failed (HTTP \(code)).")
        }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> PlanLimitsReport {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ControlError(message: "Usage response was not readable.")
        }
        var report = PlanLimitsReport()
        for (index, item) in (root["limits"] as? [[String: Any]] ?? []).enumerated() {
            guard let percent = (item["percent"] as? NSNumber)?.doubleValue else { continue }
            let kind = item["kind"] as? String ?? "limit"
            let model = ((item["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
            let title: String
            switch kind {
            case "session": title = "5-hour limit"
            case "weekly_all": title = "Weekly, all models"
            case "weekly_scoped": title = "Weekly, \(model ?? "one model")"
            default: title = kind.replacingOccurrences(of: "_", with: " ").capitalized
            }
            report.limits.append(PlanLimit(id: "\(index)-\(kind)-\(model ?? "")", title: title, percent: percent,
                                           resetsAt: date(item["resets_at"] as? String)))
        }
        let rows = (root["seven_day_breakdown"] as? [String: Any])?["rows"] as? [[String: Any]] ?? []
        report.breakdown = rows.compactMap { row in
            guard let name = row["display_name"] as? String,
                  let percent = (row["percent_of_limit"] as? NSNumber)?.doubleValue, percent > 0 else { return nil }
            return PlanBreakdownRow(name: name, percentOfLimit: percent)
        }
        return report
    }

    /// "2026-11-26T04:19:59.512940+00:00" — drop the fraction, which the system parser rejects at six digits.
    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: trimmed)
    }

    private static func accessToken() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = (root["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String, !token.isEmpty else {
            throw ControlError(message: "Could not read the Claude Code login from the keychain.")
        }
        return token
    }
}
