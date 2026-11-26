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
                let dir = directory
                report = await Task.detached(priority: .utility) { EnvironmentInspector.inspect(dir) }.value
            }
    }
}

/// Full environment panel for one running agent.
struct EnvironmentView: View {
    let session: AgentSession
    @State private var preview: EnvFile?

    var body: some View {
        EnvironmentLoader(directory: session.cwd) { report in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 12, alignment: .top)], spacing: 12) {
                    runtime(report)
                    fileSection("Instructions", "doc.text", report.instructions + report.rules,
                                note: "Loaded into every turn · about \(Format.tokens(report.instructionTokens)) tokens",
                                empty: "No CLAUDE.md or AGENTS.md applies to this folder.")
                    memory(report)
                    mcp(report)
                    fileSection("Agents", "person.2", report.agents, note: "Custom subagent definitions",
                                empty: "No custom agents.")
                    fileSection("Skills and commands", "wand.and.stars", report.skills + report.commands,
                                note: "Plugin skills are not listed", empty: "No local skills or commands.")
                    hooks(report)
                    settings(report)
                    fileSection("Other Markdown in this folder", "doc.plaintext", report.docs,
                                note: "Not loaded automatically", empty: "No other .md files at the top level.")
                }
                .padding(16)
            }
        }
        .sheet(item: $preview) { FilePreview(file: $0) }
    }

    private func runtime(_ report: EnvironmentReport) -> some View {
        EnvCard(title: "Model and harness", icon: "cpu", count: nil) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                factRow("Model", "\(Format.modelName(session.info.model))  ·  \(session.info.model ?? "not seen yet")")
                factRow("Effort", session.info.effort ?? "—")
                factRow("Context", "\(Format.tokens(session.info.contextTokens)) of ~\(Format.tokens(session.contextWindow)) (\(session.contextPercent))")
                factRow("Harness", "Claude Code \(session.version) · \(session.kind.isEmpty ? "session" : session.kind)")
                factRow("Permissions", session.info.permissionMode ?? "—")
                factRow("Terminal", "\(session.tty?.replacingOccurrences(of: "/dev/", with: "") ?? "none") · pid \(String(session.pid))")
                factRow("Folder", session.shortCwd + (report.isGitRepo ? "  ·  git" : "") + (session.info.gitBranch.map { $0 == "HEAD" ? "" : " (\($0))" } ?? ""))
                factRow("Defaults", "model \(report.defaultModel ?? "—") · effort \(report.defaultEffort ?? "—")")
                factRow("Session", session.sessionId)
            }
        }
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
        .font(.callout)
    }

    private func fileSection(_ title: String, _ icon: String, _ files: [EnvFile], note: String, empty: String) -> some View {
        EnvCard(title: title, icon: icon, count: files.count) {
            if files.isEmpty {
                Text(empty).font(.callout).foregroundStyle(.secondary)
            } else {
                Text(note).font(.caption).foregroundStyle(.secondary)
                ForEach(files.prefix(14)) { file in
                    FileRow(file: file) { preview = file }
                }
                if files.count > 14 {
                    Text("and \(files.count - 14) more").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func memory(_ report: EnvironmentReport) -> some View {
        EnvCard(title: "Project memory", icon: "brain", count: report.memoryFiles.count) {
            if let index = report.memoryIndex {
                Text("Index loads every session · about \(Format.tokens(index.approxTokens)) tokens; the \(report.memoryFiles.count) notes load on demand")
                    .font(.caption).foregroundStyle(.secondary)
                FileRow(file: index) { preview = index }
                ForEach(report.memoryFiles.prefix(8)) { file in
                    FileRow(file: file) { preview = file }
                }
                if report.memoryFiles.count > 8 {
                    Button("Show all \(report.memoryFiles.count) in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: index.path)])
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            } else {
                Text("No saved memory for this folder yet.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func mcp(_ report: EnvironmentReport) -> some View {
        EnvCard(title: "MCP servers", icon: "point.3.connected.trianglepath.dotted", count: report.mcp.count) {
            if report.mcp.isEmpty {
                Text("None configured in files.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.mcp) { server in
                HStack(spacing: 8) {
                    Text(server.name).fontWeight(.medium)
                    Text(server.transport).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(server.target).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    ScopeTag(text: server.scope)
                }
                .font(.callout)
            }
            Text("Connectors from your claude.ai account and servers bundled with plugins are added at runtime and are not in these files.")
                .font(.caption).foregroundStyle(.tertiary)
            if !report.plugins.isEmpty {
                Text("Plugins on: " + report.plugins.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func hooks(_ report: EnvironmentReport) -> some View {
        EnvCard(title: "Hooks", icon: "arrow.triangle.turn.up.right.diamond", count: report.hooks.count) {
            if report.hooks.isEmpty {
                Text("No hooks configured.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.hooks) { hook in
                HStack(spacing: 8) {
                    Text(hook.event + (hook.matcher.isEmpty ? "" : " · \(hook.matcher)")).fontWeight(.medium)
                    Spacer()
                    Text(hook.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
                .font(.callout)
            }
        }
    }

    private func settings(_ report: EnvironmentReport) -> some View {
        EnvCard(title: "Settings and permission rules", icon: "lock.shield", count: report.settings.count) {
            if report.settings.isEmpty {
                Text("No settings files.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.settings) { rules in
                FileRow(file: rules.file,
                        detail: "\(rules.allow) allow · \(rules.deny) deny · \(rules.ask) ask") { preview = rules.file }
            }
        }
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
                Text(file.name == "SKILL.md" ? ((file.path as NSString).deletingLastPathComponent as NSString).lastPathComponent : file.name)
                    .lineLimit(1)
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
                Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) }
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
                chip("\(report.instructions.count + report.rules.count) instruction files", "doc.text")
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
