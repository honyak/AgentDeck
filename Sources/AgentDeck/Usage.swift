import Foundation
import SwiftUI
import AppKit

struct TokenUsage: Equatable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var messages = 0

    var total: Int { input + output + cacheRead + cacheWrite }

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead,
                   cacheWrite: a.cacheWrite + b.cacheWrite, messages: a.messages + b.messages)
    }

    static func - (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input - b.input, output: a.output - b.output, cacheRead: a.cacheRead - b.cacheRead,
                   cacheWrite: a.cacheWrite - b.cacheWrite, messages: a.messages - b.messages)
    }
}

struct ToolCount: Equatable, Identifiable {
    var id: String { name }
    let name: String
    let count: Int
}

/// Token usage for one session, counted from its transcript since the session began.
struct UsageSnapshot: Equatable {
    var main = TokenUsage()
    var subagents = TokenUsage()
    var tools: [ToolCount] = []
    /// Output tokens per minute for the last 60 minutes, oldest first. Includes subagents.
    var perMinuteOutput: [Int] = Array(repeating: 0, count: 60)

    var combined: TokenUsage { main + subagents }
    var outputLastHour: Int { perMinuteOutput.reduce(0, +) }
}

/// Chart colors: the validated data-viz palette, stepped separately for light and dark.
enum Palette {
    static let blue = dynamic(light: 0x257de0, dark: 0x338ced)
    static let orange = dynamic(light: 0xf47230, dark: 0xe76624)
    static let aqua = dynamic(light: 0x00b894, dark: 0x00a888)
    static let yellow = dynamic(light: 0xf2a600, dark: 0xd28e05)
    static let red = dynamic(light: 0xec4647, dark: 0xeb6263)
    static let track = Color.primary.opacity(0.1)
    /// A fill with room left: no hue, so colour on a meter only ever means "close" or "full".
    static let calm = dynamic(light: 0x8e8e93, dark: 0xa1a1a6)

    /// Every usage meter (plan limits, context): calm, then yellow, then red.
    static func level(_ percent: Double, warn: Double = levelWarn, alarm: Double = 90) -> Color {
        percent >= alarm ? red : percent >= warn ? yellow : calm
    }
    static let levelWarn: Double = 70

    /// `level` for small text: the light-mode yellow and red are too pale to read at 9 pt.
    static func levelText(_ percent: Double) -> Color {
        percent >= 90 ? dynamic(light: 0xc62828, dark: 0xeb6263)
            : percent >= levelWarn ? dynamic(light: 0x9a6a00, dark: 0xd28e05) : calm
    }

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                           blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }

    /// Context fill: calm until it is worth acting on. Always shown with its percentage.
    static func context(_ fraction: Double) -> Color {
        level(fraction * 100, warn: 60, alarm: 85)
    }
}

extension AgentSession {
    /// Claude Code does not record the window size, so this is inferred from the model
    /// and from how far the context has already grown.
    var contextWindow: Int {
        if let exact = info.contextWindowTokens, exact > 0 { return exact }
        if let exact = reported?.contextWindowSize, exact > 0 { return exact }
        if provider != .claude { return 0 }
        let model = (info.model ?? "").lowercased()
        let large = model.contains("fable") || model.contains("mythos") || model.contains("[1m]")
            || (info.contextTokens ?? 0) > 200_000
        return large ? 1_000_000 : 200_000
    }

    var contextFraction: Double {
        guard contextWindow > 0 else { return 0 }
        return min(1, Double(info.contextTokens ?? 0) / Double(contextWindow))
    }

    /// True when the window size came from Claude Code rather than a guess.
    var contextWindowIsExact: Bool { (info.contextWindowTokens ?? 0) > 0 || (reported?.contextWindowSize ?? 0) > 0 }

    var contextPercent: String { contextWindow > 0 && info.contextTokens != nil ? "\(Int((contextFraction * 100).rounded()))%" : "—" }
}

/// One rate-limit window from Claude Code's status payload.
struct LimitWindow: Equatable {
    let usedPercent: Double
    let resetsAt: Date
}

/// What Claude Code last reported for a session through the status line hook.
struct StatusPayload: Equatable {
    var updated = Date.distantPast
    var contextWindowSize: Int?
    var costUSD: Double?
    var linesAdded: Int?
    var linesRemoved: Int?
    var cacheHitRatio: Double?
    var fiveHour: LimitWindow?
    var sevenDay: LimitWindow?
}

/// Account-wide plan usage, taken from whichever session reported most recently.
struct PlanUsage: Equatable {
    var fiveHour: LimitWindow?
    var sevenDay: LimitWindow?
    var updated: Date

    static func color(_ percent: Double) -> Color {
        Palette.level(percent)
    }
}

extension Format {
    static func money(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value >= 100 ? String(format: "$%.0f", value) : String(format: "$%.2f", value)
    }

    static func countdown(to date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSinceNow))
        let d = seconds / 86_400, h = (seconds % 86_400) / 3_600, m = (seconds % 3_600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
}
