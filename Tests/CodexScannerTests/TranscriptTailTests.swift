import XCTest
@testable import AgentDeck

/// The two-second scan reads only what a transcript gained since the last scan. Whatever the
/// chunks, the result must equal one read of the whole file.
final class TranscriptTailTests: XCTestCase {
    private var path = ""

    override func setUp() {
        path = NSTemporaryDirectory() + "agentdeck-tail-\(UUID().uuidString).jsonl"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: path)
    }

    private func records() -> [[String: Any]] {
        var out: [[String: Any]] = [
            ["type": "ai-title", "aiTitle": "Fix the build"],
            ["type": "permission-mode", "permissionMode": "auto"],
            ["type": "user", "uuid": "u1", "timestamp": "2026-12-03T10:00:00.000Z", "gitBranch": "main", "message": ["content": "start"]],
        ]
        for i in 0..<12 {
            out.append(["type": "assistant", "uuid": "a\(i)", "timestamp": "2026-12-03T10:0\(i % 10):00.000Z", "effort": "high",
                        "message": ["model": "claude-opus-5-5", "usage": ["input_tokens": 10, "cache_read_input_tokens": 1000 * i],
                                    "content": [["type": "text", "text": "step \(i)"],
                                                ["type": "tool_use", "id": "t\(i)", "name": "Bash", "input": ["command": "ls \(i)"]]]]])
            out.append(["type": "user", "uuid": "r\(i)", "timestamp": "2026-12-03T10:00:00.000Z",
                        "message": ["content": [["type": "tool_result", "tool_use_id": "t\(i)", "is_error": i % 3 == 0, "content": "x"]]]])
        }
        out.append(["type": "assistant", "uuid": "q", "message": ["model": "claude-opus-5-5", "content": [
            ["type": "tool_use", "id": "ask", "name": "AskUserQuestion",
             "input": ["questions": [["question": "Which?", "header": "Pick", "options": [["label": "A"], ["label": "B"]]]]]]]]])
        out.append(["type": "api-request-blob", "blob": String(repeating: "z", count: 5000)])
        out.append(["type": "system", "subtype": "compact_boundary", "uuid": "c", "compactMetadata": ["trigger": "manual"]])
        out.append(["type": "user", "uuid": "s", "isCompactSummary": true, "message": ["content": "summary"]])
        return out
    }

    private func text(_ records: [[String: Any]]) -> Data {
        records.reduce(into: Data()) { data, record in
            data.append(try! JSONSerialization.data(withJSONObject: record))
            data.append(0x0A)
        }
    }

    func testAppendsInAnyChunksMatchOneFullRead() throws {
        let whole = text(records())
        for step in [1, 7, 113, 997, whole.count] {
            let scanner = SessionScanner()
            FileManager.default.createFile(atPath: path, contents: Data())
            var written = 0
            var last = TranscriptInfo()
            while written < whole.count {
                let next = min(whole.count, written + step)
                let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
                handle.seekToEndOfFile()
                handle.write(whole[written..<next])
                handle.closeFile()
                written = next
                last = scanner.readInfo(path)
            }
            let full = SessionScanner().parse(path: path, size: UInt64(whole.count), window: 4 << 20)
            XCTAssertEqual(last, full, "chunks of \(step) bytes")
            XCTAssertEqual(last.title, "Fix the build")
            XCTAssertEqual(last.contextTokens, 11_010)
            XCTAssertNotNil(last.question)
            XCTAssertEqual(last.feed.filter(\.failed).count, 4)
        }
    }

    func testAnsweredQuestionClearsAcrossReads() throws {
        let scanner = SessionScanner()
        try text(records()).write(to: URL(fileURLWithPath: path))
        XCTAssertNotNil(scanner.readInfo(path).question)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        handle.seekToEndOfFile()
        handle.write(text([["type": "user", "uuid": "ans", "message": ["content": [["type": "tool_result", "tool_use_id": "ask", "content": "A"]]]]]))
        handle.closeFile()
        XCTAssertNil(scanner.readInfo(path).question)
    }

    func testRewrittenShorterFileIsReadAgain() throws {
        let scanner = SessionScanner()
        try text(records()).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(scanner.readInfo(path).title, "Fix the build")
        try text([["type": "ai-title", "aiTitle": "New chat"]]).write(to: URL(fileURLWithPath: path))
        let fresh = scanner.readInfo(path)
        XCTAssertEqual(fresh.title, "New chat")
        XCTAssertTrue(fresh.feed.isEmpty)
    }

    func testLongChatsKeepTheLast160FeedItemsAndTheirFailures() throws {
        var many: [[String: Any]] = []
        for i in 0..<900 {
            many.append(["type": "assistant", "uuid": "a\(i)", "message": ["model": "m", "content": [
                ["type": "tool_use", "id": "t\(i)", "name": "Read", "input": ["file_path": "/f\(i)"]]]]])
        }
        many.append(["type": "user", "uuid": "late", "message": ["content": [["type": "tool_result", "tool_use_id": "t899", "is_error": true]]]])
        let scanner = SessionScanner()
        FileManager.default.createFile(atPath: path, contents: Data())
        for chunk in stride(from: 0, to: many.count, by: 50) {
            let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
            handle.seekToEndOfFile()
            handle.write(text(Array(many[chunk..<min(many.count, chunk + 50)])))
            handle.closeFile()
            _ = scanner.readInfo(path)
        }
        let info = scanner.readInfo(path)
        XCTAssertEqual(info.feed.count, 160)
        XCTAssertEqual(info.feed.last?.failed, true, "a failure still marks its row after the feed was trimmed")
        let size = UInt64((try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0)
        XCTAssertEqual(info, SessionScanner().parse(path: path, size: size, window: 4 << 20))
    }
}
