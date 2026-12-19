import SwiftUI
import AppKit

/// Opens new Claude or LM Studio sessions: pick a project folder, see what it will load,
/// then launch one agent per task (or a blank session).
struct LaunchSheet: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// The providers AgentDeck can start. Codex is opened from its own app.
    private enum Target: CaseIterable {
        case claude, lmStudio
        var provider: AgentProvider {
            switch self {
            case .claude: .claude
            case .lmStudio: .lmStudio
            }
        }
    }

    @State private var target = Target.claude
    @State private var tasks: [String] = [""]
    @State private var directory = UserDefaults.standard.string(forKey: "lastLaunchDirectory") ?? NSHomeDirectory()
    @State private var model = ""
    @State private var effort = ""
    @State private var permissionMode = ""
    @State private var namePrefix = ""
    @State private var continueLast = false
    @State private var trustFolder = UserDefaults.standard.object(forKey: "launchTrustFolder") as? Bool ?? false
    @State private var projects: [String] = []
    @State private var dropError: String?
    @State private var taskListHeight: CGFloat = 32
    @State private var localModel = ""
    /// Read live: the list arrives a moment after the sheet opens.
    private var localModels: [String] { store.lmStudioModels }

    /// `firstTask` and `directory` set the first task and the folder, for `--render-launch`.
    init(firstTask: String = "", directory: String? = nil) {
        _tasks = State(initialValue: [firstTask])
        if let directory { _directory = State(initialValue: directory) }
    }

    private var filledTasks: [String] {
        tasks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var directoryExists: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory, isDirectory: &isDir) && isDir.boolValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("New Session").font(.title2.weight(.semibold))
                Spacer()
                if store.lmStudio.installed || target == .lmStudio {
                    Picker("Provider", selection: $target) {
                        ForEach(Target.allCases, id: \.self) { Text($0.provider.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }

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
                if !directoryExists {
                    Label("That folder does not exist.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                } else if target.provider.hasEnvironment {
                    EnvironmentLoader(directory: directory) { EnvironmentSummary(report: $0) }
                }
            }

            if target == .lmStudio, !store.lmStudio.serverRunning {
                serverNote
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
                                MessageEditor(text: Binding(
                                    get: { i < tasks.count ? tasks[i] : "" },
                                    set: { if i < tasks.count { tasks[i] = $0 } }),
                                              placeholder: "What should this agent do? Drop files or images here.",
                                              maxLines: 14, onSubmit: launchFromKeyboard)
                                    .dictation(key: "launch-\(i)", text: Binding(
                                        get: { i < tasks.count ? tasks[i] : "" },
                                        set: { if i < tasks.count { tasks[i] = $0 } }))
                                    .padding(8)
                                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                                    .onDrop(of: DropSupport.types, isTargeted: nil) { providers in
                                        DropSupport.paths(from: providers) { paths in
                                            let (safe, refused) = DropSupport.typable(paths)
                                            dropError = refused > 0 ? DropSupport.refusedMessage(refused) : nil
                                            guard i < tasks.count, !safe.isEmpty else { return }
                                            let add = safe.map(DropSupport.escaped).joined(separator: " ")
                                            tasks[i] += (tasks[i].isEmpty || tasks[i].hasSuffix(" ") ? "" : " ") + add + " "
                                        }
                                        return true
                                    }
                                Button {
                                    VoiceInput.shared.stop()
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
                    .background(GeometryReader { list in
                        Color.clear.preference(key: TaskListHeight.self, value: list.size.height)
                    })
                }
                .onPreferenceChange(TaskListHeight.self) { taskListHeight = $0 }
                // As tall as the tasks, until the list would crowd the rest of the sheet off screen.
                .frame(height: min(max(taskListHeight, 32), 330))
                if let dropError {
                    Label(dropError, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    tasks.append("")
                } label: {
                    Label("Add another agent", systemImage: "plus.circle")
                }
                .buttonStyle(.link)
            }

            switch target {
            case .claude: claudeOptions
            case .lmStudio: lmStudioOptions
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
        .frame(width: 720)
        .task {
            var seen = Set<String>()
            projects = (store.sessions.map(\.cwd) + EnvironmentInspector.knownProjects()).filter { seen.insert($0).inserted }
            store.refreshLMStudio(force: true)
        }
    }

    private var claudeOptions: some View {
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
                    .help("Off by default. Claude Code asks this for new folders, and every time for your home folder. With this on, AgentDeck picks Yes for the folder chosen here, and when you resume a chat from history in your home folder. Other resumed chats are never answered for you.")
            }
        }
    }

    private var lmStudioOptions: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Model")
                Picker("", selection: $localModel) {
                    Text("Default").tag("")
                    ForEach(localModels, id: \.self) { Text(localModelLabel($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            GridRow {
                Text("")
                Text(localModels.isEmpty
                     ? "No LM Studio models are set up in opencode's config, so a session cannot be started on LM Studio from here."
                     : "Default is the first LM Studio model in opencode's config. LM Studio loads a model on its first use.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The server can be started later: opencode opens without it, but cannot reply until it is up.
    private var serverNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(store.lmStudio.installed
                 ? "LM Studio's server is off. opencode can open now; it needs the server to reply."
                 : "LM Studio does not seem to be installed.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if store.lmStudioBusy { ProgressView().controlSize(.small) }
            if store.lmStudio.installed {
                Button("Start LM Studio") { store.startLMStudio() }
                    .disabled(store.lmStudioBusy)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The short name, or the full id when two configured models would read the same.
    private func localModelLabel(_ id: String) -> String {
        let name = Format.modelName(id)
        return localModels.filter { Format.modelName($0) == name }.count > 1 ? id : name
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

    private func launchFromKeyboard() {
        if directoryExists { launch() }
    }

    private func launch() {
        VoiceInput.shared.stop()
        UserDefaults.standard.set(directory, forKey: "lastLaunchDirectory")
        let list = filledTasks.isEmpty ? [""] : filledTasks
        switch target {
        case .claude:
            UserDefaults.standard.set(trustFolder, forKey: "launchTrustFolder")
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
        case .lmStudio:
            store.launchLMStudio(tasks: list, directory: directory, model: localModel.isEmpty ? nil : localModel)
        }
        dismiss()
    }
}

/// How tall the list of tasks is, so the sheet can grow with a long task.
private struct TaskListHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
