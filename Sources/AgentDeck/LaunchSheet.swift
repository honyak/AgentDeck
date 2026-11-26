import SwiftUI
import AppKit

/// Opens new Claude sessions: pick a project folder, see what it will load, then
/// launch one agent per task (or a blank session).
struct LaunchSheet: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var tasks: [String] = [""]
    @State private var directory = UserDefaults.standard.string(forKey: "lastLaunchDirectory") ?? NSHomeDirectory()
    @State private var model = ""
    @State private var effort = ""
    @State private var permissionMode = ""
    @State private var namePrefix = ""
    @State private var continueLast = false
    @State private var trustFolder = UserDefaults.standard.object(forKey: "launchTrustFolder") as? Bool ?? true
    @State private var projects: [String] = []

    private var filledTasks: [String] {
        tasks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var directoryExists: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory, isDirectory: &isDir) && isDir.boolValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Claude Session").font(.title2.weight(.semibold))

            // Project
            VStack(alignment: .leading, spacing: 6) {
                Text("Project folder").font(.subheadline.weight(.semibold))
                HStack {
                    Menu {
                        Section("Projects") {
                            ForEach(projects, id: \.self) { dir in
                                Button(Format.abbreviatePath(dir)) { directory = dir }
                            }
                        }
                        Divider()
                        Button("Choose Folder…", action: chooseDirectory)
                    } label: {
                        Label(Format.abbreviatePath(directory), systemImage: "folder")
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Button("Choose…", action: chooseDirectory)
                }
                if directoryExists {
                    EnvironmentLoader(directory: directory) { EnvironmentSummary(report: $0) }
                } else {
                    Label("That folder does not exist.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
            }

            // Tasks
            VStack(alignment: .leading, spacing: 6) {
                Text("Tasks").font(.subheadline.weight(.semibold))
                Text("One agent per task, each in its own iTerm tab. Leave empty for a blank session.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(tasks.indices, id: \.self) { i in
                            HStack(alignment: .top, spacing: 6) {
                                TextField("What should this agent do? Drop files or images here.", text: $tasks[i], axis: .vertical)
                                    .textFieldStyle(.plain)
                                    .lineLimit(1...5)
                                    .padding(8)
                                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                                    .onDrop(of: DropSupport.types, isTargeted: nil) { providers in
                                        DropSupport.paths(from: providers) { paths in
                                            guard i < tasks.count, !paths.isEmpty else { return }
                                            let add = paths.map(DropSupport.escaped).joined(separator: " ")
                                            tasks[i] += (tasks[i].isEmpty || tasks[i].hasSuffix(" ") ? "" : " ") + add + " "
                                        }
                                        return true
                                    }
                                Button {
                                    tasks.remove(at: i)
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 8)
                                .disabled(tasks.count == 1)
                            }
                        }
                    }
                }
                .frame(minHeight: 36, maxHeight: 170)
                .fixedSize(horizontal: false, vertical: tasks.count < 4)
                Button {
                    tasks.append("")
                } label: {
                    Label("Add another agent", systemImage: "plus.circle")
                }
                .buttonStyle(.link)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Model")
                    Picker("", selection: $model) {
                        Text("Default").tag("")
                        ForEach(Choices.models, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                GridRow {
                    Text("Effort")
                    Picker("", selection: $effort) {
                        Text("Default").tag("")
                        ForEach(Choices.efforts, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                GridRow {
                    Text("Permissions")
                    Picker("", selection: $permissionMode) {
                        Text("Default").tag("")
                        ForEach(Choices.permissionModes, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                GridRow {
                    Text("Name")
                    TextField("Optional, e.g. refactor", text: $namePrefix)
                }
                GridRow {
                    Text("")
                    Toggle("Continue the most recent conversation in this folder", isOn: $continueLast)
                        .disabled(max(filledTasks.count, 1) > 1)
                }
                GridRow {
                    Text("")
                    Toggle("Answer Claude's \"trust this folder\" prompt with Yes", isOn: $trustFolder)
                        .help("Claude Code asks this for new folders, and every time for your home folder. With this on, AgentDeck picks Yes so the session starts without waiting for you.")
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(launchLabel, action: launch)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!directoryExists)
            }
        }
        .padding(20)
        .frame(width: 640)
        .task {
            var seen = Set<String>()
            projects = (store.sessions.map(\.cwd) + EnvironmentInspector.knownProjects()).filter { seen.insert($0).inserted }
        }
    }

    private var launchLabel: String {
        let n = max(filledTasks.count, 1)
        return n == 1 ? "Open Session" : "Launch \(n) Agents"
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: directory)
        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
    }

    private func launch() {
        UserDefaults.standard.set(directory, forKey: "lastLaunchDirectory")
        UserDefaults.standard.set(trustFolder, forKey: "launchTrustFolder")
        let list = filledTasks.isEmpty ? [""] : filledTasks
        store.launch(
            tasks: list,
            directory: directory,
            model: model.isEmpty ? nil : model,
            effort: effort.isEmpty ? nil : effort,
            permissionMode: permissionMode.isEmpty ? nil : permissionMode,
            namePrefix: namePrefix.trimmingCharacters(in: .whitespaces),
            continueLast: continueLast && list.count == 1,
            trustFolder: trustFolder
        )
        dismiss()
    }
}
