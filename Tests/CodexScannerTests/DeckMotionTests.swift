import XCTest
import SwiftUI
import AppKit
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

    func testThemesAreDistinctAndFallBackToTheFirst() {
        XCTAssertEqual(Set(DeckPalette.all.map(\.id)).count, DeckPalette.all.count)
        XCTAssertGreaterThanOrEqual(DeckPalette.all.count, 8)
        XCTAssertEqual(DeckPalette.named("no such theme").id, "classic")
        // The first themes keep the water they always had: their two middle shades.
        let classic = DeckPalette.named("classic")
        XCTAssertEqual(classic.sea, classic[1])
        XCTAssertEqual(classic.crest, classic[2])
        XCTAssertTrue(DeckPalette.named("night").dark)
        XCTAssertNotEqual(DeckPalette.named("tropic").sea, DeckPalette.named("tropic")[1])
    }

    func testTheBellWheelAndWaterDoNotOverlap() {
        let layout = DeckLayout(size: CGSize(width: 900, height: 600), ids: ["a", "b", "c", "d", "e", "f"])
        let s = layout.scale
        let bell = CGPoint(x: CGFloat(layout.bell.x + 4) * s, y: CGFloat(layout.bell.y + 3) * s)
        XCTAssertTrue(layout.hitsBell(bell))
        XCTAssertFalse(layout.hitsHelm(bell))
        XCTAssertFalse(layout.isWater(bell))
        XCTAssertNil(layout.cell(at: bell))
        let wheel = CGPoint(x: CGFloat(layout.hullL + 15) * s, y: CGFloat(layout.hullTop + layout.hullBottom) / 2 * s)
        XCTAssertTrue(layout.hitsHelm(wheel))
        XCTAssertFalse(layout.hitsBell(wheel))
        XCTAssertTrue(layout.isWater(CGPoint(x: 3, y: 3)))
        XCTAssertFalse(layout.isWater(CGPoint(x: CGFloat(layout.cells[0].x + 20) * s, y: CGFloat(layout.cells[0].deskY) * s)))
        // The whale passes for the first 45% of each 55 seconds, and can only be poked then.
        XCTAssertNotNil(layout.whale(at: 5))
        XCTAssertNil(layout.whale(at: 40))
        let place = layout.whale(at: 5)!
        XCTAssertTrue(layout.hitsWhale(CGPoint(x: CGFloat(place.x + 8) * s, y: CGFloat(place.y + 2) * s), t: 5))
        XCTAssertFalse(layout.hitsWhale(CGPoint(x: CGFloat(place.x + 8) * s, y: CGFloat(place.y + 2) * s), t: 40))
    }

    func testTheBellMovesOnEvenWhenAnOpenedReplyLeavesTheList() {
        // N1, N2 need you; U1, U2 are unopened. Opening one takes it off the list.
        var order = ["N1", "N2", "U1", "U2"], previous: [String] = [], last: String?
        var called: [String] = []
        for _ in 0..<4 {
            let next = DeckCrew.nextWaiting(order, previous: previous, last: last)!
            called.append(next)
            previous = order
            last = next
            if next.hasPrefix("U") { order.removeAll { $0 == next } }
        }
        XCTAssertEqual(called, ["N1", "N2", "U1", "U2"])
        // Past the end it starts again with whoever is still waiting.
        XCTAssertEqual(DeckCrew.nextWaiting(["N1", "N2"], previous: ["N1", "N2", "U2"], last: "U2"), "N1")
        XCTAssertEqual(DeckCrew.nextWaiting(["N1"], previous: ["N1"], last: "N1"), "N1")
        XCTAssertNil(DeckCrew.nextWaiting([], previous: ["N1"], last: "N1"))
    }

    func testTheDemoCrewsEveryProviderAndTheTopBarCountsThem() {
        let demo = DeckDemo.sessions
        XCTAssertEqual(Set(demo.map(\.provider)), Set(AgentProvider.allCases))
        XCTAssertEqual(demo.first { $0.provider == .lmStudio }?.state, .working)
        // `--render-chat` draws sessions 0 and 1, and `--bridge` marks 5 unread: they stay Claude, Claude, Codex.
        XCTAssertEqual([demo[0], demo[1], demo[5]].map(\.provider), [.claude, .claude, .codex])
        XCTAssertEqual(DeckCrew.providerCounts(demo), "5 CLAUDE · 1 CODEX · 1 LM STUDIO")
        // Without LM Studio aboard the bar reads as it always has.
        XCTAssertEqual(DeckCrew.providerCounts(demo.filter { $0.provider != .lmStudio }), "5 CLAUDE · 1 CODEX")
        XCTAssertEqual(DeckCrew.providerCounts([]), "0 CLAUDE · 0 CODEX")
    }

    func testSevenStationsEachHaveTheirOwnPlaceOnDeck() {
        let demo = DeckDemo.sessions
        for size in [CGSize(width: 900, height: 600), CGSize(width: 1200, height: 800)] {
            let crew = DeckCrew.sessions(demo, size: size)
            XCTAssertEqual(crew.count, 7, "every demo station fits at \(size)")
            let layout = DeckLayout(size: size, ids: crew.map(\.id))
            for cell in layout.cells {
                let middle = CGPoint(x: CGFloat(cell.x + cell.w / 2) * layout.scale, y: CGFloat(cell.deskY) * layout.scale)
                XCTAssertEqual(layout.cell(at: middle), cell.id)
                XCTAssertLessThanOrEqual(CGFloat(layout.hullR + DeckLayout.bowLen + 6) * layout.scale, size.width)
                XCTAssertLessThanOrEqual(CGFloat(layout.hullBottom + 8) * layout.scale, size.height)
            }
        }
        // A small window shows fewer, but whoever is working or needs you comes first.
        let small = DeckCrew.sessions(demo, size: CGSize(width: 420, height: 300))
        XCTAssertFalse(small.isEmpty)
        XCTAssertTrue(small.contains { $0.state == .needsYou })
    }

    func testTheBridgeSaysWhatLMStudiosServerIsDoing() {
        var status = LMStudioStatus(installed: true)
        XCTAssertEqual(DeckBridge.lmStudioState(status), "APP CLOSED")
        status.appRunning = true
        XCTAssertEqual(DeckBridge.lmStudioState(status), "SERVER OFF")
        status.serverRunning = true
        XCTAssertEqual(DeckBridge.lmStudioState(status), "SERVER ON")
        status.port = 1234
        status.loadedModels = ["qwen/qwen3-coder-next"]
        XCTAssertEqual(DeckBridge.lmStudioState(status), "SERVER ON · 1234 · qwen3-coder-next")
        status.loadedModels.append("openai/gpt-oss-120b")
        XCTAssertEqual(DeckBridge.lmStudioState(status), "SERVER ON · 1234 · qwen3-coder-next +1")
        // A server left running headless still reads as on.
        status.appRunning = false
        XCTAssertTrue(DeckBridge.lmStudioState(status).hasPrefix("SERVER ON"))
    }

    func testEveryThemeShowsItsFoamAndDarkensWithItsShadow() {
        func light(_ color: Color) -> Double {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            return 0.2126 * Double(c.redComponent) + 0.7152 * Double(c.greenComponent) + 0.0722 * Double(c.blueComponent)
        }
        for theme in DeckPalette.all {
            XCTAssertGreaterThan(abs(light(theme.foam) - light(theme.sea)), 0.25, "\(theme.id): foam is lost on the water")
            XCTAssertLessThanOrEqual(light(theme.shadow), light(theme.sea), "\(theme.id): the shadow would lighten the water")
        }
    }

    func testADarkThemeKeepsDarkOutlinesAndGivesPanelsLightText() {
        func light(_ color: Color) -> Double {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            return 0.2126 * Double(c.redComponent) + 0.7152 * Double(c.greenComponent) + 0.0722 * Double(c.blueComponent)
        }
        let night = DeckPalette.midnight
        XCTAssertEqual(DeckPalette.named("night"), night)
        XCTAssertTrue(night.dark)
        // Sprites: outline darkest, faces lightest, as on every other theme.
        XCTAssertLessThan(light(night[0]), light(night[3]))
        // The boards are dark, and what is drawn straight on them is light enough to see.
        XCTAssertLessThan(light(night.deck), 0.2)
        XCTAssertGreaterThan(light(night.mark) - light(night.deck), 0.5)
        XCTAssertGreaterThan(light(night.mark) - light(night.sea), 0.5)
        XCTAssertGreaterThan(light(night.seam), light(night.deck))
        // A shadow on the boards is darker than they are, and rain can be seen against deck and water alike.
        XCTAssertLessThan(light(night.boardShadow), light(night.deck))
        XCTAssertGreaterThan(light(night.rain) - light(night.deck), 0.3)
        XCTAssertGreaterThan(light(night.rain) - light(night.sea), 0.3)
        XCTAssertGreaterThan(light(night.sky), light(night.sea))        // a storm greys the night rather than blacking it out
        // Following the Mac only ever swaps in Midnight, and only while it is dark.
        XCTAssertEqual(DeckPalette.showing(chosen: "tropic", followSystem: true, systemDark: true).id, "night")
        XCTAssertEqual(DeckPalette.showing(chosen: "tropic", followSystem: true, systemDark: false).id, "tropic")
        XCTAssertEqual(DeckPalette.showing(chosen: "tropic", followSystem: false, systemDark: true).id, "tropic")
        // Panels and cards: light text on dark paper.
        XCTAssertGreaterThan(light(night.ui[0]) - light(night.ui[3]), 0.6)
        XCTAssertEqual(night.ui.ui, night.ui)
        // Light themes are untouched by the split: their boards, marks and panels are their shades.
        for theme in DeckPalette.all where !theme.dark {
            XCTAssertEqual(theme.deck, theme[3]); XCTAssertEqual(theme.seam, theme[2])
            XCTAssertEqual(theme.rail, theme[1]); XCTAssertEqual(theme.mark, theme[0])
            XCTAssertEqual(theme.ui, theme)
            XCTAssertEqual(theme.rain, theme.crest); XCTAssertEqual(theme.boardShadow, theme[2]); XCTAssertEqual(theme.sky, theme[0])
        }
    }
}
