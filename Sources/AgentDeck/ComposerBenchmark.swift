import SwiftUI
import AppKit

/// Measures what typing into a message box costs the main thread, without putting a window on
/// screen.
///
/// `AgentDeck --measure-composer [--activity] [--keys 40]` hosts the Deck's chat panel (or the
/// Activity tab's) in a window that is never ordered front, puts the cursor in its message box
/// and types into drafts of growing length, timing each keystroke through to the redraw.
/// `--render-chat out.png --composer` draws the same panel.
enum ComposerBenchmark {
    @MainActor
    static func run(activity: Bool, keys: Int, size: CGSize) {
        let (window, host, _) = host(activity: activity, palette: DeckPalette.named("classic"), dark: false, size: size)
        func settle() {
            // Binding writes and the views they invalidate land on the next pass of the run loop.
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
        }
        for _ in 0..<10 { settle() }

        guard let input = textInput(in: host) else { print("no message box found"); return }
        window.makeFirstResponder(input)
        settle()
        guard let editor = window.firstResponder as? NSTextView else { print("the message box did not take the cursor"); return }

        for length in [0, 100, 300, 1000, 3000, 10000] {
            let draft = text(length)
            let pasteStart = CFAbsoluteTimeGetCurrent()
            editor.selectAll(nil)
            editor.insertText(draft, replacementRange: editor.selectedRange())
            settle()
            let paste = CFAbsoluteTimeGetCurrent() - pasteStart
            var worst = 0.0
            let start = CFAbsoluteTimeGetCurrent()
            for n in 0..<keys {
                let t = CFAbsoluteTimeGetCurrent()
                editor.insertText(n % 6 == 5 ? " " : "x", replacementRange: editor.selectedRange())
                settle()
                worst = max(worst, CFAbsoluteTimeGetCurrent() - t)
            }
            let each = (CFAbsoluteTimeGetCurrent() - start) / Double(keys)
            print(String(format: "%5d characters · paste %.1f ms · %.2f ms per key · worst %.2f ms · box %.0f pt high",
                         length, paste * 1000, each * 1000, worst * 1000, (input.enclosingScrollView ?? input).frame.height))
        }
        withExtendedLifetime(window) {}
    }

    /// Draws a message box in its panel through AppKit: an offscreen SwiftUI render leaves a
    /// text input blank. `draft` fills the box with that many characters.
    @MainActor
    static func render(to path: String, activity: Bool, palette: DeckPalette, dark: Bool, voice: Bool, draft: Int?, size: CGSize) -> Bool {
        let (window, host, store) = host(activity: activity, palette: palette, dark: dark, size: size)
        let id = store.sessions[1].id
        store.drafts[id] = draft.map(text) ?? "Run the tests and fix whatever fails"
        if voice { VoiceInput.shared.showForRender(key: (activity ? "activity-" : "deck-") + id, level: 0.7) }
        for _ in 0..<5 {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            host.layoutSubtreeIfNeeded()
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        withExtendedLifetime(window) {}
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// Draws the New Session sheet, with `draft` characters in its first task, for a fixed
    /// folder rather than the one last used on this Mac.
    @MainActor
    static func renderLaunch(to path: String, dark: Bool, draft: Int?) -> Bool {
        _ = NSApplication.shared
        let store = SessionStore()
        let root = LaunchSheet(firstTask: draft.map(text) ?? "", directory: "/tmp").environment(store)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: AnyView(root))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        for _ in 0..<8 {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        withExtendedLifetime(window) {}
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    static func text(_ length: Int) -> String {
        let sentence = "The quick brown fox jumps over the lazy dog and keeps on running. "
        return String(String(repeating: sentence, count: length / sentence.count + 1).prefix(length))
    }

    /// The Deck's chat panel, or the Activity tab, for the demo's idle chat, in a window that
    /// is never ordered front.
    @MainActor
    private static func host(activity: Bool, palette: DeckPalette, dark: Bool, size: CGSize) -> (NSWindow, NSHostingView<AnyView>, SessionStore) {
        _ = NSApplication.shared
        let store = SessionStore()
        let s = DeckDemo.sessions[1]
        // A pretend terminal, so the message box is drawn; nothing is sent from here.
        let live = AgentSession(pid: s.pid, sessionId: s.sessionId, cwd: s.cwd, name: s.name, status: s.status,
                                kind: s.kind, version: s.version, startedAt: s.startedAt,
                                statusUpdatedAt: s.statusUpdatedAt, tty: "/dev/ttys999", transcriptPath: nil,
                                info: s.info, subagents: s.subagents, usage: s.usage, provider: s.provider)
        var sessions = DeckDemo.sessions
        sessions[1] = live
        store.sessions = sessions
        let root = activity
            ? AnyView(AgentDetailView(session: live).environment(store).background(Color(nsColor: .windowBackgroundColor)))
            : AnyView(DeckChat(session: live, pal: palette.ui, close: {}, cycle: { _ in }).environment(store))
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        return (window, host, store)
    }

    /// The first editable text field or text view in the hosted view.
    @MainActor
    private static func textInput(in view: NSView) -> NSView? {
        if let field = view as? NSTextField, field.isEditable { return field }
        if let text = view as? NSTextView, text.isEditable { return text }
        for sub in view.subviews {
            if let found = textInput(in: sub) { return found }
        }
        return nil
    }
}
