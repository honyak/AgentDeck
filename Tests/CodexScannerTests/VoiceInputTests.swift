import XCTest
import SwiftUI
@testable import AgentDeck

final class VoiceInputTests: XCTestCase {
    func testSpokenTextFollowsTypedTextWithOneSpace() {
        XCTAssertEqual(VoiceInput.compose(base: "", spoken: "fix the build"), "fix the build")
        XCTAssertEqual(VoiceInput.compose(base: "Look at", spoken: "the tests"), "Look at the tests")
        XCTAssertEqual(VoiceInput.compose(base: "Look at ", spoken: "the tests"), "Look at the tests")
        XCTAssertEqual(VoiceInput.compose(base: "First line\n", spoken: "second"), "First line\nsecond")
    }

    func testSilenceLeavesTheFieldAlone() {
        XCTAssertEqual(VoiceInput.compose(base: "draft", spoken: ""), "draft")
        XCTAssertEqual(VoiceInput.compose(base: "draft", spoken: "  "), "draft")
    }

    /// With no usage strings, starting always stops at the first check, before any
    /// permission prompt or the microphone.
    @MainActor
    func testClickTakesEffectAtOnceAndStopCancelsAStartInProgress() async {
        let voice = VoiceInput.shared
        let realInfo = VoiceInput.bundleInfo
        VoiceInput.bundleInfo = { [:] }
        defer { VoiceInput.bundleInfo = realInfo }
        var text = "draft"
        let field = Binding(get: { text }, set: { text = $0 })

        voice.toggle(key: "a", field: field)
        XCTAssertTrue(voice.isListening("a"), "the button shows STOP before permission is answered")
        voice.stop("a")
        XCTAssertFalse(voice.isListening("a"))
        await Task.yield(); try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(voice.problem, "a run stopped while starting says nothing afterwards")

        voice.toggle(key: "b", field: field)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(voice.isListening("b"))
        XCTAssertEqual(voice.problem?.key, "b")
        XCTAssertEqual(text, "draft", "a failed start leaves the field alone")
        voice.problem = nil
    }

    /// The exact results the on-device recogniser gave for spoken clips with pauses
    /// (macOS 26.7): after a pause the next phrase starts again from nothing.
    func testAPauseDoesNotLoseWhatWasSaidBefore() {
        var spoken = SpokenText()
        let results: [(String, SpokenText.Span?)] = [
            ("Please", nil), ("Please run", nil), ("Please run the test", nil),
            ("Please run the tests and fix whatever fails", nil),
            ("Please run the tests and fix whatever fails", .init(start: 0.12, end: 2.6)),
            ("Then", nil), ("Then tell me what changed", nil),
            ("Then tell me what changed in the scan", .init(start: 5.55, end: 7.4)),
        ]
        var last = ""
        for (text, span) in results { last = spoken.heard(text, span: span) }
        XCTAssertEqual(last, "Please run the tests and fix whatever fails. Then tell me what changed in the scan")
    }

    /// Word by word with long gaps: the last word arrived already settled, as the final result.
    func testASettledPhraseSaidLaterIsANewPhrase() {
        var spoken = SpokenText()
        let results: [(String, SpokenText.Span?)] = [
            ("Open", nil), ("Open", .init(start: 0.21, end: 0.6)),
            ("Scan", nil), ("Scanner", nil), ("Scanner", .init(start: 2.64, end: 3.2)),
            ("File", .init(start: 7.44, end: 7.9)),
        ]
        var last = ""
        for (text, span) in results { last = spoken.heard(text, span: span) }
        XCTAssertEqual(last, "Open scanner file")
    }

    func testRevisionsOfOnePhraseReplaceEachOther() {
        var spoken = SpokenText()
        _ = spoken.heard("Please run the test", span: nil)
        XCTAssertEqual(spoken.heard("Please run the tests", span: nil), "Please run the tests")
        XCTAssertEqual(spoken.heard("Please run the tests", span: .init(start: 0.1, end: 1.2)), "Please run the tests")
        // The same words settled again with other wording are a revision, not a new phrase.
        XCTAssertEqual(spoken.heard("Please run all the tests", span: .init(start: 0.1, end: 1.4)), "Please run all the tests")
    }

    func testPhrasesJoin() {
        XCTAssertEqual(SpokenText.join("Fix it.", "Then ship"), "Fix it. Then ship")
        XCTAssertEqual(SpokenText.join("Fix the build", "Then ship", sentence: true), "Fix the build. Then ship")
        XCTAssertEqual(SpokenText.join("Open", "The file", sentence: false), "Open the file")
        XCTAssertEqual(SpokenText.join("Open", "I think", sentence: false), "Open I think")
        XCTAssertEqual(SpokenText.join("Open", "AGENTS.md", sentence: false), "Open AGENTS.md")
        XCTAssertEqual(SpokenText.join("Fix it,", "Then ship", sentence: false), "Fix it, then ship")
    }

    func testSpeechGoesInAtTheCursor() {
        // Mid-sentence: lower case, one space either side.
        let mid = VoiceInput.insert("Scanner", before: "Fix the ", after: "build please")
        XCTAssertEqual(mid.text, "Fix the scanner build please")
        XCTAssertEqual(mid.cursor, ("Fix the scanner" as NSString).length)
        // No space typed before the cursor, and punctuation after it.
        XCTAssertEqual(VoiceInput.insert("Then ship", before: "Fix it.", after: "").text, "Fix it. Then ship")
        XCTAssertEqual(VoiceInput.insert("Now", before: "Fix it", after: ", please").text, "Fix it now, please")
        // At the very start, as said.
        XCTAssertEqual(VoiceInput.insert("Please", before: "", after: "fix it").text, "Please fix it")
        // Nothing heard yet: the field is as it was, cursor where it was.
        let none = VoiceInput.insert("", before: "Fix ", after: "it")
        XCTAssertEqual(none.text, "Fix it")
        XCTAssertEqual(none.cursor, 4)
        // "I" and names keep their capitals.
        XCTAssertEqual(VoiceInput.insert("I think", before: "Fix it", after: "").text, "Fix it I think")
        XCTAssertEqual(VoiceInput.insert("AgentDeck", before: "Open", after: "").text, "Open AgentDeck")
        // After a line break, a new sentence.
        XCTAssertEqual(VoiceInput.insert("Then ship", before: "Fix it\n", after: "").text, "Fix it\nThen ship")
    }
}
