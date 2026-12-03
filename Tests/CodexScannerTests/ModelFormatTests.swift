import XCTest
import SwiftUI
@testable import AgentDeck

final class ModelFormatTests: XCTestCase {
    func testClaudeAndCodexNamesAreUnchanged() {
        XCTAssertEqual(Format.modelName("claude-fable-5-2"), "Fable 5.2")
        XCTAssertEqual(Format.modelName("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
        XCTAssertEqual(Format.modelName("claude-opus-4-1"), "Opus 4.1")
        XCTAssertEqual(Format.modelName("gpt-5.1-codex"), "GPT-5.1 Codex")
        XCTAssertEqual(Format.modelName("o3"), "o3")
        XCTAssertEqual(Format.modelName(nil), "—")
    }

    func testLocalModelsDropThePublisherAndKeepTheirSpelling() {
        XCTAssertEqual(Format.modelName("qwen/qwen3-coder-next"), "qwen3-coder-next")
        XCTAssertEqual(Format.modelName("openai/gpt-oss-120b"), "gpt-oss-120b")
        XCTAssertEqual(Format.modelName("minimax/minimax-m2.7"), "minimax-m2.7")
        XCTAssertEqual(Format.modelName("qwen/qwen3-30b-a3b-2507"), "qwen3-30b-a3b-2507")
        XCTAssertEqual(Format.modelName("lmstudio/qwen/qwen3-coder-next"), "qwen3-coder-next")
        XCTAssertEqual(Format.modelName("gpt-oss-20b"), "gpt-oss-20b")
    }

    func testLocalModelsGetTheirOwnColour() {
        let claudeAndCodex: [Color] = ["claude-fable-5-2", "claude-opus-4-1", "claude-sonnet-4-5", "claude-haiku-4-5", "gpt-5", "o3"]
            .map { Format.modelColor($0) }
        for id in ["qwen/qwen3-coder-next", "openai/gpt-oss-120b", "gpt-oss-20b", "minimax/minimax-m2.7"] {
            XCTAssertEqual(Format.modelColor(id), Format.modelColor("qwen/qwen3-30b-a3b-2507"), id)
            XCTAssertFalse(claudeAndCodex.contains(Format.modelColor(id)), id)
        }
        XCTAssertEqual(Format.modelColor("gpt-5"), .teal)
    }

    /// Relative-time texts tick together only if every date sits on a whole second.
    func testWholeSecondDropsTheFractionOnly() {
        let date = Date(timeIntervalSinceReferenceDate: 812_345_678.937)
        XCTAssertEqual(date.wholeSecond.timeIntervalSinceReferenceDate, 812_345_678)
        XCTAssertEqual(date.wholeSecond.wholeSecond, date.wholeSecond)
        let before = Date(timeIntervalSinceReferenceDate: -12.25)
        XCTAssertEqual(before.wholeSecond.timeIntervalSinceReferenceDate, -13)
    }
}
