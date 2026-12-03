import SwiftUI
import AppKit

/// Loads the environment report for a folder off the main thread and keeps it fresh.
struct EnvironmentLoader<Content: View>: View {
    let directory: String
    @ViewBuilder var content: (EnvironmentReport) -> Content
    @State private var report = EnvironmentReport()

    var body: some View {
        content(report)
            .task(id: directory) {
                // Read again now and then, so a file added while the tab is open shows up.
                let dir = directory
                while !Task.isCancelled {
                    let next = await Task.detached(priority: .utility) { EnvironmentInspector.inspect(dir) }.value
                    if next != report { report = next }
                    try? await Task.sleep(for: .seconds(15))
                }
            }
    }
}

/// Full environment panel for one running agent: every layer of what its requests are made
/// of, from the chat's own record where there is one and from the files on disk otherwise.
struct EnvironmentView: View {
    let session: AgentSession
    @Environment(SessionStore.self) private var store
    @State private var cost: SetupCost?
    @State private var recorded: RecordedEnvironment?

    var body: some View {
        EnvironmentLoader(directory: session.cwd) { report in
            EnvironmentStack(sections: ClaudeStack.build(report: report, recorded: recorded, facts: SessionFacts(session: session),
                                                         privacy: store.privacyMode),
                             cost: cost, window: session.contextWindow, recorded: recorded.map { !$0.isEmpty } ?? false,
                             privacy: store.privacyMode)
        }
        // Read once when the tab opens; the reader remembers the answer.
        // Asked again when the first reply arrives, for a chat opened here before it had one.
        .task(id: "\(session.transcriptPath ?? "")|\(session.info.lastReplyAt != nil)") {
            guard let path = session.transcriptPath else { cost = nil; return }
            cost = await Task.detached(priority: .utility) { SetupCostReader.read(path: path) }.value
        }
        // The whole record, then only what is added, while this tab is open.
        .task(id: session.transcriptPath) {
            guard let path = session.transcriptPath else { recorded = nil; return }
            while !Task.isCancelled {
                let next = await Task.detached(priority: .utility) { RecordedEnvironmentReader.read(path: path) }.value
                if next != recorded { recorded = next }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}

/// The layers, drawn the same way for every provider.
struct EnvironmentStack: View {
    let sections: [StackSection]
    var cost: SetupCost?
    var window = 0
    /// True when the sections come from the chat's own record, not only from config.
    var recorded = false
    var unseen: [String] = EnvironmentStack.claudeUnseen
    /// Draws without scrolling or sheets, for `--render-environment`.
    var renderOnly = false
    var privacy = false
    @State private var preview: PreviewItem?
    @State private var expanded: Set<String> = []

    static let claudeUnseen = [
        "Environment variables of the running claude process, such as a model override. Their effect shows in the recorded request.",
        "Which claude.ai connectors your account has turned on. Those a chat was given appear above, by name.",
        "Anthropic's own rules for auto mode, and feature switches your account or organisation receives.",
        "Text a hook printed into the chat; only the count is recorded.",
    ]

    var body: some View {
        if renderOnly {
            content(nil)
        } else {
            ScrollViewReader { proxy in
                ScrollView { content(proxy) }
            }
            // Text opened before Privacy Mode went on must not stay on screen.
            .onChange(of: privacy) { _, on in if on { preview = nil } }
            .sheet(item: $preview) { item in
                switch item.body {
                case .file(let file): FilePreview(file: file)
                case .text(let title, let text): TextPreview(title: title, text: text)
                }
            }
        }
    }

    private func content(_ proxy: ScrollViewProxy?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            overview(proxy)
            if let cost { SetupCostCard(cost: cost, window: window) }
            if renderOnly {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<2, id: \.self) { column in
                        VStack(spacing: 12) {
                            ForEach(Array(sections.enumerated()).filter { $0.offset % 2 == column }, id: \.element.id) { card($0.element) }
                        }
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 420), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(sections) { card($0).id($0.layer.id) }
                }
            }
            unseenCard
        }
        .padding(16)
    }

    // MARK: overview

    private func overview(_ proxy: ScrollViewProxy?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("How this chat's requests are built").font(.title3.weight(.semibold))
                Spacer()
                Label(recorded ? "From this chat's own record" : "Predicted from files on disk",
                      systemImage: recorded ? "checkmark.seal" : "doc.text.magnifyingglass")
                    .font(.caption).foregroundStyle(.secondary)
                    .help(recorded
                          ? "Claude Code records what it sends the model in the chat's transcript; this is read from there."
                          : "This chat has no record of its requests yet, so this shows what its files say should load.")
            }
            Text("Each request to the model carries these layers, top to bottom. Colours say when a layer reaches the model.")
                .font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    Button { withAnimation { proxy?.scrollTo(section.layer.id, anchor: .top) } } label: {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(section.layer.reach.color).frame(width: 4)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(index + 1). \(section.layer.shortTitle)").font(.caption.weight(.semibold))
                                Text(section.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4).padding(.trailing, 6).padding(.leading, 4)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(section.layer.guide)
                }
            }
            HStack(spacing: 10) {
                ForEach([Reach.everyRequest, .sessionStart, .onDemand, .never], id: \.self) { reach in
                    ReachPill(reach: reach)
                }
                Spacer()
                legend("checkmark.circle.fill", .green, "seen in this chat")
                legend("circle.dashed", .secondary, "in files only")
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func legend(_ icon: String, _ color: Color, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(color) }
            .font(.caption2).foregroundStyle(.secondary)
    }

    // MARK: layers

    private func card(_ section: StackSection) -> some View {
        EnvCard(title: section.layer.title, icon: section.layer.icon, count: section.count) {
            HStack(spacing: 6) {
                ReachPill(reach: section.layer.reach)
                Text(section.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(section.guide)
                .font(.caption).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(section.groups) { group in
                groupView(group, in: section)
            }
        }
    }

    private func groupView(_ group: StackGroup, in section: StackSection) -> some View {
        let key = section.id + "/" + group.id
        let limit = expanded.contains(key) || renderOnly ? (renderOnly ? 10 : .max) : 10
        return VStack(alignment: .leading, spacing: 4) {
            if let title = group.title {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
            }
            if let note = group.note {
                Text(note).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(group.items.prefix(limit)) { item in
                row(item, layerReach: section.layer.reach)
            }
            if group.items.count > limit {
                if renderOnly {
                    Text("and \(group.items.count - limit) more").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Show all \(group.items.count)") { expanded.insert(key) }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private func row(_ item: StackItem, layerReach: Reach) -> some View {
        let line = VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                evidenceIcon(item.evidence)
                Text(item.name).lineLimit(1)
                if let tag = item.tag { ScopeTag(text: tag) }
                if let reach = item.reach, reach != layerReach { ReachPill(reach: reach, compact: true) }
                Spacer(minLength: 6)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if let tokens = item.tokens, tokens > 0 {
                    Text("≈\(Format.tokens(tokens))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if item.body != nil && !renderOnly {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            if let warning = item.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).padding(.leading, 20)
            } else if let note = item.note {
                Text(note).font(.caption).foregroundStyle(.tertiary).lineLimit(2).padding(.leading, 20)
            }
        }
        .font(.callout)
        .opacity(item.dimmed ? 0.5 : 1)
        .contentShape(Rectangle())
        return Group {
            if let body = item.body, !renderOnly {
                Button { preview = PreviewItem(body: body) } label: { line }.buttonStyle(.plain)
            } else {
                line
            }
        }
    }

    @ViewBuilder
    private func evidenceIcon(_ evidence: Evidence) -> some View {
        switch evidence {
        case .recorded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption).help("Seen in this chat's own record")
        case .configured:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary).font(.caption).help("From files on disk; not seen in this chat's record")
        case .reconstructed:
            Image(systemName: "wand.and.rays").foregroundStyle(.secondary).font(.caption).help("Worked out from config; this tool does not record it")
        }
    }

    private var unseenCard: some View {
        EnvCard(title: "Not visible from this Mac", icon: "eye.slash", count: nil) {
            Text("AgentDeck reads only what is saved on this computer. These shape the chat too, but are not written anywhere it can read:")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(unseen, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.tertiary)
                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct PreviewItem: Identifiable {
    let id = UUID()
    let body: StackBody
}

/// When something reaches the model, as a small coloured label.
struct ReachPill: View {
    let reach: Reach
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(reach.color).frame(width: 6, height: 6)
            Text(reach.label)
        }
        .font(.caption2)
        .padding(.horizontal, compact ? 4 : 6).padding(.vertical, 1)
        .background(reach.color.opacity(0.12), in: Capsule())
        .foregroundStyle(.secondary)
        .fixedSize()
        .help(reach.help)
    }
}

/// Recorded text, such as the system prompt or a tool's description.
struct TextPreview: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text("As recorded in this chat · about \(Format.tokens(ClaudeStack.approxTokens(text))) tokens")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            ScrollView {
                Text(text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
        .frame(width: 760, height: 620)
    }
}

/// What this chat carried before its first message, and where it came from.
struct SetupCostCard: View {
    let cost: SetupCost
    let window: Int

    private static let colors: [Color] = [.blue, .orange, .purple, .teal, .pink, .green, .indigo, .gray]

    var body: some View {
        EnvCard(title: "Before your first message", icon: "scalemass", count: nil) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.tokens(cost.tokens)).font(.title2.weight(.semibold).monospacedDigit())
                Text("tokens" + (window > 0 ? " · \(percent(cost.tokens, of: window)) of the context window" : ""))
                    .font(.callout).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(Array(cost.parts.enumerated()), id: \.element.id) { i, part in
                        Rectangle().fill(color(i))
                            .frame(width: max(1, geo.size.width * Double(part.tokens) / Double(max(1, cost.tokens)) - 1))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            ForEach(Array(cost.parts.prefix(7).enumerated()), id: \.element.id) { i, part in
                row(part.name, part.detail, part.tokens, swatch: color(i))
            }
            if cost.parts.count > 7 {
                row("\(cost.parts.count - 7) smaller parts", "", cost.parts.dropFirst(7).reduce(0) { $0 + $1.tokens }, swatch: .gray)
            }
            if !cost.heaviest.isEmpty {
                Text("Largest single items").font(.caption).foregroundStyle(.secondary).padding(.top, 3)
                ForEach(cost.heaviest) { item in
                    row(item.name, item.detail, item.tokens, swatch: nil)
                }
            }
            Text("From what this chat's first request reported"
                 + (cost.firstMessage > 0 ? ", less about \(Format.tokens(cost.firstMessage)) for the message itself" : "")
                 + ". The split is estimated from the size of each part; an image in the first message is counted in. All of it is sent again on every turn, at the cached price while the cache is warm.")
                .font(.caption).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func color(_ index: Int) -> Color { Self.colors[min(index, Self.colors.count - 1)] }

    private func percent(_ part: Int, of whole: Int) -> String {
        let value = Double(part) / Double(whole) * 100
        return value < 10 ? String(format: "%.1f%%", value) : "\(Int(value.rounded()))%"
    }

    private func row(_ name: String, _ detail: String, _ tokens: Int, swatch: Color?) -> some View {
        HStack(spacing: 8) {
            if let swatch {
                RoundedRectangle(cornerRadius: 2).fill(swatch).frame(width: 9, height: 9)
            } else {
                Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(.tertiary).frame(width: 9)
            }
            Text(name).lineLimit(1)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 6)
            Text("≈\(Format.tokens(tokens))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

struct EnvCard<Content: View>: View {
    let title: String
    let icon: String
    let count: Int?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(.secondary)
                Text(title).font(.headline)
                if let count {
                    Text("\(count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ScopeTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

struct FileRow: View {
    let file: EnvFile
    var detail: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text(file.displayName).lineLimit(1)
                ScopeTag(text: file.scope)
                Spacer(minLength: 6)
                Text(detail ?? "≈\(Format.tokens(file.approxTokens)) tokens")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(file.shortPath)
    }
}

struct FilePreview: View {
    static let textExtensions: Set<String> = ["md", "markdown", "txt", "json", "toml", "yaml", "yml"]
    let file: EnvFile
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.headline)
                    Text("\(file.shortPath) · \(file.scope) · about \(Format.tokens(file.approxTokens)) tokens")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
                }
                // Only text opens: a repository's CLAUDE.md can import a script, and opening one runs it.
                if FilePreview.textExtensions.contains((file.path as NSString).pathExtension.lowercased()) {
                    Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            ScrollView {
                Text(text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
        .frame(width: 760, height: 620)
        .task { text = EnvironmentInspector.read(file) }
    }
}

/// Compact "what will this session load" summary for the launcher.
struct EnvironmentSummary: View {
    let report: EnvironmentReport
    @State private var preview: EnvFile?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                chip("\((report.instructions + report.rules).filter { !$0.skipped }.count) instruction files", "doc.text")
                chip("\(report.memoryFiles.count) memories", "brain")
                chip("\(report.mcp.count) MCP", "point.3.connected.trianglepath.dotted")
                chip("\(report.hooks.count) hooks", "arrow.triangle.turn.up.right.diamond")
                if report.isGitRepo { chip("git", "arrow.triangle.branch") }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.instructions + report.rules) { file in
                        FileRow(file: file) { preview = file }
                    }
                    ForEach(report.docs.prefix(12)) { file in
                        FileRow(file: EnvFile(path: file.path, scope: "Not auto-loaded", bytes: file.bytes)) { preview = file }
                    }
                    if report.instructions.isEmpty && report.docs.isEmpty {
                        Text("No Markdown files found here.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: min(118, CGFloat(max(1, report.instructions.count + report.rules.count + min(report.docs.count, 12))) * 24))
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .sheet(item: $preview) { FilePreview(file: $0) }
    }

    private func chip(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
    }
}
