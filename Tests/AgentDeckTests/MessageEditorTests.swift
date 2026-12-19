import XCTest
import SwiftUI
@testable import AgentDeck

@MainActor
final class MessageEditorTests: XCTestCase {
    private func box(_ text: String, width: CGFloat = 300, maxLines: Int = 6) -> MessageScrollView {
        let scroll = MessageScrollView()
        scroll.maxLines = maxLines
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 20)
        scroll.textView.string = text
        scroll.layoutSubtreeIfNeeded()
        scroll.refit()
        return scroll
    }

    private let sentence = "The quick brown fox jumps over the lazy dog and keeps on running. "

    func testAnEmptyBoxIsOneLineHigh() {
        let scroll = box("")
        XCTAssertEqual(scroll.fittedHeight, scroll.lineHeight)
    }

    func testTheBoxGrowsWithItsTextUpToTheLineLimit() {
        let short = box(sentence)
        let line = short.lineHeight
        XCTAssertGreaterThan(short.fittedHeight, line, "a sentence wraps at this width")
        XCTAssertLessThan(short.fittedHeight, line * 6)

        let long = box(String(repeating: sentence, count: 40))
        XCTAssertEqual(long.fittedHeight, line * 6, "whole lines, so the last one shown is not cut through")
    }

    func testTextPastTheLimitIsStillThereToScrollTo() {
        let scroll = box(String(repeating: sentence, count: 40))
        XCTAssertGreaterThan(scroll.textView.frame.height, scroll.fittedHeight * 3)
        scroll.textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 0.5)
        scroll.textView.scrollRangeToVisible(NSRange(location: (scroll.textView.string as NSString).length, length: 0))
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, scroll.fittedHeight)
    }

    func testNewLinesCount() {
        let scroll = box("one\ntwo\nthree")
        XCTAssertEqual(scroll.fittedHeight, scroll.lineHeight * 3)
    }

    /// SwiftUI asks for the height at widths it does not then use. Those answers must not
    /// rewrap the message, and must agree with the real layout where it matters.
    func testOtherWidthsAreAnsweredWithoutRewrapping() {
        let scroll = box(String(repeating: sentence, count: 40))
        let full = scroll.fittedHeight
        XCTAssertEqual(scroll.height(atWidth: 120), full)
        XCTAssertEqual(scroll.height(atWidth: 900), full)
        XCTAssertEqual(scroll.textView.frame.width, 300, accuracy: 0.5)

        let short = box("Run the tests")
        XCTAssertEqual(short.height(atWidth: 900), short.lineHeight)
        XCTAssertGreaterThan(short.height(atWidth: 30), short.lineHeight)
    }

    func testPlainTextOnlyAndNothingRewrittenAsTyped() {
        let view = MessageTextView()
        XCTAssertFalse(view.isRichText)
        XCTAssertFalse(view.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(view.isAutomaticDashSubstitutionEnabled)
        XCTAssertFalse(view.isAutomaticTextReplacementEnabled)
        XCTAssertTrue(view.acceptableDragTypes.isEmpty, "dropped files go through the name check, not straight into the text")
    }

    // MARK: - In a window, behind SwiftUI

    @Observable
    final class Draft {
        var text = ""
        var sent: [String] = []
    }

    private struct Host: View {
        let draft: Draft
        var body: some View {
            MessageEditor(text: Binding(get: { draft.text }, set: { draft.text = $0 }), placeholder: "Message",
                          maxLines: 4, onSubmit: { draft.sent.append(draft.text) })
                .dictation(key: "test-box", text: Binding(get: { draft.text }, set: { draft.text = $0 }))
                .frame(width: 320)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func hosted(_ draft: Draft) -> (NSWindow, MessageScrollView) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: Host(draft: draft))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        settle(host)
        func find(_ view: NSView) -> MessageScrollView? {
            (view as? MessageScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        return (window, find(host)!)
    }

    private func settle(_ view: NSView?) {
        for _ in 0..<4 {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            view?.layoutSubtreeIfNeeded()
        }
    }

    func testTypingReachesTheDraftAndTheBoxGrowsThenStops() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        XCTAssertEqual(scroll.frame.height, scroll.lineHeight, accuracy: 0.5)
        window.makeFirstResponder(scroll.textView)

        scroll.textView.insertText(sentence, replacementRange: scroll.textView.selectedRange())
        settle(window.contentView)
        XCTAssertEqual(draft.text, sentence)
        XCTAssertEqual(scroll.frame.height, scroll.lineHeight * 2, accuracy: 0.5)

        scroll.textView.insertText(String(repeating: sentence, count: 30), replacementRange: scroll.textView.selectedRange())
        settle(window.contentView)
        XCTAssertEqual(scroll.frame.height, scroll.lineHeight * 4, accuracy: 0.5)
        XCTAssertEqual(scroll.textView.string, draft.text)
    }

    func testADraftChangedElsewhereShowsInTheBox() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        draft.text = "From a dropped file "
        settle(window.contentView)
        XCTAssertEqual(scroll.textView.string, "From a dropped file ")
        draft.text = ""
        settle(window.contentView)
        XCTAssertEqual(scroll.textView.string, "")
        XCTAssertEqual(scroll.frame.height, scroll.lineHeight, accuracy: 0.5)
    }

    /// Undo steps belong to the text they were made in. Once the draft is replaced from
    /// outside, undoing must not reach back into the old text.
    func testUndoDoesNotReachPastADraftReplacedElsewhere() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText("hello world", replacementRange: view.selectedRange())
        settle(window.contentView)
        XCTAssertTrue(view.undoManager?.canUndo ?? false)

        draft.text = ""
        settle(window.contentView)
        XCTAssertFalse(view.undoManager?.canUndo ?? true, "sent and cleared: nothing left to undo")

        draft.text = "Another chat's draft, rather longer than the first"
        settle(window.contentView)
        view.setSelectedRange(NSRange(location: 0, length: 7))
        view.insertText("XYZ", replacementRange: view.selectedRange())
        settle(window.contentView)
        draft.text = "A third draft"
        settle(window.contentView)
        view.undoManager?.undo()
        settle(window.contentView)
        XCTAssertEqual(view.string, "A third draft")
        XCTAssertEqual(draft.text, "A third draft")
    }

    func testTypingStillUndoes() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText("hello", replacementRange: view.selectedRange())
        settle(window.contentView)
        view.undoManager?.undo()
        settle(window.contentView)
        XCTAssertEqual(draft.text, "")
    }

    /// A keystroke and a clear in the same pass of the run loop: the clear wins.
    func testAClearStraightAfterAKeystrokeIsNotMistakenForAStaleValue() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText("x", replacementRange: view.selectedRange())
        draft.text = ""
        settle(window.contentView)
        XCTAssertEqual(view.string, "")
    }

    func testReturnSendsAndOptionReturnStartsANewLine() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        window.makeFirstResponder(scroll.textView)
        scroll.textView.insertText("one", replacementRange: scroll.textView.selectedRange())
        scroll.textView.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        scroll.textView.insertText("two", replacementRange: scroll.textView.selectedRange())
        settle(window.contentView)
        XCTAssertEqual(draft.text, "one\ntwo")
        XCTAssertTrue(draft.sent.isEmpty)
        scroll.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(draft.sent, ["one\ntwo"])
        XCTAssertEqual(draft.text, "one\ntwo", "Return does not also type a new line")
    }

    /// Dictation writes the draft and then puts the cursor, and the sound bar, after the words.
    func testSpeechGoesInAtTheCursorOfTheBox() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText("Look at tests", replacementRange: view.selectedRange())
        settle(window.contentView)
        view.setSelectedRange(NSRange(location: 7, length: 0))

        let voice = VoiceInput.shared
        VoiceInput.skipMicrophoneForTesting = true
        defer { VoiceInput.skipMicrophoneForTesting = false; voice.stop() }
        voice.toggle(key: "test-box", field: Binding(get: { draft.text }, set: { draft.text = $0 }), editor: view)
        voice.heardForTesting("The failing")
        settle(window.contentView)

        XCTAssertEqual(draft.text, "Look at the failing tests")
        XCTAssertEqual(view.string, "Look at the failing tests")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 19, length: 0))
        XCTAssertNotNil(voice.caret, "the sound bar stands at the cursor")
        XCTAssertTrue(voice.isListening("test-box"))
    }

    private func space(_ type: NSEvent.EventType, repeating: Bool = false, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeating, keyCode: 49)!
    }

    func testATapOfSpaceTypesASpace() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText("one", replacementRange: view.selectedRange())
        settle(window.contentView)
        view.keyDown(with: space(.keyDown, in: window))
        view.keyUp(with: space(.keyUp, in: window))
        settle(window.contentView)
        XCTAssertEqual(draft.text, "one ")
        XCTAssertFalse(VoiceInput.shared.isListening("test-box"))
    }

    /// Held until the keyboard repeats, Space takes back the space it typed and listens
    /// until it is let go.
    func testHoldingSpaceListensAndLettingGoStops() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText("one", replacementRange: view.selectedRange())
        settle(window.contentView)

        let voice = VoiceInput.shared
        VoiceInput.skipMicrophoneForTesting = true
        defer { VoiceInput.skipMicrophoneForTesting = false; voice.stop() }
        view.keyDown(with: space(.keyDown, in: window))
        settle(window.contentView)
        XCTAssertEqual(draft.text, "one ")
        view.keyDown(with: space(.keyDown, repeating: true, in: window))
        view.keyDown(with: space(.keyDown, repeating: true, in: window))
        settle(window.contentView)
        XCTAssertTrue(voice.isListening("test-box"))
        XCTAssertEqual(draft.text, "one", "the space the hold began with is taken back")
        XCTAssertEqual(view.string, "one")

        voice.heardForTesting("Two")
        settle(window.contentView)
        XCTAssertEqual(view.string, "one two")

        view.keyUp(with: space(.keyUp, in: window))
        settle(window.contentView)
        XCTAssertFalse(voice.isListening("test-box"))
        XCTAssertEqual(draft.text, "one two", "what was heard stays")
    }

    /// Words heard into a message longer than the box stay in view.
    func testSpeechAtTheEndOfALongMessageScrollsIntoView() {
        let draft = Draft()
        let (window, scroll) = hosted(draft)
        let view = scroll.textView
        window.makeFirstResponder(view)
        view.insertText(String(repeating: sentence, count: 30), replacementRange: view.selectedRange())
        settle(window.contentView)
        view.scrollRangeToVisible(NSRange(location: 0, length: 0))
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        scroll.contentView.scroll(to: .zero)

        let voice = VoiceInput.shared
        VoiceInput.skipMicrophoneForTesting = true
        defer { VoiceInput.skipMicrophoneForTesting = false; voice.stop() }
        voice.toggle(key: "test-box", field: Binding(get: { draft.text }, set: { draft.text = $0 }), editor: view)
        voice.heardForTesting("And then stop")
        settle(window.contentView)

        XCTAssertTrue(draft.text.hasSuffix("running. And then stop"))
        let caret = try? XCTUnwrap(voice.caret)
        XCTAssertNotNil(caret)
        if let caret {
            XCTAssertGreaterThanOrEqual(caret.minY, -0.5)
            XCTAssertLessThanOrEqual(caret.maxY, scroll.frame.height + 0.5, "the sound bar is inside the box")
        }
    }
}
