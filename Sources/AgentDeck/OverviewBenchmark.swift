import SwiftUI
import AppKit

/// Measures what the Overview costs the main thread, without putting a window on screen.
///
/// `AgentDeck --measure-overview [--updates 200] [--whole-window] [--size 1180x900]` changes one
/// working chat the way a scan does and times each re-render.
/// `AgentDeck --measure-overview --idle 10 [--whole-window]` leaves the data alone and runs the
/// run loop for ten seconds, which catches work the views schedule for themselves (clocks).
///
/// The view is hosted in a window that is never ordered front, which gives it a backing store
/// and a display cycle as the app's own window has. `--whole-window` hosts the sidebar as well.
enum OverviewBenchmark {
    @MainActor
    static func run(updates: Int, idle: Double?, size: CGSize, wholeWindow: Bool) {
        let store = SessionStore()
        // Real chats last changed at arbitrary fractions of a second; the demo's are all made at once.
        store.sessions = DeckDemo.sessions.enumerated().map { rebuilt($1, shift: Double($0) * 0.137) }
        let (window, host) = host(store, size: size, wholeWindow: wholeWindow)
        func settle() {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
        }
        // Warm up: the first passes build the view graph and load fonts and symbols.
        settle()
        for n in 0..<20 { store.sessions = scanned(store.sessions, step: n); settle() }

        if let idle {
            let start = Date(), cpuStart = processCPUTime()
            while Date().timeIntervalSince(start) < idle {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            print(String(format: "%.0f s with no new data · %.1f ms CPU per second", idle, (processCPUTime() - cpuStart) / idle * 1000))
        } else {
            let wallStart = CFAbsoluteTimeGetCurrent(), cpuStart = threadCPUTime()
            var worst = 0.0
            for n in 0..<updates {
                let t = CFAbsoluteTimeGetCurrent()
                store.sessions = scanned(store.sessions, step: n + 20)
                settle()
                worst = max(worst, CFAbsoluteTimeGetCurrent() - t)
            }
            let cpu = threadCPUTime() - cpuStart, wall = CFAbsoluteTimeGetCurrent() - wallStart
            print(String(format: "%d updates · %.2f ms CPU per update · %.2f ms wall per update · worst %.2f ms",
                         updates, cpu / Double(updates) * 1000, wall / Double(updates) * 1000, worst * 1000))
        }
        withExtendedLifetime(window) {}
    }

    /// Draws the Overview from the demo sessions through AppKit, since ImageRenderer leaves a
    /// ScrollView blank.
    @MainActor
    static func render(to path: String, size: CGSize, dark: Bool) -> Bool {
        let store = SessionStore()
        store.sessions = DeckDemo.sessions
        let (window, host) = host(store, size: size, dark: dark)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        withExtendedLifetime(window) {}
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    @MainActor
    private static func host(_ store: SessionStore, size: CGSize, dark: Bool = false,
                             wholeWindow: Bool = false) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        // The window's own background is not part of the cached drawing, so the page paints it.
        let root = wholeWindow ? AnyView(ContentView().environment(store))
            : AnyView(DashboardView().environment(store).background(Color(nsColor: .windowBackgroundColor)))
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        return (window, host)
    }

    /// What a scan of a working chat produces. The scanner builds every session afresh from the
    /// files it reads, so even an unchanged chat arrives as equal values in new storage, and the
    /// first working chat has more output, a new line in its feed and a newer reply time.
    static func scanned(_ sessions: [AgentSession], step: Int) -> [AgentSession] {
        var out = sessions.map { rebuilt($0) }
        guard let i = out.firstIndex(where: { $0.state == .working }) else { return out }
        var s = out[i]
        let tokens = 150 + (step * 37) % 400
        s.usage.main.output += tokens
        s.usage.main.messages += 1
        s.usage.perMinuteOutput[59] += tokens
        s.info.contextTokens = (s.info.contextTokens ?? 0) + tokens
        s.info.lastReplyAt = Date()
        s.info.feed.append(FeedItem(id: "bench-\(step)", kind: .tool, title: "Bash", text: "swift build step \(step)", time: Date()))
        if s.info.feed.count > 40 { s.info.feed.removeFirst() }
        out[i] = s
        return out
    }

    /// An equal session in new storage, as a fresh parse of the same files would give, with its
    /// status time moved back by `shift` seconds.
    private static func rebuilt(_ s: AgentSession, shift: TimeInterval = 0) -> AgentSession {
        func copy(_ text: String) -> String { String(decoding: Array(text.utf8), as: UTF8.self) }
        var info = s.info
        info.title = info.title.map(copy)
        info.model = info.model.map(copy)
        info.feed = info.feed.map {
            FeedItem(id: copy($0.id), kind: $0.kind, title: copy($0.title), text: copy($0.text), time: $0.time, failed: $0.failed)
        }
        var usage = s.usage
        usage.perMinuteOutput = usage.perMinuteOutput.map { $0 }
        usage.tools = usage.tools.map { ToolCount(name: copy($0.name), count: $0.count) }
        var session = AgentSession(pid: s.pid, sessionId: copy(s.sessionId), cwd: copy(s.cwd), name: copy(s.name), status: copy(s.status),
                                   kind: copy(s.kind), version: copy(s.version), startedAt: s.startedAt,
                                   statusUpdatedAt: s.statusUpdatedAt.addingTimeInterval(-shift), tty: s.tty.map(copy),
                                   transcriptPath: s.transcriptPath.map(copy), info: info, subagents: s.subagents.map { $0 },
                                   usage: usage, reported: s.reported, remoteControlId: s.remoteControlId,
                                   nameIsCustom: s.nameIsCustom, icon: s.icon, provider: s.provider)
        session.cwdLabel = s.cwdLabel
        return session
    }

    private static func threadCPUTime() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    /// The whole process, since SwiftUI and Core Animation also work off the main thread.
    private static func processCPUTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
}
