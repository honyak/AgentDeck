import SwiftUI

/// The Markdown agents actually write, split into blocks: headings, lists, fenced code,
/// tables, quotes. SwiftUI's own `Text` only understands the inline half.
enum MarkdownBlock: Equatable {
    struct Item: Equatable {
        let marker: String
        let depth: Int
        var text: String
    }

    case heading(level: Int, text: String)
    case paragraph(String)
    case list([Item])
    case code(String, language: String)
    case quote(String)
    case table(header: [String], rows: [[String]])
    case rule
}

enum Markdown {
    /// Replies are written by a model, so a link in one may point anywhere: a script on disk,
    /// another app's URL scheme. Only web pages and mail open; anything else is ignored.
    static func mayOpen(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": return !(url.host ?? "").isEmpty
        case "mailto": return true
        default: return false
        }
    }

    /// Installed at the root of every scene, so a click on any link in a reply goes through `mayOpen`.
    static let openLink = OpenURLAction { url in mayOpen(url) ? .systemAction : .discarded }

    private final class Parsed {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 400
        return cache
    }()

    /// Parsed once per distinct text; the feed is redrawn every couple of seconds.
    static func blocks(_ source: String) -> [MarkdownBlock] {
        if let hit = cache.object(forKey: source as NSString) { return hit.blocks }
        let blocks = parse(source)
        cache.setObject(Parsed(blocks), forKey: source as NSString)
        return blocks
    }

    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = fence(trimmed) {
                flush()
                var body: [String] = []
                i += 1
                // A reply cut off mid-block has no closing fence; the rest is still code.
                while i < lines.count, !closes(lines[i], fence) {
                    body.append(lines[i])
                    i += 1
                }
                i += 1
                blocks.append(.code(outdent(body).joined(separator: "\n"), language: fence.language))
            } else if trimmed.isEmpty {
                flush()
                i += 1
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
                i += 1
            } else if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                i += 1
            } else if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]),
                      // Past a dozen columns it is not a table anyone wrote, and a grid that wide stalls layout.
                      cells(trimmed).count <= 12 {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !row.isEmpty, row.contains("|") else { break }
                    rows.append(Array(cells(row).prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
            } else if trimmed.hasPrefix(">") {
                flush()
                var body: [String] = []
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix(">") else { break }
                    let text = row.dropFirst()
                    body.append(String(text.hasPrefix(" ") ? text.dropFirst() : text))
                    i += 1
                }
                blocks.append(.quote(body.joined(separator: "\n")))
            } else if let first = listItem(line),
                      // "2026. A year" in mid-paragraph is prose; only a bullet or "1." starts a list there.
                      paragraph.isEmpty || !(first.marker.first?.isNumber ?? false) || first.marker == "1." {
                flush()
                var items: [(indent: Int, marker: String, text: String)] = []
                while i < lines.count {
                    let row = lines[i]
                    let rowTrimmed = row.trimmingCharacters(in: .whitespaces)
                    if let item = listItem(row) {
                        items.append(item)
                    } else if rowTrimmed.isEmpty {
                        // A blank line only ends the list if what follows is not another item.
                        guard i + 1 < lines.count, listItem(lines[i + 1]) != nil else { break }
                    } else if indent(row) >= 2, fence(rowTrimmed) == nil, !items.isEmpty {
                        items[items.count - 1].text += " " + rowTrimmed
                    } else {
                        break
                    }
                    i += 1
                }
                // Depth is how many shallower indents are open, so two spaces, four and a tab all nest one level.
                var open: [Int] = []
                blocks.append(.list(items.map { item in
                    while let last = open.last, last > item.indent { open.removeLast() }
                    if open.last != item.indent { open.append(item.indent) }
                    return MarkdownBlock.Item(marker: item.marker, depth: min(4, open.count - 1), text: item.text)
                }))
            } else {
                paragraph.append(trimmed)
                i += 1
            }
        }
        flush()
        return blocks
    }

    /// The start of a long reply, cut at a line break, for a collapsed view.
    static func excerpt(_ source: String, limit: Int) -> String {
        guard source.count > limit else { return source }
        let head = source.prefix(limit)
        let cut = head.lastIndex(of: "\n").map { head[..<$0] } ?? head
        return String(cut.count > limit / 2 ? cut : head).trimmingCharacters(in: .whitespacesAndNewlines) + " …"
    }

    private final class Inline {
        let text: AttributedString
        init(_ text: AttributedString) { self.text = text }
    }

    private static let inlineCache: NSCache<NSString, Inline> = {
        let cache = NSCache<NSString, Inline>()
        cache.countLimit = 2_000
        return cache
    }()

    /// Bold, italic, `code`, strikethrough and links inside one block.
    static func inline(_ text: String) -> AttributedString {
        if let hit = inlineCache.object(forKey: text as NSString) { return hit.text }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: escapingAngles(text), options: options)) ?? AttributedString(text)
        inlineCache.setObject(Inline(parsed), forKey: text as NSString)
        return parsed
    }

    /// Agents write `<tags>` and generics in prose, and a Markdown parser is entitled to treat
    /// them as HTML and drop them. Outside code spans a "<" is escaped, unless it opens an
    /// autolink or a link target.
    static func escapingAngles(_ text: String) -> String {
        guard text.contains("<") else { return text }
        let chars = Array(text)
        var out = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\", i + 1 < chars.count {                      // an escaped character stays as written
                out.append(ch); out.append(chars[i + 1])
                i += 2
            } else if ch == "`" {
                // A code span runs to the next run of exactly as many backticks; inside it nothing is escaped.
                var run = 0
                while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                var j = i + run, close: Int?
                while j < chars.count {
                    guard chars[j] == "`" else { j += 1; continue }
                    var length = 0
                    while j + length < chars.count, chars[j + length] == "`" { length += 1 }
                    if length == run { close = j + length; break }
                    j += length
                }
                let end = close ?? i + run
                out.append(contentsOf: chars[i..<end])
                i = end
            } else if ch == "<" {
                let rest = String(chars[(i + 1)...].prefix(80))
                let target = rest.prefix { $0 != ">" && $0 != " " && $0 != "<" }
                let autolink = target.count < rest.count && rest.dropFirst(target.count).first == ">"
                    && (target.hasPrefix("http://") || target.hasPrefix("https://") || target.hasPrefix("mailto:")
                        || (target.contains("@") && target.contains(".")))
                let linkTarget = out.hasSuffix("](")
                if !autolink, !linkTarget { out.append("\\") }
                out.append(ch)
                i += 1
            } else {
                out.append(ch)
                i += 1
            }
        }
        return out
    }

    // MARK: line shapes

    private struct Fence {
        let mark: Character
        let length: Int
        let language: String
    }

    /// An opening fence: three or more backticks or tildes, then at most a language. A line
    /// like ```npm test``` is inline code, not the start of a block.
    private static func fence(_ trimmed: String) -> Fence? {
        guard let mark = trimmed.first, mark == "`" || mark == "~" else { return nil }
        let length = trimmed.prefix { $0 == mark }.count
        let info = trimmed.dropFirst(length).trimmingCharacters(in: .whitespaces)
        guard length >= 3, !(mark == "`" && info.contains("`")) else { return nil }
        return Fence(mark: mark, length: length, language: info)
    }

    /// A fence closes on a run at least as long as the one that opened it, so a four-backtick
    /// block can show a three-backtick one.
    private static func closes(_ line: String, _ fence: Fence) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= fence.length && trimmed.allSatisfy { $0 == fence.mark }
    }

    private static func heading(_ trimmed: String) -> MarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.hasPrefix(" ") else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // "## Title ##" closes with hashes after a space; "# Using C#" does not.
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0, text.dropLast(closing).hasSuffix(" ") { text = String(text.dropLast(closing)) }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let marks = trimmed.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("-") && trimmed.contains("|") && trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var body = Substring(row)
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body = body.dropLast() }
        return body.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    private static func indent(_ line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    private static func listItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let body = line.drop { $0 == " " || $0 == "\t" }
        var marker = "", rest = Substring("")
        if let first = body.first, "-*+".contains(first), body.dropFirst().hasPrefix(" ") {
            marker = "•"
            rest = body.dropFirst(2)
        } else {
            let digits = body.prefix { $0.isNumber }
            let after = body.dropFirst(digits.count)
            guard (1...3).contains(digits.count), let dot = after.first, dot == "." || dot == ")",
                  after.dropFirst().hasPrefix(" ") else { return nil }
            marker = "\(digits)."
            rest = after.dropFirst(2)
        }
        var text = rest.trimmingCharacters(in: .whitespaces)
        for (box, mark) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where text.hasPrefix(box) {
            marker = mark
            text = String(text.dropFirst(box.count))
        }
        return text.isEmpty ? nil : (indent(line), marker, text)
    }

    private static func outdent(_ lines: [String]) -> [String] {
        let shared = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(indent).min() ?? 0
        guard shared > 0, !lines.contains(where: { $0.contains("\t") }) else { return lines }
        return lines.map { String($0.dropFirst(min(shared, $0.count))) }
    }
}

/// How rendered Markdown should look where it is shown: system colours in the detail
/// view, the four-shade palette on The Deck.
struct MarkdownStyle {
    var size: CGFloat = 13
    var ink: Color = .primary
    var dim: Color = .secondary
    var codeFill: Color = Color.primary.opacity(0.07)
    var line: Color = Color.primary.opacity(0.2)
    var corner: CGFloat = 6

    var body: Font { .system(size: size) }
    var mono: Font { .system(size: size - 1.5, design: .monospaced) }

    func heading(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: size + 3.5, weight: .heavy)
        case 2: return .system(size: size + 1.5, weight: .bold)
        default: return .system(size: size, weight: .bold)
        }
    }
}

/// One agent reply, laid out block by block.
struct MarkdownText: View {
    let source: String
    var style = MarkdownStyle()

    var body: some View {
        let blocks = Markdown.blocks(source)
        VStack(alignment: .leading, spacing: style.size * 0.62) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .foregroundStyle(style.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func rich(_ text: String) -> AttributedString {
        var out = Markdown.inline(text)
        var code: [Range<AttributedString.Index>] = [], links: [Range<AttributedString.Index>] = []
        for run in out.runs {
            if run.inlinePresentationIntent?.contains(.code) == true { code.append(run.range) }
            if run.link != nil { links.append(run.range) }
        }
        for range in code {
            out[range].swiftUI.font = style.mono
            out[range].swiftUI.backgroundColor = style.codeFill
        }
        for range in links {
            out[range].swiftUI.underlineStyle = Text.LineStyle.single
            out[range].swiftUI.foregroundColor = style.ink
        }
        return out
    }

    @ViewBuilder
    private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(rich(text)).font(style.heading(level))
                .padding(.top, level <= 2 ? 3 : 0)
        case .paragraph(let text):
            Text(rich(text)).font(style.body).lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: style.size * 0.3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).font(style.body.monospacedDigit()).foregroundStyle(style.dim)
                            .frame(minWidth: 12, alignment: .trailing)
                        // A wrapped item beside its marker can be measured a line short in
                        // a lazy stack, which cut it off with "…" and drew the next item over it.
                        Text(rich(item.text)).font(style.body).lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(item.depth) * 14)
                }
            }
        case .code(let text, let language):
            VStack(alignment: .leading, spacing: 3) {
                if !language.isEmpty {
                    Text(language.uppercased())
                        .font(.system(size: style.size - 4, weight: .bold, design: .monospaced))
                        .foregroundStyle(style.dim)
                }
                Text(text.isEmpty ? " " : text).font(style.mono).lineSpacing(1.5)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.codeFill, in: RoundedRectangle(cornerRadius: style.corner))
            .overlay(RoundedRectangle(cornerRadius: style.corner).strokeBorder(style.line, lineWidth: 1))
        case .quote(let text):
            Text(rich(text)).font(style.body).lineSpacing(2.5).foregroundStyle(style.dim)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(style.line).frame(width: 3) }
        case .table(let header, let rows):
            table(header, rows)
        case .rule:
            Rectangle().fill(style.line).frame(height: 1)
        }
    }

    private func table(_ header: [String], _ rows: [[String]]) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        func padded(_ row: [String]) -> [String] { row + Array(repeating: "", count: max(0, columns - row.count)) }
        let small = Font.system(size: style.size - 1)
        return Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 5) {
            GridRow {
                ForEach(Array(padded(header).enumerated()), id: \.offset) { _, cell in
                    Text(rich(cell)).font(small.weight(.bold))
                }
            }
            Rectangle().fill(style.ink).frame(height: 1.5).gridCellColumns(columns).gridCellUnsizedAxes(.horizontal)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(Array(padded(row).enumerated()), id: \.offset) { _, cell in
                        Text(rich(cell)).font(small)
                    }
                }
                if index < rows.count - 1 {
                    Rectangle().fill(style.line).frame(height: 1).gridCellColumns(columns).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
    }
}

/// An agent reply that folds when it is long and old, so one essay does not bury the chat.
struct AgentReply: View {
    let text: String
    var style = MarkdownStyle()
    var startsOpen = true
    /// What the reader last chose; it outlives the reply stopping being the newest.
    @State private var choice: Bool?

    private static let limit = 700

    var body: some View {
        let long = text.count > Self.limit * 2
        let open = !long || (choice ?? startsOpen)
        VStack(alignment: .leading, spacing: 6) {
            MarkdownText(source: open ? text : Markdown.excerpt(text, limit: Self.limit), style: style)
            if long {
                Button(open ? "▴ Show less" : "▾ Show all \(text.split(separator: "\n", omittingEmptySubsequences: false).count) lines") {
                    choice = !open
                }
                .buttonStyle(.plain)
                .font(.system(size: style.size - 2, weight: .semibold))
                .foregroundStyle(style.dim)
            }
        }
    }
}
