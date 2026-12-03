import XCTest
@testable import AgentDeck

/// With no AgentDeck window in view, scans that change nothing worth noticing wait for the next catch-up.
final class BackgroundPacingTests: XCTestCase {
    func testHoldsOnlyQuietUnseenScansWithinTheInterval() {
        let key = ["a|working||chat|title|0|1|ttys001"]
        XCTAssertTrue(SessionStore.mayHold(key: key, lastKey: key, since: 2, seen: false))
        XCTAssertFalse(SessionStore.mayHold(key: key, lastKey: key, since: 2, seen: true), "a visible window stays live")
        XCTAssertFalse(SessionStore.mayHold(key: key, lastKey: key, since: SessionStore.backgroundInterval, seen: false),
                       "catch-up is due")
        XCTAssertFalse(SessionStore.mayHold(key: ["a|idle||chat|title|0|1|ttys001"], lastKey: key, since: 2, seen: false))
    }

    func testTheKeyChangesForWhatMattersAndNotForProgress() {
        let base = DeckDemo.sessions[0]
        let key = SessionStore.noticeKey([base])

        var progress = base
        progress.info.feed.append(FeedItem(id: "new", kind: .assistant, title: "", text: "more", time: Date()))
        progress.info.contextTokens = (base.info.contextTokens ?? 0) + 5_000
        progress.usage.perMinuteOutput[59] += 900
        XCTAssertEqual(SessionStore.noticeKey([progress]), key, "progress alone can wait")

        var asked = base
        asked.info.question = PendingQuestion(toolUseId: "ask-1", items: [])
        XCTAssertNotEqual(SessionStore.noticeKey([asked]), key, "a question is shown at once")

        var renamed = base
        renamed.name = "renamed"
        XCTAssertNotEqual(SessionStore.noticeKey([renamed]), key)

        XCTAssertNotEqual(SessionStore.noticeKey(Array(DeckDemo.sessions.prefix(2))), key, "a new chat is shown at once")
    }
}
