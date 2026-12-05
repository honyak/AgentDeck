import SwiftUI
import AppKit

@main
enum Main {
    static func main() {
        // `AgentDeck --version` says which build this is.
        if CommandLine.arguments.contains("--version") {
            print(BuildInfo.full)
            return
        }
        // Local-only diagnostics never start the UI or contact a usage endpoint.
        if CommandLine.arguments.contains("--check-sessions") {
            let sessions = SessionScanner().scan().filter(\.isLiveTerminal) + CodexSessionScanner().scan() + OpenCodeSessionScanner().scan()
            for provider in AgentProvider.allCases {
                let group = sessions.filter { $0.provider == provider }
                print("\(provider.title): \(group.count) chats, \(group.filter { $0.state == .working }.count) working, \(group.filter { !$0.info.feed.isEmpty }.count) with activity")
            }
            return
        }
        // `AgentDeck --dump` prints what the scanner sees and exits. Used to check the data layer.
        if CommandLine.arguments.contains("--dump") {
            for s in SessionScanner().scan().filter(\.isLiveTerminal) + CodexSessionScanner().scan() + OpenCodeSessionScanner().scan() {
                print("""
                [\(s.provider.title)] \(s.displayTitle)  [\(s.state.label)]  RC \(s.remoteControlOn ? "on" : "off")
                  pid \(s.pid) · \(s.tty ?? "no tty") · \(s.shortCwd) · v\(s.version)
                  model \(Format.modelName(s.info.model)) · effort \(s.info.effort ?? "—") · mode \(s.info.permissionMode ?? "—") · context \(Format.tokens(s.info.contextTokens))
                  tokens out \(Format.tokens(s.usage.combined.output)) · in \(Format.tokens(s.usage.combined.input)) · cache read \(Format.tokens(s.usage.combined.cacheRead)) · cache write \(Format.tokens(s.usage.combined.cacheWrite)) · \(s.usage.combined.messages) replies · out last hour \(Format.tokens(s.usage.outputLastHour)) · subagent total \(Format.tokens(s.usage.subagents.total))
                  tools \(s.usage.tools.prefix(4).map { "\($0.name) \($0.count)" }.joined(separator: ", "))
                  subagents \(s.runningSubagents) running / \(s.subagents.count) listed · feed \(s.info.feed.count) items
                  now: \(String((s.info.currentActivity ?? "—").prefix(110)))
                  before first message: \(s.transcriptPath.flatMap { SetupCostReader.read(path: $0) }.map { c in "\(Format.tokens(c.tokens)) = " + c.parts.map { "\($0.name) \(Format.tokens($0.tokens))" }.joined(separator: ", ") + " | heaviest: " + c.heaviest.map { "\($0.name) \(Format.tokens($0.tokens))" }.joined(separator: ", ") } ?? "not available")
                  recorded: \(s.provider == .claude ? s.transcriptPath.map { p in let e = RecordedEnvironmentReader.read(path: p); return "\(e.requests) requests · v\(e.harnessVersion ?? "?") · \(e.tools.count) tools sent, \(e.deferredNames.count) held back · \(e.instructionFiles.count) instruction files · \(e.skillNames.count) skills (\(e.invokedSkills.count) used) · \(e.agentTypes.count) agent types · MCP servers \(Set((e.tools.map(\.name) + e.deferredNames).compactMap(RecordedEnvironment.server(of:))).sorted().joined(separator: ", "))" + (e.failedMcpServers.isEmpty ? "" : " · failed: " + e.failedMcpServers.joined(separator: ", ")) + " · \(e.compactions) compactions" } ?? "no transcript" : "n/a")
                  open question: \(s.info.question.map { "\($0.items.count) part(s), \($0.items.first?.options.count ?? 0) options, answerable here: \($0.answerableHere)" } ?? "none")

                """)
            }
            return
        }
        // `AgentDeck --usage-report [--days 30] [--store path]` reads the saved transcripts into the history
        // store and prints the report the Usage tab shows.
        if CommandLine.arguments.contains("--usage-report") {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            let path = value("--store") ?? UsageHistory.storePath
            let started = Date()
            var store = UsageHistory.load(path: path)
            if UsageHistory.refresh(&store, paths: UsageHistory.transcripts()) { UsageHistory.save(store, path: path) }
            let report = UsageHistory.report(store, days: value("--days").flatMap { Int($0) } ?? 30)
            func line(_ name: String, _ c: HistoryCounts) -> String {
                "  \(name.padding(toLength: 44, withPad: " ", startingAt: 0)) out \(Format.tokens(c.output))  new in \(Format.tokens(c.fresh))  cache read \(Format.tokens(c.cacheRead))  replies \(c.replies)"
            }
            // With `--render out.png`, also draw the Usage tab from this report.
            if let out = value("--render") {
                MainActor.assumeIsolated {
                    let model = UsageHistoryModel.shared
                    model.report = report; model.transcripts = store.files.count; model.updated = Date()
                    let view = UsageHistoryPage(privacy: args.contains("--privacy"), renderOnly: true)
                        .frame(width: 1000, height: 1250).background(Color(nsColor: .windowBackgroundColor))
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    if let tiff = renderer.nsImage?.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: out))
                    }
                }
            }
            print("read \(store.files.count) transcripts in \(String(format: "%.1f", Date().timeIntervalSince(started)))s · \(report.chats) chats in range")
            print(line("Total", report.total)); print(line("Main chats", report.main)); print(line("Subagents", report.subagents))
            print("By model"); report.models.forEach { print(line(Format.modelName($0.name), $0.counts)) }
            let hidden = args.contains("--privacy")
            print("By folder"); report.projects.prefix(12).enumerated().forEach {
                print(line(hidden ? "~/project-\($0.offset + 1)" : Format.abbreviatePath($0.element.name), $0.element.counts))
            }
            print("By day"); report.days.suffix(14).forEach { print(line($0.day, $0.total)) }
            print("Findings"); report.findings.forEach { print("  • \($0.title)\n      \($0.detail)\(hidden || $0.names.isEmpty ? "" : " " + $0.names)") }
            return
        }
        #if DEBUG
        // `AgentDeck --send /dev/ttysNNN "text"` exercises the same iTerm path the buttons use.
        // Debug builds only: in a release build any local process could type into a terminal with
        // AgentDeck's iTerm permission.
        if let i = CommandLine.arguments.firstIndex(of: "--send"), CommandLine.arguments.count > i + 2 {
            do {
                try TerminalControl.send(tty: CommandLine.arguments[i + 1], text: CommandLine.arguments[i + 2])
                print("sent")
            } catch {
                print("failed: \(error.localizedDescription)")
            }
            return
        }
        #endif
        // `AgentDeck --write-usage-script` writes ~/.agentdeck/statusline.sh without touching
        // Claude's settings, so the script can be tested on its own.
        if CommandLine.arguments.contains("--write-usage-script") {
            do {
                try UsageHook.writeScript()
                print("wrote \(UsageHook.scriptPath) · settings: \(UsageHook.state)")
            } catch {
                print("failed: \(error.localizedDescription)")
            }
            return
        }
        // `AgentDeck --parse-usage < response.json` checks the usage parser against a saved response.
        if CommandLine.arguments.contains("--parse-usage") {
            do {
                let report = try PlanLimitsFetcher.parse(FileHandle.standardInput.readDataToEndOfFile())
                for l in report.limits {
                    print("\(l.title): \(Int(l.percent))% · resets \(l.resetsAt.map { $0.formatted() } ?? "unknown")")
                }
                print(report.breakdown.map { "\($0.name) \(Int($0.percentOfLimit))%" }.joined(separator: " · "))
            } catch {
                print("failed: \(error.localizedDescription)")
            }
            return
        }
        #if DEBUG
        // `AgentDeck --launch-test <folder>` opens a blank session through the launcher's own path.
        // Debug builds only, for the same reason as `--send`.
        if let i = CommandLine.arguments.firstIndex(of: "--launch-test"), CommandLine.arguments.count > i + 1 {
            do {
                let tty = try TerminalControl.launch(directory: CommandLine.arguments[i + 1], prompt: "", model: nil, effort: nil,
                                                     permissionMode: nil, name: "agentdeck-launch-test")
                print("launched on \(tty)")
                for attempt in 1...15 {
                    Thread.sleep(forTimeInterval: 1)
                    if try TerminalControl.answerTrustPrompt(tty: tty) {
                        print("trust prompt answered after \(attempt)s")
                        break
                    }
                }
            } catch {
                print("failed: \(error.localizedDescription)")
            }
            return
        }
        #endif
        // `AgentDeck --render-chat out.png [--palette harbor] [--size 440x900]` draws the Deck's conversation
        // for a made-up session, to check how replies are formatted.
        // `AgentDeck --render-environment out.png [--demo | --session <id prefix>] [--privacy] [--dark] [--size 1100x2400]`
        // draws a chat's Environment tab. The demo is made up; `--session` reads a live Claude chat on this Mac.
        if let i = CommandLine.arguments.firstIndex(of: "--render-environment"), CommandLine.arguments.count > i + 1 {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            let dims = (value("--size") ?? "1100x2600").split(separator: "x").compactMap { Double($0) }
            let privacy = args.contains("--privacy")
            var report = EnvironmentDemo.report
            var recorded: RecordedEnvironment? = EnvironmentDemo.recorded
            var facts = EnvironmentDemo.facts
            var cost: SetupCost?
            if let prefix = value("--session") {
                let live = SessionScanner().scan().filter(\.isLiveTerminal)
                guard var session = live.first(where: { $0.sessionId.hasPrefix(prefix) }) ?? (prefix == "latest" ? live.first : nil) else {
                    print("no live Claude chat matches \(prefix)"); return
                }
                if privacy { session = SessionStore.masked(session, number: 1) }
                report = EnvironmentInspector.inspect(session.cwd)
                recorded = session.transcriptPath.map { RecordedEnvironmentReader.read(path: $0) }
                cost = session.transcriptPath.flatMap { SetupCostReader.read(path: $0) }
                facts = SessionFacts(session: session)
            }
            MainActor.assumeIsolated {
                let view = EnvironmentStack(sections: ClaudeStack.build(report: report, recorded: recorded, facts: facts, privacy: privacy),
                                            cost: cost, window: facts.contextWindow, recorded: recorded.map { !$0.isEmpty } ?? false,
                                            renderOnly: true, privacy: privacy)
                    .frame(width: dims.first ?? 1100, height: dims.last ?? 2600, alignment: .top)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, args.contains("--dark") ? .dark : .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let tiff = renderer.nsImage?.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: args[i + 1]))
                    print("wrote \(args[i + 1])")
                } else {
                    print("failed to render")
                }
            }
            return
        }
        // `AgentDeck --render-usage-strip out.png [--dark] [--style lines|ticks]` draws the plan usage
        // strip from made-up limits, in a mock title bar, both quiet and hovered.
        if let i = CommandLine.arguments.firstIndex(of: "--render-usage-strip"), CommandLine.arguments.count > i + 1 {
            let args = CommandLine.arguments
            let dark = args.contains("--dark")
            let style = args.firstIndex(of: "--style").flatMap { $0 + 1 < args.count ? UsageStrip.Style(rawValue: args[$0 + 1]) : nil } ?? .lines
            MainActor.assumeIsolated {
                let bar = HStack(spacing: 8) {
                    ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) {
                        Circle().fill($0).frame(width: 12, height: 12)
                    }
                    Spacer()
                    UsageStrip(meters: UsageStrip.demo, style: style)
                    Spacer()
                    Image(systemName: "square.stack.3d.up").foregroundStyle(.secondary)
                    Image(systemName: "plus").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .frame(width: 980, height: 52)
                .background(Color(nsColor: .windowBackgroundColor))
                let view = VStack(spacing: 0) {
                    bar
                    Divider()
                    Color(nsColor: .controlBackgroundColor).frame(height: 40)
                }
                .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: args[i + 1]))
                    print("wrote \(args[i + 1])")
                } else {
                    print("failed to render")
                }
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--render-chat"), CommandLine.arguments.count > i + 1 {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            let dims = (value("--size") ?? "440x900").split(separator: "x").compactMap { Double($0) }
            let pal = DeckPalette.named(value("--palette") ?? "classic")
            MainActor.assumeIsolated {
                // `--lmstudio` draws the demo's LM Studio chat, and gives the bridge a running server.
                let lmStudio = args.contains("--lmstudio")
                let session = lmStudio ? DeckDemo.sessions.first { $0.provider == .lmStudio } ?? DeckDemo.sessions[0]
                    : DeckDemo.sessions[args.contains("--idle") ? 1 : 0]
                // `--plain` draws the same conversation as the Activity tab does.
                let view = Group {
                    if args.contains("--plain") {
                        VStack(alignment: .leading, spacing: 10) { ActivityTranscript(session: session) }
                            .padding(16).frame(maxHeight: .infinity, alignment: .top)
                            .background(Color(nsColor: .windowBackgroundColor))
                    } else if args.contains("--composer") {
                        // The Deck's chat panel with its message box, or with `--activity [--dark]`
                        // the Activity tab's. `--voice` shows it listening, with the sound bar at a set height.
                        let store = SessionStore()
                        let s = DeckDemo.sessions[1]
                        // A pretend terminal, so the message box is drawn; nothing is sent from a render.
                        let live = AgentSession(pid: s.pid, sessionId: s.sessionId, cwd: s.cwd, name: s.name, status: s.status,
                                                kind: s.kind, version: s.version, startedAt: s.startedAt,
                                                statusUpdatedAt: s.statusUpdatedAt, tty: "/dev/ttys999", transcriptPath: nil,
                                                info: s.info, subagents: s.subagents, usage: s.usage, provider: s.provider)
                        let _ = {
                            store.sessions = DeckDemo.sessions
                            store.drafts[live.id] = "Run the tests and fix whatever fails"
                            if args.contains("--voice") {
                                VoiceInput.shared.showForRender(key: (args.contains("--activity") ? "activity-" : "deck-") + live.id, level: 0.7)
                            }
                        }()
                        if args.contains("--activity") {
                            // The Activity tab's message box, on the window's own background.
                            AgentDetailView(session: live).environment(store)
                                .background(Color(nsColor: .windowBackgroundColor))
                                .environment(\.colorScheme, args.contains("--dark") ? .dark : .light)
                        } else {
                            DeckChat(session: live, pal: pal.ui, close: {}, cycle: { _ in })
                                .modifier(DeckFrame(pal: pal.ui))
                                .environment(store)
                        }
                    } else if args.contains("--bridge") {
                        // The bridge panel, with the demo crew. The store is made but never started.
                        let store = SessionStore()
                        let _ = {
                            store.sessions = DeckDemo.sessions; store.unread = [DeckDemo.sessions[5].id]
                            if lmStudio {
                                store.lmStudio = LMStudioStatus(installed: true, appRunning: true, serverRunning: true,
                                                                port: 1234, loadedModels: ["qwen/qwen3-coder-next"])
                            }
                        }()
                        DeckBridge(pal: pal.ui, close: {}, talkTo: { _ in }, scrolls: false).environment(store)
                    } else {
                        DeckTranscript(session: session, pal: pal.ui).modifier(DeckFrame(pal: pal.ui))
                    }
                }
                .frame(width: dims.first ?? 440, height: dims.last ?? 900)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: args[i + 1]))
                    print("wrote \(args[i + 1])")
                } else {
                    print("failed to render")
                }
            }
            return
        }
                // `AgentDeck --render-deck out.png [--demo] [--palette harbor] [--size 900x600] [--storm 0.7]` draws The Deck
        // to a file without opening a window.
        if let i = CommandLine.arguments.firstIndex(of: "--render-deck"), CommandLine.arguments.count > i + 1 {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            let dims = (value("--size") ?? "900x600").split(separator: "x").compactMap { Double($0) }
            let size = CGSize(width: dims.first ?? 900, height: dims.last ?? 600)
            let allSessions = args.contains("--demo") ? DeckDemo.sessions : SessionScanner().scan().filter(\.isLiveTerminal) + CodexSessionScanner().scan() + OpenCodeSessionScanner().scan()
            let sessions = DeckCrew.sessions(allSessions, size: size)
            // `--frames 90` writes out-000.png … one sixtieth of a second apart, to check motion.
            let frames = max(1, Int(value("--frames") ?? "1") ?? 1)
            let start = Date()
            MainActor.assumeIsolated {
                let motion = DeckMotion()
                motion.phase = 37
                for frame in 0..<frames {
                    let view = DeckCanvas(sessions: sessions, layout: DeckLayout(size: size, ids: sessions.map(\.id)),
                                          palette: DeckPalette.named(value("--palette") ?? "classic"),
                                          date: start.addingTimeInterval(Double(frame) / 60), motion: motion,
                                          selected: sessions.first?.id, hovered: nil, storm: Double(value("--storm") ?? "0") ?? 0, meow: true,
                                          pace: sessions.reduce(0) { $0 + ($1.usage.perMinuteOutput.suffix(2).first ?? 0) },
                                          rations: args.contains("--demo") ? [22, 64, 91] : [],
                                          unread: args.contains("--demo") ? Set(sessions.filter { $0.name == "Port the parser" }.map(\.id)) : [])
                        .frame(width: size.width, height: size.height)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let out = URL(fileURLWithPath: args[i + 1])
                    let path = frames == 1 ? out.path
                        : out.deletingPathExtension().path + String(format: "-%03d.png", frame)
                    if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: path))
                        if frame == frames - 1 { print("wrote \(path)") }
                    } else {
                        print("failed to render")
                    }
                }
            }
            return
        }
        // `AgentDeck --render-overview out.png [--size 1180x1500] [--dark]` draws the Overview from the demo sessions.
        // `AgentDeck --measure-overview [--updates 200 | --idle 10] [--whole-window]` measures its CPU cost; see OverviewBenchmark.
        // Neither shows a window.
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        func size(_ fallback: String) -> CGSize {
            let dims = (value("--size") ?? fallback).split(separator: "x").compactMap { Double($0) }
            return CGSize(width: dims.first ?? 1180, height: dims.last ?? 900)
        }
        if let out = value("--render-overview") {
            MainActor.assumeIsolated {
                let ok = OverviewBenchmark.render(to: out, size: size("1180x1500"), dark: args.contains("--dark"))
                print(ok ? "wrote \(out)" : "failed to render")
            }
            return
        }
        if args.contains("--measure-overview") {
            MainActor.assumeIsolated {
                OverviewBenchmark.run(updates: value("--updates").flatMap { Int($0) } ?? 200, idle: value("--idle").flatMap { Double($0) },
                                      size: size("1180x900"), wholeWindow: args.contains("--whole-window"))
            }
            return
        }
        AgentDeckApp.main()
    }
}

struct AgentDeckApp: App {
    @State private var store = SessionStore()

    var body: some Scene {
        Window("AgentDeck", id: "main") {
            ContentView()
                .environment(store)
                .environment(\.openURL, Markdown.openLink)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { store.start() }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            // The footer icon goes away with the sidebar; this does not.
            CommandGroup(after: .sidebar) {
                Toggle("Privacy Mode", isOn: $store.privacyMode)
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(store)
                .environment(\.openURL, Markdown.openLink)
        } label: {
            Label("\(store.workingCount)/\(store.sessions.count)" + (store.planLimits?.limits.first.map { " · Claude \(Int($0.percent))%" }
                    ?? store.planUsage?.fiveHour.map { " · Claude \(Int($0.usedPercent))%" } ?? ""),
                  systemImage: "square.stack.3d.up")
                .labelStyle(.titleAndIcon)
                .onAppear { store.start() }
        }
    }
}

struct MenuBarContent: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let report = store.planLimits, !report.limits.isEmpty {
            ForEach(report.limits) { limit in
                Text("Claude · \(limit.title): \(Int(limit.percent))% used" + (limit.resetsAt.map { ", resets in \(Format.countdown(to: $0))" } ?? ""))
            }
            Divider()
        } else if let plan = store.planUsage {
            if let w = plan.fiveHour { Text("Claude · 5-hour limit: \(Int(w.usedPercent))% used, resets in \(Format.countdown(to: w.resetsAt))") }
            if let w = plan.sevenDay { Text("Claude · Weekly limit: \(Int(w.usedPercent))% used, resets in \(Format.countdown(to: w.resetsAt))") }
            Divider()
        }
        if let plan = store.codexPlanUsage {
            if let w = plan.fiveHour { Text("Codex · 5-hour limit: \(Int(w.usedPercent))% used, resets in \(Format.countdown(to: w.resetsAt))") }
            if let w = plan.sevenDay { Text("Codex · Weekly limit: \(Int(w.usedPercent))% used, resets in \(Format.countdown(to: w.resetsAt))") }
            Divider()
        }
        if store.lmStudio.installed {
            Text("LM Studio · \(store.lmStudio.summary)")
            if store.lmStudio.serverRunning {
                Button("Stop LM Studio Server") { store.stopLMStudioServer() }
                    .disabled(store.lmStudioBusy)
            } else {
                Button("Start LM Studio") { store.startLMStudio() }
                    .disabled(store.lmStudioBusy)
            }
            Divider()
        }
        if store.sessions.isEmpty {
            Text("No live terminal sessions")
        }
        ForEach(store.shownProviders) { provider in
            Section(provider.title) {
                let group = store.sessions(for: provider)
                if group.isEmpty { Text("No \(provider.title) chats") }
                ForEach(group) { s in
                    Button("\(s.state.label) · \(s.displayTitle) · \(Format.modelName(s.info.model))") {
                        store.focus(s)
                    }
                }
            }
        }
        Divider()
        Button("Open AgentDeck") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit") { NSApp.terminate(nil) }
    }
}
