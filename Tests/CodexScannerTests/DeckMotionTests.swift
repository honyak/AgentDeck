import XCTest
@testable import AgentDeck

final class DeckMotionTests: XCTestCase {
    func testFirstFrameStartsAtSpeedAndLaterChangesEaseIn() {
        let motion = DeckMotion()
        let start = Date()
        motion.advance(to: start, speed: 20, storm: 0.5)
        XCTAssertEqual(motion.speed, 20)                       // opening the Deck does not replay a departure
        XCTAssertEqual(motion.storm, 0.5)
        XCTAssertEqual(motion.phase, 0)

        var last = motion.speed
        for frame in 1...120 {
            motion.advance(to: start.addingTimeInterval(Double(frame) / 60), speed: 44, storm: 1)
            XCTAssertGreaterThanOrEqual(motion.speed, last)    // never overshoots or steps back
            XCTAssertLessThan(motion.speed - last, 0.5, "speed must not lurch between frames")
            last = motion.speed
        }
        XCTAssertGreaterThan(motion.speed, 32)                 // most of the way there after two seconds
        XCTAssertLessThan(motion.speed, 44)
        XCTAssertGreaterThan(motion.storm, 0.5)
        XCTAssertLessThan(motion.storm, 1)
        XCTAssertGreaterThan(motion.phase, 40)
    }

    func testEasingArrivesSoACalmSeaCostsNothing() {
        let motion = DeckMotion()
        let start = Date()
        motion.advance(to: start, speed: 44, storm: 1)
        for frame in 1...(60 * 60) { motion.advance(to: start.addingTimeInterval(Double(frame) / 60), speed: 0, storm: 0) }
        XCTAssertEqual(motion.speed, 0)
        XCTAssertEqual(motion.storm, 0)
    }

    func testAStreakOfFoamKeepsItsSwayWhenTheWakeWraps() {
        // Just before the wake has run twelve pixels a streak is at place 2; just after, the
        // same streak is at place 3. It must be the same streak both times.
        XCTAssertEqual(DeckPainter.foamStreak(place: 2, phase: 35.99), DeckPainter.foamStreak(place: 3, phase: 36.01))
        XCTAssertNotEqual(DeckPainter.foamStreak(place: 2, phase: 35.99), DeckPainter.foamStreak(place: 3, phase: 35.99))
    }

    func testALongGapBetweenFramesDoesNotThrowTheSeaForward() {
        let motion = DeckMotion()
        let start = Date()
        motion.advance(to: start, speed: 44, storm: 0)
        motion.advance(to: start.addingTimeInterval(3_600), speed: 44, storm: 0)   // the Mac slept
        XCTAssertLessThanOrEqual(motion.phase, 22)
    }

    func testTheCatGlidesAndCanStillBeClicked() {
        let layout = DeckLayout(size: CGSize(width: 1000, height: 600), ids: ["a", "b", "c"])
        var previous = layout.cat(at: 0)
        for frame in 1...(64 * 60) {
            let t = Double(frame) / 60
            guard let now = layout.cat(at: t), let before = previous else { return XCTFail("the cat is always aboard") }
            if now.walking && before.walking && now.facingRight == before.facingRight {
                XCTAssertLessThan(abs(now.x - before.x), 0.4, "a jump at t=\(t)")
            }
            let centre = CGPoint(x: (now.x + 6) * Double(layout.scale), y: Double(now.y + 2) * Double(layout.scale))
            XCTAssertTrue(layout.hitsCat(centre, t: t))
            previous = now
        }
        // Keeping watch, it sits still on that desk.
        XCTAssertEqual(layout.cat(at: 3, keeping: "b")?.x, layout.cat(at: 40, keeping: "b")?.x)
        XCTAssertEqual(layout.cat(at: 3, keeping: "b")?.walking, false)
    }
}
