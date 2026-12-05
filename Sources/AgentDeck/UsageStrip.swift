import SwiftUI

/// Every plan limit at a glance, small enough for the window's title bar: a slim bar per
/// limit, coloured by how full it is. A number shows only once a limit is close, or on hover.
struct UsageStrip: View {
    struct Meter: Identifiable, Equatable {
        let id: String
        /// Short, for the strip: "5H", "WEEK", "FABLE".
        let label: String
        /// Long, for the tooltip.
        let title: String
        let provider: AgentProvider
        let percent: Double
        let resetsAt: Date?
    }

    enum Style: String { case lines, ticks }

    let meters: [Meter]
    var style: Style = .lines
    /// From this percent the number shows without hovering.
    var closeAt: Double = 75

    var body: some View {
        HStack(spacing: 14) {
            ForEach(groups, id: \.provider) { group in
                HStack(spacing: 10) {
                    // Which plan, as a dot in its colour; the bars say the rest.
                    Circle().fill(group.provider.color).frame(width: 5, height: 5)
                        .help("\(group.provider.title) plan")
                    ForEach(group.meters) { meter in
                        UsageMeterView(meter: meter, style: style, closeAt: closeAt)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Plan usage")
    }

    private var groups: [(provider: AgentProvider, meters: [Meter])] {
        var order: [AgentProvider] = []
        for meter in meters where !order.contains(meter.provider) { order.append(meter.provider) }
        return order.map { provider in (provider, meters.filter { $0.provider == provider }) }
    }

    /// Cool while there is room, sweeping round the colour wheel (teal, blue, violet, magenta)
    /// to a hot pink as a limit fills. Round the wheel rather than across it, so no point on
    /// the way turns grey.
    static func heat(_ percent: Double, light: Bool = false) -> Color {
        let p = min(max(percent, 0), 100) / 100
        // Most of the sweep is kept for the last half, where it matters.
        let eased = p < 0.5 ? p * 0.6 : 0.3 + (p - 0.5) * 1.4
        // On a light title bar the same hues, deeper, so the cool end still reads.
        return Color(hue: 0.49 + 0.47 * eased, saturation: light ? 0.8 + 0.1 * p : 0.62 + 0.2 * p, brightness: light ? 0.82 : 1)
    }
}

/// One limit: a tiny label and a slim bar.
struct UsageMeterView: View {
    let meter: UsageStrip.Meter
    let style: UsageStrip.Style
    let closeAt: Double
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    private var close: Bool { meter.percent >= closeAt }
    private func heat(_ percent: Double) -> Color { UsageStrip.heat(percent, light: scheme == .light) }

    var body: some View {
        HStack(spacing: 5) {
            Text(meter.label)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(close ? AnyShapeStyle(heat(meter.percent)) : AnyShapeStyle(.secondary))
            bar.frame(width: 54, height: 6)
            // Always laid out, so showing it on hover does not widen and shift the strip.
            Text("\(Int(meter.percent.rounded()))%")
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(close ? AnyShapeStyle(heat(meter.percent)) : AnyShapeStyle(.secondary))
                .frame(minWidth: 26, alignment: .leading)
                .opacity(close || hovering ? 1 : 0)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(meter.title)
        .accessibilityValue("\(Int(meter.percent.rounded())) percent used")
    }

    @ViewBuilder private var bar: some View {
        let fraction = min(max(meter.percent / 100, 0), 1)
        let hot = heat(meter.percent)
        switch style {
        case .lines:
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(LinearGradient(colors: [heat(0), hot], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(g.size.width * fraction, fraction > 0 ? 6 : 0))
                        // A soft glow, stronger as the limit gets close.
                        .shadow(color: hot.opacity(close ? 0.75 : 0.35), radius: close ? 4 : 2)
                }
            }
            .frame(height: 4)
        case .ticks:
            let count = 12
            HStack(spacing: 1.5) {
                ForEach(0..<count, id: \.self) { i in
                    let lit = Double(i) < fraction * Double(count) - 0.001
                    RoundedRectangle(cornerRadius: 1)
                        .fill(lit ? heat(Double(i + 1) / Double(count) * 100) : Color.primary.opacity(0.09))
                        .shadow(color: lit && close ? hot.opacity(0.6) : .clear, radius: 2)
                }
            }
        }
    }

    private var tooltip: String {
        var text = "\(meter.title): \(Int(meter.percent.rounded()))% used"
        if let resets = meter.resetsAt {
            text += ", resets " + resets.formatted(.relative(presentation: .named))
        }
        return text
    }
}

extension UsageStrip {
    /// The limits to show: Anthropic's own numbers for Claude when fetched (they include model
    /// caps), otherwise what Claude Code reports locally; then Codex's.
    @MainActor static func meters(from store: SessionStore) -> [Meter] {
        var result: [Meter] = []
        if let report = store.planLimits, !report.limits.isEmpty {
            result += report.limits.map { limit in
                let label: String
                if limit.title.hasPrefix("5-hour") { label = "5H" }
                else if limit.title == "Weekly, all models" { label = "WEEK" }
                else if limit.title.hasPrefix("Weekly, ") { label = String(limit.title.dropFirst("Weekly, ".count)).uppercased() }
                else { label = limit.title.uppercased() }
                return Meter(id: "claude-" + limit.id, label: label, title: "Claude " + limit.title.lowercasedFirst,
                             provider: .claude, percent: limit.percent, resetsAt: limit.resetsAt)
            }
        } else if let plan = store.planUsage {
            if let w = plan.fiveHour { result.append(Meter(id: "claude-5h", label: "5H", title: "Claude 5-hour limit", provider: .claude, percent: w.usedPercent, resetsAt: w.resetsAt)) }
            if let w = plan.sevenDay { result.append(Meter(id: "claude-7d", label: "WEEK", title: "Claude weekly limit", provider: .claude, percent: w.usedPercent, resetsAt: w.resetsAt)) }
        }
        if let plan = store.codexPlanUsage {
            if let w = plan.fiveHour { result.append(Meter(id: "codex-5h", label: "5H", title: "Codex 5-hour limit", provider: .codex, percent: w.usedPercent, resetsAt: w.resetsAt)) }
            if let w = plan.sevenDay { result.append(Meter(id: "codex-7d", label: "WEEK", title: "Codex weekly limit", provider: .codex, percent: w.usedPercent, resetsAt: w.resetsAt)) }
        }
        return result
    }

    /// Made-up limits for `--render-usage-strip`.
    static let demo: [Meter] = [
        Meter(id: "c5", label: "5H", title: "Claude 5-hour limit", provider: .claude, percent: 34, resetsAt: Date().addingTimeInterval(7_200)),
        Meter(id: "cw", label: "WEEK", title: "Claude weekly, all models", provider: .claude, percent: 62, resetsAt: Date().addingTimeInterval(259_200)),
        Meter(id: "cf", label: "FABLE", title: "Claude weekly, Fable", provider: .claude, percent: 88, resetsAt: Date().addingTimeInterval(259_200)),
        Meter(id: "x5", label: "5H", title: "Codex 5-hour limit", provider: .codex, percent: 12, resetsAt: Date().addingTimeInterval(9_000)),
        Meter(id: "xw", label: "WEEK", title: "Codex weekly limit", provider: .codex, percent: 41, resetsAt: Date().addingTimeInterval(400_000)),
    ]
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
