import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Turns things dragged onto AgentDeck into file paths an agent can read, the way a
/// terminal does when you drop a file on it. Images dragged without a file behind them
/// (from a browser, a screenshot thumbnail) are saved to ~/.agentdeck/drops first.
enum DropSupport {
    static let types: [UTType] = [.fileURL, .image]

    static func paths(from providers: [NSItemProvider], completion: @escaping ([String]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var found: [(Int, String)] = []
        func add(_ index: Int, _ path: String) {
            lock.lock(); found.append((index, path)); lock.unlock()
        }

        for (index, provider) in providers.enumerated() {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        add(index, url.path)
                    } else if let url = item as? URL {
                        add(index, url.path)
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { png, _ in
                    if let png, let path = save(png, ext: "png") {
                        add(index, path)
                        group.leave()
                        return
                    }
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                        if let data, let rep = NSBitmapImageRep(data: data),
                           let converted = rep.representation(using: .png, properties: [:]),
                           let path = save(converted, ext: "png") {
                            add(index, path)
                        }
                        group.leave()
                    }
                }
            }
        }
        group.notify(queue: .main) {
            completion(found.sorted { $0.0 < $1.0 }.map(\.1))
        }
    }

    private static func save(_ data: Data, ext: String) -> String? {
        let fm = FileManager.default
        let dir = UsageHook.directory + "/drops"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        let stamp = Int(Date().timeIntervalSince1970)
        let path = "\(dir)/dropped-\(stamp)-\(UUID().uuidString.prefix(6)).\(ext)"
        return fm.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) ? path : nil
    }

    /// Deletes AgentDeck's own leftovers once they are older than Claude Code's retention
    /// period: the `cleanupPeriodDays` setting, which defaults to 30 days and is what Claude
    /// Code applies to its own pasted images. Covers saved drops, launcher prompt files and
    /// status reports from sessions that have ended. Returns how many files were removed.
    @discardableResult
    static func cleanup() -> Int {
        let fm = FileManager.default
        var days = 30
        for file in ["settings.json", "settings.local.json"] {
            if let data = fm.contents(atPath: NSHomeDirectory() + "/.claude/" + file),
               let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let value = (settings["cleanupPeriodDays"] as? NSNumber)?.intValue, value > 0 {
                days = value
            }
        }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let folders = [
            UsageHook.directory + "/drops",
            UsageHook.statusDirectory,
            NSHomeDirectory() + "/Library/Application Support/AgentDeck/prompts",
        ]
        var removed = 0
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = "\(folder)/\(name)"
                guard let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                      modified < cutoff else { continue }
                if (try? fm.removeItem(atPath: path)) != nil { removed += 1 }
            }
        }
        return removed
    }

    /// Paths that can be typed, and how many were refused. A control character in a file
    /// name (ESC, a newline) would act as a key press, and could end a bracketed paste early.
    static func typable(_ paths: [String]) -> (safe: [String], refused: Int) {
        let safe = paths.filter { !TerminalControl.hasControlCharacters($0) }
        return (safe, paths.count - safe.count)
    }

    static func refusedMessage(_ count: Int) -> String {
        (count == 1 ? "A dropped file was" : "\(count) dropped files were")
            + " skipped: the name contains control characters, which would act as key presses in the terminal."
    }

    /// Escapes a path the way a terminal does on drop, so spaces survive.
    static func escaped(_ path: String) -> String {
        var out = ""
        for ch in path {
            if " ()[]{}'\"&;!$`\\*?<>|#~".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}

/// Makes a view accept dropped files and images for one agent, with a highlight while hovering.
struct AgentDropTarget: ViewModifier {
    @Environment(SessionStore.self) private var store
    let sessionId: String
    var selectOnDrop = false
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: DropSupport.types, isTargeted: $targeted) { providers in
                DropSupport.paths(from: providers) { paths in
                    store.attach(paths, to: sessionId)
                    if selectOnDrop { store.selection = sessionId }
                }
                return true
            }
    }
}

extension View {
    func acceptsDrops(for sessionId: String, selectOnDrop: Bool = false) -> some View {
        modifier(AgentDropTarget(sessionId: sessionId, selectOnDrop: selectOnDrop))
    }
}
