import XCTest
@testable import AgentDeck

final class MarkdownTests: XCTestCase {
    func testOnlyWebAndMailLinksOpen() {
        func opens(_ text: String) -> Bool { URL(string: text).map(Markdown.mayOpen) ?? false }
        for allowed in ["https://example.com/a?b=c", "http://example.com", "HTTPS://Example.com/", "mailto:someone@example.com"] {
            XCTAssertTrue(opens(allowed), allowed)
        }
        for refused in ["file:///tmp/run.command", "file:///Applications/Calculator.app", "javascript:alert(1)",
                        "vscode://file/tmp/x", "ssh://host", "x-apple.systempreferences:com.apple.preference.security",
                        "codex://threads/x", "myapp://open", "example.com/page", "/etc/passwd", "relative/path",
                        "https://", "http:///path", "https:/path", ""] {
            XCTAssertFalse(opens(refused), refused)
        }
    }

    func testBlocksAgentsWrite() {
        let blocks = Markdown.parse("""
        Intro line
        second line

        ## Heading ##
        - one
          continued
        - [x] done
          - nested

        1. first
        2) second
        ```swift
          let a = 1
        ```
        | A | B |
        |---|:-:|
        | 1 | x \\| y |
        > quoted
        ---
        """)
        XCTAssertEqual(blocks, [
            .paragraph("Intro line\nsecond line"),
            .heading(level: 2, text: "Heading"),
            .list([.init(marker: "•", depth: 0, text: "one continued"),
                   .init(marker: "☑", depth: 0, text: "done"),
                   .init(marker: "•", depth: 1, text: "nested"),
                   .init(marker: "1.", depth: 0, text: "first"),
                   .init(marker: "2.", depth: 0, text: "second")]),
            .code("let a = 1", language: "swift"),
            .table(header: ["A", "B"], rows: [["1", "x | y"]]),
            .quote("quoted"),
            .rule,
        ])
    }

    func testFencesFollowTheirOwnLength() {
        XCTAssertEqual(Markdown.parse("```npm test```\nmore prose\n\n## Heading"),
                       [.paragraph("```npm test```\nmore prose"), .heading(level: 2, text: "Heading")])
        XCTAssertEqual(Markdown.parse("````md\n```swift\nlet a = 1\n```\n````\nafter"),
                       [.code("```swift\nlet a = 1\n```", language: "md"), .paragraph("after")])
    }

    func testHeadingsKeepATrailingHashThatIsPartOfAWord() {
        XCTAssertEqual(Markdown.parse("# Using C#"), [.heading(level: 1, text: "Using C#")])
    }

    func testTaskListDirectlyUnderALine() {
        XCTAssertEqual(Markdown.parse("Todo:\n- [ ] a\n- [x] b"),
                       [.paragraph("Todo:"), .list([.init(marker: "☐", depth: 0, text: "a"), .init(marker: "☑", depth: 0, text: "b")])])
    }

    func testNestingDepthIgnoresIndentWidth() {
        XCTAssertEqual(Markdown.parse("- a\n    - b\n        - c\n- d"),
                       [.list([.init(marker: "•", depth: 0, text: "a"), .init(marker: "•", depth: 1, text: "b"),
                               .init(marker: "•", depth: 2, text: "c"), .init(marker: "•", depth: 0, text: "d")])])
    }

    func testAbsurdTableIsLeftAsText() {
        let header = String(repeating: "a|", count: 5_000)
        guard case .paragraph? = Markdown.parse(header + "\n|-|-|").first else { return XCTFail("expected plain text") }
    }

    func testUnclosedFenceKeepsTheRestAsCode() {
        XCTAssertEqual(Markdown.parse("before\n```\ncut off"), [.paragraph("before"), .code("cut off", language: "")])
    }

    func testProseThatOnlyLooksLikeMarkup() {
        XCTAssertEqual(Markdown.parse("*emphasis* not a list\n#hashtag\n12. A dozen"),
                       [.paragraph("*emphasis* not a list\n#hashtag\n12. A dozen")])
    }

    func testInlineKeepsAngleBracketsAndFormats() {
        XCTAssertEqual(String(Markdown.inline("use <div> and Array<Int>, **bold** `a<b`").characters),
                       "use <div> and Array<Int>, bold a<b")
        XCTAssertNotNil(Markdown.inline("see <https://example.com>").runs.first { $0.link != nil })
        // Inside a code span a backslash is literal, so nothing may be escaped there.
        XCTAssertEqual(Markdown.escapingAngles("``a<b`` and `x<y` then <div>"), "``a<b`` and `x<y` then \\<div>")
        XCTAssertEqual(Markdown.escapingAngles("[x](<a b.md>) <me@example.com> 1 < 2"), "[x](<a b.md>) <me@example.com> 1 \\< 2")
        XCTAssertEqual(String(Markdown.inline("``a<b`` x").characters), "a<b x")
    }

    func testExcerptCutsAtALine() {
        let text = (1...200).map { "line \($0)" }.joined(separator: "\n")
        let short = Markdown.excerpt(text, limit: 100)
        XCTAssertTrue(short.hasSuffix(" …"))
        XCTAssertLessThan(short.count, 110)
        XCTAssertFalse(short.dropLast(2).hasSuffix("line"))
        XCTAssertEqual(Markdown.excerpt("short", limit: 100), "short")
    }

    func testUserRecordsReadAsWhatWasTyped() {
        XCTAssertEqual(TranscriptText.user("<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>")?.text, "/model opus")
        XCTAssertEqual(TranscriptText.user("<bash-input>ls -la</bash-input>")?.text, "! ls -la")
        XCTAssertEqual(TranscriptText.user("[Request interrupted by user for tool use]")?.kind, .note)
        XCTAssertEqual(TranscriptText.user("fix it\n<system-reminder>\nnoise\n</system-reminder>")?.text, "fix it")
        XCTAssertNil(TranscriptText.user("<system-reminder>only noise</system-reminder>"))
        XCTAssertNil(TranscriptText.user("<local-command-stdout>ok</local-command-stdout>"))
        XCTAssertNil(TranscriptText.user("<bash-stdout>out</bash-stdout><bash-stderr></bash-stderr>"))
    }

    func testToolRunsFoldIntoOneEntry() {
        func item(_ id: String, _ kind: FeedItem.Kind, _ title: String = "") -> FeedItem {
            FeedItem(id: id, kind: kind, title: title, text: "", time: nil)
        }
        let entries = ChatEntry.entries([item("u", .user), item("1", .tool, "Bash"), item("2", .tool, "Edit"),
                                         item("3", .tool, "Bash"), item("a", .assistant), item("4", .tool, "Read")])
        XCTAssertEqual(entries.map(\.id), ["u", "steps-1", "a", "steps-4"])
        guard case .steps(let run) = entries[1] else { return XCTFail("expected a run of steps") }
        XCTAssertEqual(ChatEntry.tally(run), "Bash 2 · Edit")
    }
}
