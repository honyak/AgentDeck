import SwiftUI
import Charts

/// Holds the usage history for the Usage tab. Nothing here runs until the tab is opened;
/// after the first full read, a refresh reads only what was added to the transcripts since.
@Observable
final class UsageHistoryModel {
    static let shared = UsageHistoryModel()

    var report = UsageReport()
    var days = 30 { didSet { if days != oldValue { rebuild() } } }
    var reading = false
    var progress = ""
    var transcripts = 0
    var updated: Date?

    @ObservationIgnored private var store: HistoryStoreFile?
    @ObservationIgnored private let queue = DispatchQueue(label: "agentdeck.usage-history", qos: .utility)

    func refresh() {
        guard !reading else { return }
        reading = true
        progress = "Reading transcripts…"
        let days = days
        queue.async { [self] in
            var store = self.store ?? UsageHistory.load()
            var lastShown = Date.distantPast
            let changed = UsageHistory.refresh(&store, paths: UsageHistory.transcripts()) { done, total in
                guard Date().timeIntervalSince(lastShown) > 0.25 else { return }
                lastShown = Date()
                DispatchQueue.main.async { self.progress = "Reading \(done) of \(total) transcripts…" }
            }
            if changed { UsageHistory.save(store) }
            let report = UsageHistory.report(store, days: days)
            DispatchQueue.main.async {
                self.store = store
                self.transcripts = store.files.count
                // The range may have been changed while this was reading.
                self.report = self.days == days ? report : UsageHistory.report(store, days: self.days)
                self.updated = Date()
                self.reading = false
            }
        }
    }

    private func rebuild() {
        guard let store else { return }
        report = UsageHistory.report(store, days: days)
    }
}

/// Where the tokens went: by day, folder and model, and what in the figures is worth changing.
struct UsageHistoryView: View {
    @Environment(SessionStore.self) private var store

    var body: some View { UsageHistoryPage(privacy: store.privacyMode) }
}

struct UsageHistoryPage: View {
    /// Folder names are private: in Privacy Mode they are numbered instead.
    var privacy = false
    @State private var model = UsageHistoryModel.shared
    @State private var metric = Metric.output
    /// Set when drawing to an image from a prepared report: nothing is read.
    var renderOnly = false

    enum Metric: String, CaseIterable, Identifiable {
        case output = "Output"
        case fresh = "New input"
        case cacheRead = "Cache read"
        var id: String { rawValue }
        func value(_ counts: HistoryCounts) -> Int {
            switch self {
            case .output: return counts.output
            case .fresh: return counts.fresh
            case .cacheRead: return counts.cacheRead
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        let report = model.report
        Group {
            // A scroll view draws nothing in an offscreen render.
            if renderOnly { content(report).frame(maxHeight: .infinity, alignment: .top) } else { ScrollView { content(report) } }
        }
        .navigationTitle("Usage")
        .onAppear { if !renderOnly { model.refresh() } }
    }

    @ViewBuilder
    private func content(_ report: UsageReport) -> some View {
        @Bindable var model = model
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text("Usage").font(.title2.weight(.semibold))
                    Picker("Range", selection: $model.days) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 230)
                    Spacer()
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    Button("Refresh") { model.refresh() }.disabled(model.reading)
                }
                if model.updated == nil {
                    ContentUnavailableView("Reading your saved chats", systemImage: "chart.bar.doc.horizontal",
                                           description: Text("The first read takes a few seconds. After that only new activity is read."))
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else if report.total.isEmpty {
                    ContentUnavailableView("No Claude Code activity in this range", systemImage: "chart.bar.doc.horizontal")
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    tiles(report)
                    chart(report)
                    HStack(alignment: .top, spacing: 12) {
                        breakdown("By folder", rows: folders(report), total: report.total)
                        VStack(spacing: 12) {
                            breakdown("By model", rows: report.models.map { UsageRow(name: Format.modelName($0.name), counts: $0.counts) },
                                      total: report.total)
                            breakdown("Main chats and subagents",
                                      rows: [UsageRow(name: "Main chats", counts: report.main), UsageRow(name: "Subagents", counts: report.subagents)],
                                      total: report.total)
                        }
                    }
                    findings(report)
                    Text((report.historyStarts.map { $0 > report.firstDay ? "The oldest saved chat is from \($0); nothing earlier is on record. " : "" } ?? "")
                         + "Counted from Claude Code's saved transcripts on this Mac, including chats that are no longer running. Claude Code deletes old transcripts, and one deleted before this tab first read it is not counted. Codex and LM Studio are not included. Plan limits weigh models and token kinds differently and that weighting is not published, so these are token counts, not shares of a limit.")
                        .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
    }

    private var status: String {
        if model.reading { return model.progress }
        guard let updated = model.updated else { return "" }
        return "\(model.transcripts) transcripts · read \(updated.formatted(date: .omitted, time: .shortened))"
    }

    private func tiles(_ report: UsageReport) -> some View {
        HStack(spacing: 12) {
            StatTile(title: "Output", value: Format.tokens(report.total.output), caption: "tokens written by agents")
            StatTile(title: "New input", value: Format.tokens(report.total.fresh), caption: "sent or written to the cache")
            StatTile(title: "Cache read", value: Format.tokens(report.total.cacheRead), caption: "context read again each turn")
            StatTile(title: "Replies", value: report.total.replies.formatted(), caption: "\(report.chats) chats")
        }
    }

    private func chart(_ report: UsageReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Per day").font(.headline)
                Spacer()
                Picker("Measure", selection: $metric) {
                    ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 280)
            }
            // One colour per family: Fable 5.1 and 5.2 are both Fable here. The table below splits them.
            let families = Array(Set(report.models.map { Self.family($0.name) })).sorted()
            Chart {
                ForEach(report.days) { day in
                    ForEach(day.models.sorted { $0.key < $1.key }, id: \.key) { name, counts in
                        // Real dates, so a week with nothing in it shows as a gap.
                        BarMark(x: .value("Day", Self.date(day.day), unit: .day), y: .value(metric.rawValue, metric.value(counts)))
                            .foregroundStyle(by: .value("Model", Self.family(name)))
                    }
                }
            }
            .chartForegroundStyleScale(domain: families, range: families.map { Format.modelColor($0) })
            .chartYAxis { AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let n = value.as(Int.self) { Text(Format.tokens(n)) } }
            } }
            .chartXScale(domain: Self.date(report.firstDay)...Self.date(report.lastDay).addingTimeInterval(86_400))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 8)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            } }
            .frame(height: 190)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Noon on a "2026-11-26" day, local time.
    static func date(_ day: String) -> Date {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return Date() }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) ?? Date()
    }

    static func family(_ model: String) -> String {
        String(Format.modelName(model).split(separator: " ").first ?? "Other")
    }

    private func folders(_ report: UsageReport) -> [UsageRow] {
        report.projects.prefix(10).enumerated().map { index, row in
            UsageRow(name: privacy ? "~/project-\(index + 1)" : Format.abbreviatePath(row.name), counts: row.counts)
        }
    }

    private func breakdown(_ title: String, rows: [UsageRow], total: HistoryCounts) -> some View {
        let whole = Double(max(1, UsageHistory.weight(total)))
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Output").gridColumnAlignment(.trailing)
                    Text("New input").gridColumnAlignment(.trailing)
                    Text("Cache read").gridColumnAlignment(.trailing)
                    Text("").gridColumnAlignment(.trailing)
                }
                .font(.caption2).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Text(Format.tokens(row.counts.output))
                        Text(Format.tokens(row.counts.fresh))
                        Text(Format.tokens(row.counts.cacheRead)).foregroundStyle(.secondary)
                        Text("\(Int((Double(UsageHistory.weight(row.counts)) / whole * 100).rounded()))%")
                            .foregroundStyle(.secondary)
                            .help("Share of output and new input")
                    }
                    .font(.callout.monospacedDigit())
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func findings(_ report: UsageReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Worth a look").font(.headline)
            if report.findings.isEmpty {
                Text("Nothing stands out in this range.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.findings) { finding in
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.title).font(.callout.weight(.semibold))
                    Text(finding.detail + (privacy || finding.names.isEmpty ? "" : " " + finding.names))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
