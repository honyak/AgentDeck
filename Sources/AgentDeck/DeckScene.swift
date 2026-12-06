import SwiftUI

/// Four shades for everything aboard, darkest first, in the manner of an old handheld
/// screen. A theme may also choose the water, the boards and the panels separately, which
/// is what lets a dark theme keep dark outlines and light faces on a dark deck.
struct DeckPalette: Identifiable, Equatable {
    let id: String
    let name: String
    let shades: [Color]
    /// Open water, the swell and crests on it, and foam and glints.
    let sea: Color
    let crest: Color
    let foam: Color
    /// The boards, the seams between them (and shadows cast on them), and the rail.
    let deck: Color
    let seam: Color
    let rail: Color
    /// Ink for anything drawn straight onto the deck or the water with no fill of its own:
    /// gulls, the wheel, the cat, selection marks.
    let mark: Color
    /// The four shades as panels, cards and their text use them: ink first, paper last.
    let panel: [Color]
    /// Panels use the dark control style.
    let dark: Bool
    /// Rain, a shadow lying on the boards, and the haze a storm puts over everything. On a
    /// light theme these are the crest, the seam and the ink; a dark one needs its own, or
    /// rain is lost on dark water and a shadow comes out lighter than the deck.
    var rain: Color
    var boardShadow: Color
    var sky: Color

    /// The ship's shadow on the water.
    var shadow: Color { dark ? .black : shades[0] }

    /// Which theme shows: the one chosen, or Midnight while the Mac is dark and asked to follow it.
    static func showing(chosen: String, followSystem: Bool, systemDark: Bool) -> DeckPalette {
        followSystem && systemDark ? midnight : named(chosen)
    }

    subscript(_ shade: Int) -> Color { shades[min(max(shade, 0), 3)] }

    /// This theme as panels and cards see it. The same as the theme itself unless it is dark.
    var ui: DeckPalette {
        DeckPalette(id: id, name: name, shades: panel, sea: sea, crest: crest, foam: foam, deck: deck, seam: seam,
                    rail: rail, mark: mark, panel: panel, dark: dark, rain: rain, boardShadow: boardShadow, sky: sky)
    }

    private static func colour(_ hex: Int) -> Color {
        Color(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }

    /// `water` is sea, crest, foam. Without it the water takes the two middle shades, as the first themes did.
    private static func make(_ id: String, _ name: String, _ hex: [Int], water: [Int]? = nil) -> DeckPalette {
        let w = water ?? [hex[1], hex[2], hex[3]]
        let shades = hex.map(colour)
        return DeckPalette(id: id, name: name, shades: shades, sea: colour(w[0]), crest: colour(w[1]), foam: colour(w[2]),
                           deck: shades[3], seam: shades[2], rail: shades[1], mark: shades[0], panel: shades, dark: false,
                           rain: colour(w[1]), boardShadow: shades[2], sky: shades[0])
    }

    /// A ship at night: lit faces and desks on dark boards, dark water, dark panels with light text.
    static let midnight = DeckPalette(
        id: "night", name: "Midnight",
        shades: [0x0a0c11, 0x566178, 0x9ba7bf, 0xeef2f9].map(colour),
        sea: colour(0x0b0e14), crest: colour(0x2b3548), foam: colour(0x8c98b0),
        deck: colour(0x1d222c), seam: colour(0x2a313f), rail: colour(0x364057), mark: colour(0xdfe5f0),
        panel: [0xe8ecf4, 0x8d97aa, 0x30384a, 0x151920].map(colour), dark: true,
        // Rain shows pale against the dark, shadows are darker than the boards, and a storm greys the night.
        rain: colour(0x9aa8c4), boardShadow: colour(0x11141a), sky: colour(0x5b6b8a))

    static let all: [DeckPalette] = [
        make("classic", "Classic Green", [0x081820, 0x346856, 0x88c070, 0xe0f8d0]),
        make("harbor", "Harbor Blue", [0x0b1a2e, 0x26466d, 0x6fa8c7, 0xeaf6ff]),
        make("pocket", "Pocket Grey", [0x1e1e1e, 0x5a5a55, 0xa6a69c, 0xe6e6da]),
        make("amber", "Amber", [0x2b1700, 0x7a4a00, 0xe09a1f, 0xffe7a6]),
        // Full colour: a wooden deck on blue water.
        make("tropic", "Tropic", [0x2b1d14, 0x8a5a33, 0xd9b77e, 0xf6e7c4], water: [0x1f8fb0, 0x6fcbe0, 0xffffff]),
        make("daylight", "Daylight", [0x1f2933, 0x6b7785, 0xc9d2dc, 0xfbfcfd], water: [0x8fc3e3, 0x5f9fc8, 0xffffff]),
        make("sunset", "Sunset", [0x2d1b3d, 0x8b3a62, 0xf2a65a, 0xffe8c9], water: [0x4a2f6b, 0xd9647f, 0xffd9a0]),
        midnight,
    ]

    static func named(_ id: String) -> DeckPalette { all.first { $0.id == id } ?? all[0] }
}

/// Where everything sits, in whole "virtual pixels" that are drawn `scale` points wide.
struct DeckLayout {
    struct Cell {
        let id: String
        let x: Int
        let y: Int
        let w: Int

        var deskX: Int { x + (w - 30) / 2 + 3 }
        var deskY: Int { y + 42 }
    }

    static let cellH = 88
    static let helmW = 30
    static let bowLen = 44

    let scale: CGFloat
    let vw: Int
    let vh: Int
    let hullL: Int
    let hullR: Int          // where the straight deck ends and the bow begins
    let hullTop: Int
    let hullBottom: Int
    let cells: [Cell]

    init(size: CGSize, ids: [String]) {
        let n = max(ids.count, 1)
        var best: (s: CGFloat, cols: Int) = (1, 1)
        // The largest pixel size at which every station fits on screen.
        for s in [4, 3.5, 3, 2.5, 2, 1.75, 1.5, 1.25, 1] as [CGFloat] {
            let avail = Int(size.width / s) - 24 - Self.helmW - Self.bowLen
            let cols = min(n, max(1, avail / 88))
            let rows = (n + cols - 1) / cols
            best = (s, cols)
            if avail >= 88, rows * Self.cellH + 40 <= Int(size.height / s) { break }
        }
        scale = best.s
        vw = max(Int(size.width / scale), 120)
        vh = max(Int(size.height / scale), 100)
        let cols = best.cols
        let rows = (n + cols - 1) / cols
        let avail = vw - 24 - Self.helmW - Self.bowLen
        let cellW = min(max(avail / cols, 80), 124)
        let shipW = Self.helmW + cols * cellW + Self.bowLen
        hullL = max(6, (vw - shipW) / 2)
        hullR = hullL + Self.helmW + cols * cellW
        let deckH = rows * Self.cellH + 16
        hullTop = max(4, (vh - deckH) / 2)
        hullBottom = hullTop + deckH
        let left = hullL + Self.helmW, top = hullTop + 8
        cells = ids.enumerated().map { i, id in
            Cell(id: id, x: left + (i % cols) * cellW, y: top + (i / cols) * Self.cellH, w: cellW)
        }
    }

    func cell(at point: CGPoint) -> String? {
        let x = Int(point.x / scale), y = Int(point.y / scale)
        return cells.first { x >= $0.x && x < $0.x + $0.w && y >= $0.y && y < $0.y + Self.cellH }?.id
    }

    struct CatPlace {
        let x: Double
        let y: Int
        let walking: Bool
        let facingRight: Bool
    }

    /// The ship's cat patrols the lower rail and stops for a sit at each end. When someone
    /// is waiting on you it sits on their desk instead, until you answer.
    func cat(at t: Double, keeping watch: String? = nil) -> CatPlace? {
        if let cell = cells.first(where: { $0.id == watch }) {
            return CatPlace(x: Double(cell.deskX), y: cell.deskY - 4, walking: false, facingRight: false)
        }
        let span = hullR - hullL - 50
        guard span > 40 else { return nil }
        let cycle = t.truncatingRemainder(dividingBy: 64) / 64
        let y = hullBottom - 13, left = Double(hullL + 22), reach = Double(span)
        // Eases away from each end and into the next, rather than starting at full pace.
        func eased(_ f: Double) -> Double { f * f * (3 - 2 * f) }
        if cycle < 0.4 { return CatPlace(x: left + eased(cycle / 0.4) * reach, y: y, walking: true, facingRight: true) }
        if cycle < 0.5 { return CatPlace(x: left + reach + 2, y: y, walking: false, facingRight: true) }
        if cycle < 0.9 { return CatPlace(x: left + (1 - eased((cycle - 0.5) / 0.4)) * reach, y: y, walking: true, facingRight: false) }
        return CatPlace(x: left, y: y, walking: false, facingRight: false)
    }

    func hitsCat(_ point: CGPoint, t: Double, keeping watch: String? = nil) -> Bool {
        guard let c = cat(at: t, keeping: watch) else { return false }
        let x = Double(point.x / scale), y = Int(point.y / scale)
        return x >= c.x - 5 && x <= c.x + 17 && y >= c.y - 7 && y <= c.y + 11
    }

    func hitsHelm(_ point: CGPoint) -> Bool {
        let x = Int(point.x / scale), y = Int(point.y / scale), mid = (hullTop + hullBottom) / 2
        return x >= hullL + 3 && x <= hullL + 27 && abs(y - mid) <= 12
    }

    /// The ship's bell hangs by the wheel.
    var bell: (x: Int, y: Int) { (hullL + 10, (hullTop + hullBottom) / 2 - 27) }

    func hitsBell(_ point: CGPoint) -> Bool {
        let x = Int(point.x / scale), y = Int(point.y / scale)
        return x >= bell.x - 3 && x <= bell.x + 12 && y >= bell.y - 3 && y <= bell.y + 11
    }

    /// Where the whale is, if it is passing: about once a minute, in the open water above the ship.
    func whale(at t: Double) -> (x: Double, y: Double)? {
        guard hullTop >= 20 else { return nil }
        let u = t.truncatingRemainder(dividingBy: 55) / 55
        guard u < 0.45 else { return nil }
        return (Double(vw + 20) - u / 0.45 * Double(vw + 60), Double(hullTop / 2 - 1))
    }

    func hitsWhale(_ point: CGPoint, t: Double) -> Bool {
        guard let w = whale(at: t) else { return false }
        let x = Double(point.x / scale), y = Double(point.y / scale)
        return x >= w.x - 3 && x <= w.x + 19 && y >= w.y - 6 && y <= w.y + 8
    }

    /// True over open water, clear of the hull.
    func isWater(_ point: CGPoint) -> Bool {
        let x = Int(point.x / scale), y = Int(point.y / scale)
        guard y >= hullTop - 3, y < hullBottom + 6 else { return true }
        let e = edges(min(max(y, hullTop), hullBottom - 1))
        return x < e.l - 4 || x > e.r + 4
    }

    /// Left and right edge of the deck on row `y`: a rounded stern and a pointed bow.
    func edges(_ y: Int) -> (l: Int, r: Int) {
        let half = Double(hullBottom - hullTop) / 2
        let mid = Double(hullTop) + half
        let d = min(1, abs(Double(y) + 0.5 - mid) / half)
        return (hullL + Int(5 * pow(d, 4)), hullR + Int(Double(Self.bowLen) * (1 - pow(d, 1.7))))
    }
}

/// What carries over from one frame to the next: how far the sea has run, and the speed
/// and weather the scene is easing towards.
final class DeckMotion {
    var phase = 0.0
    var speed = 0.0
    var storm = 0.0
    var last: Date?

    /// The ship gathers and loses way over a couple of seconds, and weather rolls in over
    /// several, so neither one lurches when the numbers behind it change.
    func advance(to date: Date, speed target: Double, storm weather: Double) {
        guard let last else {
            speed = target
            storm = weather
            self.last = date
            return
        }
        let dt = min(0.5, max(0, date.timeIntervalSince(last)))
        speed += (target - speed) * (1 - exp(-dt / 1.8))
        storm += (weather - storm) * (1 - exp(-dt / 4))
        // Easing never quite arrives; close enough is treated as there, so a cleared storm
        // or a ship at anchor stops costing anything.
        if abs(target - speed) < 0.05 { speed = target }
        if abs(weather - storm) < 0.002 { storm = weather }
        phase += speed * dt
        self.last = date
    }
}

/// A touch on the water, for the ring it leaves.
struct DeckRipple: Equatable {
    static let life = 1.4
    let at: CGPoint
    let began: Date
}

/// The ship, drawn fresh each frame from the sessions. Only `DeckMotion` keeps state.
struct DeckCanvas: View {
    let sessions: [AgentSession]
    let layout: DeckLayout
    let palette: DeckPalette
    let date: Date
    let motion: DeckMotion
    var selected: String?
    var hovered: String?
    /// A crew member being carried to another desk, and where the pointer is.
    var lifted: (id: String, at: CGPoint)?
    /// 0 for fair weather up to 1 for a full storm; follows how close you are to a plan limit.
    var storm = 0.0
    var meow = false
    var helmHovered = false
    /// Output tokens a minute across every chat; sets how fast the ship makes way.
    var pace = 0
    /// Percent used of each plan limit, in the order the top bar lists them: one barrel each.
    var rations: [Double] = []
    /// Chats with a finished turn nobody has opened.
    var unread: Set<String> = []
    /// Reduce Motion: nothing travels. The sea, rain and ship hold still and only the
    /// crew's own small animations and the state they show carry on.
    var still = false
    var activityLine = true
    /// When the bell was last rung and the whale last poked, and where the water was touched.
    var rungAt = Date.distantPast
    var splashAt = Date.distantPast
    var ripples: [DeckRipple] = []

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: false) { ctx, size in
            let working = sessions.contains { $0.state == .working }
            // Square root, so one busy agent already moves the ship and ten do not blur it.
            let drive = working ? min(1, (Double(max(pace, 0)) / 20_000).squareRoot()) : 0
            let speed = working ? 8 + 36 * drive : 0
            if still { motion.speed = speed; motion.storm = storm; motion.last = date }
            else { motion.advance(to: date, speed: speed, storm: storm) }
            DeckPainter(ctx: ctx, layout: layout, pal: palette, t: date.timeIntervalSinceReferenceDate,
                        phase: motion.phase, way: min(1, motion.speed / 30), storm: motion.storm, still: still,
                        activityLine: activityLine)
                .paint(sessions: sessions, size: size, selected: selected, hovered: hovered, now: date,
                       lifted: lifted, meow: meow, helmHovered: helmHovered, rations: rations, unread: unread,
                       // The swing dies away over a second and a half.
                       rung: max(0, 1 - date.timeIntervalSince(rungAt) / 1.5),
                       splash: date.timeIntervalSince(splashAt) < 1.3 ? date.timeIntervalSince(splashAt) / 1.3 : nil,
                       ripples: ripples)
        }
    }
}

/// Sprites are whole virtual pixels and stay crisp. Motion is not: anything that travels is
/// placed between pixels and slid there, so it glides instead of stepping a pixel at a time.
/// Only character animation (typing, walking, blinking) keeps its eight-frames-a-second beat.
struct DeckPainter {
    var ctx: GraphicsContext
    let layout: DeckLayout
    let pal: DeckPalette
    let t: Double
    let phase: Double
    /// 0...1: how much way the ship has on. Lengthens and brightens the wake.
    var way = 0.0
    var storm = 0.0
    var still = false
    /// Whether a working station's card carries a third line saying what it is doing.
    var activityLine = true

    /// The clock everything that travels runs on. It stops with Reduce Motion.
    private var glide: Double { still ? 0 : t }

    private var s: CGFloat { layout.scale }
    private var frame: Int { Int(t * 8) }

    // MARK: primitives

    private func snap(_ v: Int) -> CGFloat { (CGFloat(v) * s * 2).rounded() / 2 }

    private func pixelRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect {
        let x0 = snap(x), y0 = snap(y)
        return CGRect(x: x0, y: y0, width: snap(x + w) - x0, height: snap(y + h) - y0)
    }

    private func px(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ shade: Int) {
        guard w > 0, h > 0 else { return }
        ctx.fill(Path(pixelRect(x, y, w, h)), with: .color(tone(shade)))
    }

    /// Shade 4 is ink laid straight on the deck or water; shade 5 is a shadow on the boards.
    /// On a light theme these are shades 0 and 2. On a dark one they are not.
    static let inkMark = 4, boardShadow = 5
    private func tone(_ shade: Int) -> Color {
        shade == Self.inkMark ? pal.mark : shade == Self.boardShadow ? pal.boardShadow : pal[shade]
    }

    /// Rows of "0123" shade digits; anything else is see-through. A silhouette with no fill of
    /// its own passes `ink: inkMark` so that its "0" shows up on a dark deck.
    private func sprite(_ rows: [String], _ x: Int, _ y: Int, flipped: Bool = false, ink: Int = 0) {
        for (r, source) in rows.enumerated() {
            let row = flipped ? String(source.reversed()) : source
            var runStart = 0, runShade = -1, c = 0
            for ch in row.utf8 {
                let digit = (ch >= 48 && ch <= 51) ? Int(ch) - 48 : -1
                // A light silhouette on a dark deck keeps its eye: the lightest shade would vanish into it.
                let shade = digit == 0 ? ink : digit == 3 && ink == Self.inkMark && pal.dark ? 0 : digit
                if shade != runShade {
                    if runShade >= 0 { px(x + runStart, y + r, c - runStart, 1, runShade) }
                    runStart = c
                    runShade = shade
                }
                c += 1
            }
            if runShade >= 0 { px(x + runStart, y + r, c - runStart, 1, runShade) }
        }
    }

    private func outlined(_ x: Int, _ y: Int, _ w: Int, _ h: Int, fill: Int) {
        px(x, y, w, h, 0)
        px(x + 1, y + 1, w - 2, h - 2, fill)
    }

    /// A copy that draws shifted by part of a virtual pixel, in half-point steps.
    private func moved(_ dx: Double, _ dy: Double) -> DeckPainter {
        var copy = self
        copy.ctx.translateBy(x: (CGFloat(dx) * s * 2).rounded() / 2, y: (CGFloat(dy) * s * 2).rounded() / 2)
        return copy
    }

    private func faded(_ opacity: Double) -> DeckPainter {
        var copy = self
        copy.ctx.opacity = ctx.opacity * min(1, max(0, opacity))
        return copy
    }

    /// For a position between pixels: the painter to draw with, and the whole pixel to draw at.
    private func at(_ x: Double, _ y: Double) -> (p: DeckPainter, x: Int, y: Int) {
        let ix = Int(x.rounded(.down)), iy = Int(y.rounded(.down))
        return (moved(x - Double(ix), y - Double(iy)), ix, iy)
    }

    /// A rectangle anywhere, for things that only ever glide: water, foam.
    private func soft(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
        func snap(_ v: Double) -> CGFloat { (CGFloat(v) * s * 2).rounded() / 2 }
        let x0 = snap(x), y0 = snap(y)
        return CGRect(x: x0, y: y0, width: max(0.5, snap(x + w) - x0), height: max(0.5, snap(y + h) - y0))
    }

    private func fill(_ rect: CGRect, _ shade: Int, _ opacity: Double = 1) {
        ctx.fill(Path(rect), with: .color(tone(shade).opacity(min(1, max(0, opacity)))))
    }

    /// Whole pixels of foam: spray thrown up from the water.
    private func spray(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        ctx.fill(Path(pixelRect(x, y, w, h)), with: .color(pal.foam))
    }

    /// Water colours are not among the four shades.
    private func wash(_ rect: CGRect, _ color: Color, _ opacity: Double = 1) {
        ctx.fill(Path(rect), with: .color(color.opacity(min(1, max(0, opacity)))))
    }

    /// -1...1, `hz` times a second. `offset` is a fraction of a cycle.
    private func swing(_ hz: Double, _ offset: Double = 0) -> Double { sin((glide * hz + offset) * 2 * .pi) }

    /// Which streak of foam this is, counted from one that never changes as the wake slides.
    /// `k` is its place astern this frame; a streak moves from place `k` to `k + 1` each time
    /// the wake has run twelve pixels, and must keep its own sway when it does.
    static func foamStreak(place k: Int, phase: Double) -> Double { Double(k) - (phase / 12).rounded(.down) }

    /// Opacity levels for batched fills. Enough of them that a fade reads as a fade, and
    /// the lowest is nearly nothing, so things arrive and leave without a pop.
    private static let levels = 16
    private func level(_ amount: Double) -> Int { min(Self.levels - 1, max(0, Int(amount * Double(Self.levels)))) }
    private func opacity(_ level: Int) -> Double { (Double(level) + 0.5) / Double(Self.levels) }

    /// 0...1, `hz` times a second.
    private func pulse(_ hz: Double, _ offset: Double = 0) -> Double { (swing(hz, offset) + 1) / 2 }

    private static func hash(_ text: String) -> Int {
        var h: UInt32 = 2_166_136_261
        for b in text.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return Int(h & 0x7fff_ffff)
    }

    private static func hash(_ a: Int, _ b: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: a &* 73_856_093) ^ UInt32(truncatingIfNeeded: b &* 19_349_663)
        h ^= h >> 13
        h = h &* 1_274_126_177
        h ^= h >> 16
        return Int(h & 0x7fff_ffff)
    }

    // MARK: scene

    func paint(sessions: [AgentSession], size: CGSize, selected: String?, hovered: String?, now: Date,
               lifted: (id: String, at: CGPoint)? = nil, meow: Bool = false, helmHovered: Bool = false,
               rations: [Double] = [], unread: Set<String> = [], rung: Double = 0, splash: Double? = nil,
               ripples: [DeckRipple] = []) {
        let everything = Path(CGRect(origin: .zero, size: size))
        ctx.fill(everything, with: .color(pal.sea))
        sea()
        for mark in ripples where !still {
            ripple(at: mark.at, age: now.timeIntervalSince(mark.began) / DeckRipple.life)
        }
        whale(splash: splash)
        if storm > 0 { ctx.fill(everything, with: .color(pal.sky.opacity(0.16 * storm))) }   // a heavy sky darkens the water
        // The ship rides the swell, and everything aboard rides with it.
        let ship = moved(0, swing(0.16) * (0.35 + 1.1 * storm))
        ship.wake()
        ship.hull(helmHovered: helmHovered, rations: rations)
        // Rung, the bell swings hard; otherwise it sways for as long as someone is waiting on you.
        ship.bell(swing: max(rung, sessions.contains { $0.state == .needsYou } ? 0.3 : 0))
        rain()                                                         // under the crew, so labels stay clean
        for (i, session) in sessions.enumerated() where i < layout.cells.count {
            ship.station(session, layout.cells[i], selected: session.id == selected, hovered: session.id == hovered,
                         lifted: session.id == lifted?.id, unread: unread.contains(session.id), now: now)
        }
        // Spare places on deck get a cargo hatch rather than bare boards.
        if let last = layout.cells.last, let first = layout.cells.first, !sessions.isEmpty {
            var x = last.x + last.w
            while x + last.w <= layout.hullR, last.y > first.y || layout.cells.count == 1 {
                ship.hatch(x + (last.w - 34) / 2, last.y + 28)
                x += last.w
            }
        }
        ship.cat(meow: meow, keeping: DeckCrew.longestWaiting(sessions))
        if let lifted, let session = sessions.first(where: { $0.id == lifted.id }) {
            let x = Int(lifted.at.x / s) - 7, y = Int(lifted.at.y / s) - 12
            px(x + 2, y + 19, 10, 2, Self.boardShadow)                 // shadow under the dangling feet
            crew(session, x: x, y: y, eyesClosed: false, waving: false, walking: true)
        }
        if sessions.isEmpty {
            let mid = CGPoint(x: CGFloat(layout.hullL + layout.hullR) / 2 * s, y: CGFloat(layout.hullTop + layout.hullBottom) / 2 * s)
            ctx.draw(Text("No crew aboard. Press ⌘N to sign some on.")
                .font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(pal.mark), at: mid)
        }
    }

    /// Rain when a plan limit is nearly spent: heavier the closer it gets. Each drop keeps
    /// its own lane and speed and falls the whole height of the scene, so more rain is more
    /// streaks, not more noise.
    private func rain() {
        guard storm > 0 else { return }
        // A fractional count: the newest drop fades in as the weather builds and is the
        // first to fade out as it eases, so the rain thickens and thins a drop at a time.
        let amount = Double(layout.vw * layout.vh) / 420 * storm
        let count = Int(amount.rounded(.up))
        let slant = 0.38
        let span = Double(layout.vh + 30), width = Double(layout.vw) + span * slant
        var near = Path(), far = Path()
        for i in 0..<count {
            let h = Self.hash(i, 911)
            let close = h % 3 == 0
            let speed = (close ? 150.0 : 105.0) + Double((h >> 5) & 31)          // virtual pixels a second
            let fall = (Double((h >> 10) % 2048) / 2048 * span + glide * speed).truncatingRemainder(dividingBy: span)
            let x = Double(h % 4096) / 4096 * width - fall * slant, y = fall - 15
            let length = close ? 7.0 : 4.5
            if i == count - 1, amount < Double(count) {
                var newest = Path()
                newest.move(to: CGPoint(x: x * s, y: y * s))
                newest.addLine(to: CGPoint(x: (x - length * slant) * s, y: (y + length) * s))
                ctx.stroke(newest, with: .color(pal.rain.opacity(0.7 * (amount - Double(count - 1)))),
                           style: StrokeStyle(lineWidth: max(1, s * 0.6), lineCap: .round))
            } else if close {
                near.move(to: CGPoint(x: x * s, y: y * s))
                near.addLine(to: CGPoint(x: (x - length * slant) * s, y: (y + length) * s))
            } else {
                far.move(to: CGPoint(x: x * s, y: y * s))
                far.addLine(to: CGPoint(x: (x - length * slant) * s, y: (y + length) * s))
            }
        }
        let weight = min(1, 0.35 + storm)
        ctx.stroke(far, with: .color(pal.rain.opacity(0.5 * weight)), style: StrokeStyle(lineWidth: max(1, s * 0.45), lineCap: .round))
        ctx.stroke(near, with: .color(pal.rain.opacity(0.95 * weight)), style: StrokeStyle(lineWidth: max(1, s * 0.7), lineCap: .round))
    }

    /// Two layers of water. Long bands of swell drift by slowly underneath; small crests
    /// ride over them at the ship's speed. Both are placed between pixels and fade in and
    /// out, so nothing steps or blinks. There is a slow current even at anchor.
    private func sea() {
        let scroll = phase + glide * 1.6

        // The swell is built from three-pixel segments. Each keeps its own strength and
        // slides with the water, so a band travels whole instead of switching segments on
        // and off as it passes. It is further off, so it passes more slowly.
        let lift = 1.5 + storm * 2.6
        let far = scroll * 0.6
        let step = (far / 3).rounded(.down), slid = far - step * 3
        var swell = Array(repeating: Path(), count: Self.levels)
        for row in 0...(layout.vh / 22 + 1) {
            let base = Double(row) * 22 + 6
            let lane = Double(Self.hash(row, 77) % 628) / 100
            for column in stride(from: -6, to: layout.vw + 6, by: 3) {
                let u = Double(column) + step * 3                        // fixed to the segment, not the screen
                let strength = sin(u / 67 + lane * 3) + 0.5 * sin(u / 23 + lane) + storm * 0.5
                guard strength > 0.35 else { continue }
                let y = base + sin(u / 31 + lane + glide * 0.55) * lift
                swell[level((strength - 0.35) / 1.1)].addRect(soft(Double(column) - slid, y, 3, 1))
            }
        }
        for index in 0..<Self.levels where !swell[index].isEmpty {
            ctx.fill(swell[index], with: .color(pal.crest.opacity(opacity(index) * min(0.5, 0.32 * (1 + storm * 0.5)))))
        }

        let shift = Int(scroll.rounded(.down))
        let between = scroll - Double(shift)
        let first = shift / 28 - 1
        let density = 46 + storm * 34
        var crests = Array(repeating: Path(), count: Self.levels), glints = Array(repeating: Path(), count: Self.levels)
        for k in first...(first + layout.vw / 28 + 2) {
            for gy in 0...(layout.vh / 14) {
                let h = Self.hash(k, gy)
                let rank = Double(h % 100)
                // Crests near the limit are faint, so rougher weather brings them in gradually.
                let presence = min(1, (density - rank) / 8)
                guard presence > 0 else { continue }
                let own = Double((h >> 4) & 0xff) / 255
                let x = Double(k * 28 - shift + (h >> 8) % 14) - between
                let y = Double(gy * 14 + (h >> 12) % 8) + swing(0.22, own) * (0.6 + storm * 1.3)
                if rank < 5 {
                    glints[level(presence * pulse(0.35, own))].addRect(soft(x, y, 1, 1))
                } else {
                    let index = level(presence * (0.5 + 0.5 * pulse(0.12, own)))
                    crests[index].addRect(soft(x + 1, y, 2, 1))
                    crests[index].addRect(soft(x, y + 1, 1, 1))
                    crests[index].addRect(soft(x + 3, y + 1, 1, 1))
                }
            }
        }
        for index in 0..<Self.levels {
            if !crests[index].isEmpty { ctx.fill(crests[index], with: .color(pal.crest.opacity(opacity(index)))) }
            if !glints[index].isEmpty { ctx.fill(glints[index], with: .color(pal.foam.opacity(opacity(index)))) }
        }
    }

    private static let whaleRows = [
        "....000000......",
        "..0000000000..0.",
        ".000000000000.00",
        "0030000000000000",
        ".02222222222200.",
    ]

    /// Swims past in the open water above the ship about once a minute. Poked, it sends up a
    /// tall spout: `splash` runs from 0 to 1 over the life of one.
    private func whale(splash: Double? = nil) {
        guard !still, let place = layout.whale(at: t) else { return }
        let (p, x, y) = at(place.x, place.y + swing(0.4) * 0.7)
        p.sprite(Self.whaleRows, x, y, ink: Self.inkMark)
        if let splash, splash < 1 {
            let rise = sin(.pi * min(1, splash * 1.4)) * 9
            for i in 0..<Int(rise.rounded()) {
                let spout = p.faded(1 - splash * splash)
                spout.spray(x + 3, y - 2 - i, 1, 1)
                if i > 3 { spout.spray(x + 2 - (i - 3) / 2, y - 2 - i, 1, 1); spout.spray(x + 4 + (i - 3) / 2, y - 2 - i, 1, 1) }
            }
            return
        }
        // It blows every five seconds: the spout climbs and thins out.
        let blow = t.truncatingRemainder(dividingBy: 5) / 1.6
        if blow < 1 {
            let spout = p.moved(0, -blow * 3).faded(min(1, blow * 6) * (1 - blow * blow))
            spout.spray(x + 3, y - 2, 1, 2); spout.spray(x + 2, y - 4, 1, 1); spout.spray(x + 4, y - 4, 1, 1)
        }
    }

    /// A ring spreading from where the water was touched. `age` runs from 0 to 1.
    private func ripple(at point: CGPoint, age: Double) {
        let cx = Double(point.x / s), cy = Double(point.y / s)
        for ring in 0..<2 {
            let a = age - Double(ring) * 0.22
            guard a > 0, a < 1 else { continue }
            let radius = 2 + a * 11
            var path = Path()
            for step in 0..<16 {
                let angle = Double(step) / 16 * 2 * .pi
                path.addRect(soft(cx + cos(angle) * radius, cy + sin(angle) * radius * 0.55, 1.5, 1))
            }
            ctx.fill(path, with: .color(pal.foam.opacity((1 - a) * 0.9)))
        }
    }

    private static let bellRows = [
        "...000...",
        "..02220..",
        "..02320..",
        ".0223220.",
        ".0222220.",
        "000000000",
    ]

    /// The ship's bell. It sways while someone is waiting on you and swings hard when rung.
    private func bell(swing amount: Double) {
        let place = layout.bell
        px(place.x + 4, place.y - 3, 1, 3, 4)                         // the bracket it hangs from
        px(place.x + 2, place.y - 4, 5, 1, 4)
        let lean = swing(amount > 0.5 ? 3.2 : 1.1) * amount * 2.2
        let (p, x, y) = at(Double(place.x) + lean, Double(place.y))
        p.sprite(Self.bellRows, x, y)
        let (c, cx, cy) = at(Double(place.x + 4) - lean * 0.9, Double(place.y + 6))
        c.px(cx, cy, 1, 2, 4)                                           // the clapper lags behind
        if amount > 0.5 {                                               // rung: marks either side, which also show when nothing may move
            let ring = faded(min(1, (amount - 0.5) * 2.5))
            for (dx, dy) in [(-3, 1), (-4, 3), (-3, 5), (11, 1), (12, 3), (11, 5)] { ring.px(place.x + dx, place.y + dy, 1, 1, 4) }
        }
    }

    /// Foam streams astern and spreads as it goes, fading with distance. It grows and
    /// fades with the ship's speed rather than switching on.
    private func wake() {
        guard way > 0.02 else { return }
        let mid = Double(layout.hullTop + layout.hullBottom) / 2
        let strength = min(1, way * 3)
        let reach = 3 + way * 8
        let slide = phase.truncatingRemainder(dividingBy: 12) / 12
        for k in 0..<12 {
            let astern = Double(k) + slide
            let alpha = strength * max(0, 1 - astern / reach) * min(1, astern * 2)
            guard alpha > 0.02 else { continue }
            let x = Double(layout.hullL - 8) - astern * 12
            wash(soft(x, Double(layout.hullTop + 3) - astern * 3, 6, 1), pal.foam, alpha)
            wash(soft(x, Double(layout.hullBottom - 2) + astern * 3, 6, 1), pal.foam, alpha)
            wash(soft(x + 3, mid + swing(0.5, Self.foamStreak(place: k, phase: phase) * 0.37) * 5, 4, 1), pal.crest, alpha)
        }
        let tip = Double(layout.hullR + DeckLayout.bowLen + 2)
        for i in 0..<3 {
            let x = tip - Double(i) * 5 + swing(1.4, Double(i) * 0.3) * 0.9
            wash(soft(x, mid - 4 - Double(i) * 4, 2, 1), pal.foam, strength)
            wash(soft(x, mid + 3 + Double(i) * 4, 2, 1), pal.foam, strength)
        }
    }

    private static let wheelRows = [
        "....0000....",
        "..00.00.00..",
        ".0...00...0.",
        ".0.0.00.0.0.",
        "0...0000...0",
        "000000000000",
        "000000000000",
        "0...0000...0",
        ".0.0.00.0.0.",
        ".0...00...0.",
        "..00.00.00..",
        "....0000....",
    ]

    /// A water cask for one plan limit: full while the limit is untouched, drained as it is spent.
    private func cask(_ x: Int, _ y: Int, used: Double) {
        px(x + 1, y + 12, 9, 1, Self.boardShadow)                    // shadow on the boards
        px(x + 2, y, 6, 12, 0); px(x + 1, y + 1, 8, 10, 0); px(x, y + 2, 10, 8, 0)
        px(x + 2, y + 1, 6, 10, 3); px(x + 1, y + 2, 8, 8, 3)
        let low = used >= 80
        let level = used >= 100 ? 0 : max(1, Int(((100 - min(max(used, 0), 100)) / 10).rounded()))
        if level > 0 {
            let water = low ? faded(0.3 + 0.7 * pulse(0.7)) : self    // the last of it pulses
            for row in (y + 11 - level)...(y + 10) {                  // narrower at the rounded top and bottom
                let narrow = row == y + 1 || row == y + 10
                water.px(x + (narrow ? 2 : 1), row, narrow ? 6 : 8, 1, 1)
            }
        }
        px(x, y + 4, 10, 1, 0); px(x, y + 8, 10, 1, 0)               // hoops
    }

    private func hull(helmHovered: Bool = false, rations: [Double] = []) {
        let top = layout.hullTop, bottom = layout.hullBottom
        // Outline, with a heavier lower edge so the hull has some depth.
        var outline = Path()
        for y in (top - 2)..<(bottom + 5) {
            let e = layout.edges(min(max(y, top), bottom - 1))
            let inset = y >= bottom + 2 ? 3 : 0
            outline.addRect(pixelRect(e.l - 2 + inset, y, e.r - e.l + 4 - inset * 2, 1))
        }
        // A soft shadow on the water, so the ship sits on the sea rather than in it.
        var shadow = ctx
        shadow.translateBy(x: 3 * s, y: 4 * s)
        shadow.fill(outline, with: .color(pal.shadow.opacity(0.22)))
        ctx.fill(outline, with: .color(pal[0]))
        var rails = Path(), boards = Path(), seams = Path()
        for y in top..<bottom {
            let e = layout.edges(y)
            rails.addRect(pixelRect(e.l, y, e.r - e.l, 1))
            guard y >= top + 3, y < bottom - 3 else { continue }
            let plankLine = (y - top - 3) % 8 == 7
            let plank = pixelRect(e.l + 3, y, e.r - e.l - 6, 1)
            if plankLine { seams.addRect(plank) } else { boards.addRect(plank) }
        }
        ctx.fill(rails, with: .color(pal.rail))
        ctx.fill(boards, with: .color(pal.deck))
        ctx.fill(seams, with: .color(pal.seam))
        // Butt joints, staggered board to board.
        var row = 0, joints = Path()
        for y in stride(from: top + 3, to: bottom - 10, by: 8) {
            let e = layout.edges(y + 3)
            for x in stride(from: layout.hullL + 12 + (row * 37) % 96, to: e.r - 6, by: 96) where x > e.l + 4 {
                joints.addRect(pixelRect(x, y, 1, 7))
            }
            row += 1
        }
        ctx.fill(joints, with: .color(pal.seam))
        // Rail posts.
        var posts = Path()
        for x in stride(from: layout.hullL + 8, to: layout.hullR, by: 12) {
            posts.addRect(pixelRect(x, top + 1, 2, 1))
            posts.addRect(pixelRect(x, bottom - 2, 2, 1))
        }
        ctx.fill(posts, with: .color(pal[0]))
        let mid = (top + bottom) / 2
        sprite(Self.wheelRows, layout.hullL + 9, mid - 6, ink: Self.inkMark)
        if helmHovered {
            let (p, x, y) = at(Double(layout.hullL + 12), Double(mid - 13) + pulse(0.9) * 1.2)
            p.px(x, y, 7, 1, 4); p.px(x + 1, y + 1, 5, 1, 4); p.px(x + 2, y + 2, 3, 1, 4); p.px(x + 3, y + 3, 1, 1, 4)
        }
        for (i, used) in rations.prefix(3).enumerated() {
            let place = [(6, -14), (6, 2), (19, -6)][i]
            cask(layout.hullR + place.0, mid + place.1, used: used)
        }
    }

    private func hatch(_ x: Int, _ y: Int) {
        outlined(x, y, 34, 24, fill: 2)
        px(x + 2, y + 2, 30, 20, 0)
        for gx in stride(from: x + 3, to: x + 31, by: 4) {
            for gy in stride(from: y + 3, to: y + 21, by: 4) { px(gx, gy, 3, 3, 1) }
        }
        px(x + 15, y + 24, 4, 2, 0)                                  // pull ring
    }

    private static let catRows = [
        ".........0.0",
        "0........000",
        "0.......0030",
        ".00000000000",
        ".00000000000",
        ".0000000000.",
    ]
    private static let catSitting = [
        "....0.0.",
        "....000.",
        "...0030.",
        "..00000.",
        ".000000.",
        ".000000.",
        "00000000",
    ]

    private func cat(meow: Bool, keeping watch: String? = nil) {
        guard let place = layout.cat(at: glide, keeping: watch) else { return }
        let (p, x, y) = at(place.x, Double(place.y))
        // Keeping someone company it sits on their desk, which is light: a light cat would be lost on it at night.
        let onDesk = layout.cells.contains { $0.id == watch }
        let ink = pal.dark && onDesk ? 1 : Self.inkMark
        if place.walking {
            p.sprite(Self.catRows, x, y, flipped: !place.facingRight, ink: Self.inkMark)
            let step = (frame / 2) % 2
            p.px(x + 2 + step, y + 6, 1, 1, 4); p.px(x + 4 - step, y + 6, 1, 1, 4)
            p.px(x + 8 + step, y + 6, 1, 1, 4); p.px(x + 10 - step, y + 6, 1, 1, 4)
        } else {
            p.sprite(Self.catSitting, x, y - 1, flipped: !place.facingRight, ink: ink)
            let flick = (frame / 4) % 2
            p.px(place.facingRight ? x - 1 - flick : x + 8 + flick, y + 5 - flick, 1, 1, ink)   // tail
        }
        if meow {
            let (b, bx, by) = p.at(Double(x), Double(y - 14) + swing(0.4) * 0.6)
            b.px(bx + 1, by, 10, 1, 0); b.px(bx, by + 1, 12, 8, 0); b.px(bx + 1, by + 9, 10, 1, 0)
            b.px(bx + 1, by + 1, 10, 8, 3); b.px(bx + 4, by + 10, 3, 1, 0); b.px(bx + 5, by + 11, 1, 1, 0)
            b.px(bx + 3, by + 3, 2, 2, 0); b.px(bx + 7, by + 3, 2, 2, 0); b.px(bx + 3, by + 4, 6, 2, 0)
            b.px(bx + 4, by + 6, 4, 1, 0); b.px(bx + 5, by + 7, 2, 1, 0)                     // a heart
        }
    }

    // MARK: crew

    private static let crewRows = [
        "....000000....",
        "...01111110...",
        "..0111111110..",
        "..0112222110..",
        "..0222222220..",
        "..0220220220..",
        "..0222222220..",
        "...02211220...",
        "....000000....",
        "..0011111100..",
        ".021111111120.",
        ".021111111120.",
        "..0011111100..",
        "...01100110...",
        "...01100110...",
        "..0000..0000..",
    ]

    private static let captainHat = [
        "....000000....",
        "..0000330000..",
        ".000003300000.",
        "00000000000000",
    ]
    private static let bandana = [
        "....000000....",
        "...03333330...",
        "..033333333000",
    ]
    private static let cap = [
        "....000000....",
        "...02222220...",
        "..0222222220..",
        "..00000000000.",
    ]

    /// Codex hands wear a headset, whatever model they run.
    private static let headset = [
        "....000000....",
        "..00......00..",
        ".00........00.",
        ".0..........0.",
        ".0..........0.",
        "00..........00",
        "03..........30",
        "00..........00",
        ".0............",
        "..00..........",
    ]

    /// LM Studio hands wear a miner's headlamp: a model run on this Mac, by its own light.
    /// The "3" is the lens, lit in the provider's colour.
    private static let headlamp = [
        ".....0000.....",
        "....033330....",
        "....033330....",
        "..0000000000..",
    ]

    private func crew(_ session: AgentSession, x: Int, y: Int, eyesClosed: Bool, waving: Bool, walking: Bool = false) {
        let look = Self.hash(session.sessionId)
        var rows = Self.crewRows
        switch look % 3 {                      // hair
        case 1: for r in 1...3 { rows[r] = rows[r].replacingOccurrences(of: "1", with: "3") }
        case 2: for r in 1...2 { rows[r] = rows[r].replacingOccurrences(of: "1", with: "2") }
        default: break
        }
        switch (look / 3) % 3 {                // shirt
        case 1: for r in [10, 12] { rows[r] = rows[r].replacingOccurrences(of: "1", with: "3") }
        case 2: for r in 9...12 { rows[r] = rows[r].replacingOccurrences(of: "1", with: "2") }
        default: break
        }
        if eyesClosed { rows[5] = "..0211221120.." }
        if walking, frame % 4 < 2 {
            rows[14] = "...0110.0110.."
            rows[15] = "...000..0000.."
        }
        if waving {
            rows[10] = String(rows[10].dropLast(3)) + "0.."
            rows[11] = String(rows[11].dropLast(3)) + "0.."
        }
        sprite(rows, x, y)
        if waving {
            let swing = (frame / 2) % 2
            px(x + 11, y + 6, 3, 5, 0); px(x + 12, y + 7, 1, 3, 1)
            px(x + 11 + swing, y + 2, 4, 4, 0); px(x + 12 + swing, y + 3, 2, 2, 2)
        }
        let model = (session.info.model ?? "").lowercased()
        // Headwear is mostly ink, and part of it overhangs the deck: at night it is a lighter shade so it still reads.
        let ink = pal.dark ? 1 : 0
        switch session.provider {
        case .codex:
            sprite(Self.headset, x, y - 1, ink: ink)
        case .lmStudio:
            sprite(Self.headlamp, x, y - 1, ink: ink)
            // At night the lamp is lit: a paler lens, and a little light thrown around it.
            let lens = pal.dark ? Color(red: 0.70, green: 0.65, blue: 1) : Color(red: 0.35, green: 0.34, blue: 0.84)
            if pal.dark {
                let cx = CGFloat(x + 7) * s, cy = CGFloat(y + 1) * s, reach = 7 * s
                ctx.fill(Path(ellipseIn: CGRect(x: cx - reach, y: cy - reach, width: reach * 2, height: reach * 2)),
                         with: .radialGradient(Gradient(colors: [lens.opacity(0.35), lens.opacity(0)]),
                                               center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: reach))
            }
            ctx.fill(Path(pixelRect(x + 5, y, 4, 2)), with: .color(lens))
            px(x + 5, y, 1, 1, 3)                                     // a glint on the glass
        case .claude:
            if model.contains("fable") || model.contains("mythos") {
                sprite(Self.captainHat, x, y - 2, ink: ink)
            } else if model.contains("opus") {
                sprite(Self.bandana, x, y, ink: ink)
            } else if model.contains("sonnet") {
                sprite(Self.cap, x, y, ink: ink)
            }
        }
    }

    /// A sealed report left on the desk: this one finished a turn you have not read.
    private func letter(_ x: Int, _ y: Int) {
        let (p, lx, ly) = at(Double(x), Double(y) - pulse(0.5) * 1.3)
        p.outlined(lx, ly, 11, 8, fill: 3)
        for (dx, dy) in [(1, 1), (2, 2), (3, 3), (4, 4), (5, 5), (6, 4), (7, 3), (8, 2), (9, 1)] { p.px(lx + dx, ly + dy, 1, 1, 0) }
        p.px(lx + 4, ly + 4, 3, 2, 0)                                // the seal
    }

    /// An hourglass on the desk: this idle chat is large enough that Claude Code is likely to
    /// compact it soon. The sand runs out as that nears. `left` is 1 with the time still to run, 0 at the end.
    private func hourglass(_ x: Int, _ y: Int, left: Double) {
        px(x, y, 7, 1, 0); px(x, y + 8, 7, 1, 0)                       // caps
        // The glass: two bulbs that narrow to a neck.
        px(x, y + 1, 7, 2, 0); px(x + 1, y + 1, 5, 2, 3)
        px(x + 1, y + 3, 5, 1, 0); px(x + 2, y + 3, 3, 1, 3)
        px(x + 2, y + 4, 3, 1, 0); px(x + 3, y + 4, 1, 1, 3)
        px(x + 1, y + 5, 5, 1, 0); px(x + 2, y + 5, 3, 1, 3)
        px(x, y + 6, 7, 2, 0); px(x + 1, y + 6, 5, 2, 3)
        // Sand: three measures, each one above or below the neck.
        let above = left > 0.66 ? 3 : left > 0.33 ? 2 : left > 0.05 ? 1 : 0
        if above >= 1 { px(x + 2, y + 3, 3, 1, 1) }
        if above >= 2 { px(x + 1, y + 2, 5, 1, 1) }
        if above >= 3 { px(x + 1, y + 1, 5, 1, 1) }
        if above <= 2 { px(x + 1, y + 7, 5, 1, 1) }
        if above <= 1 { px(x + 1, y + 6, 5, 1, 1) }
        if above <= 0 { px(x + 2, y + 5, 3, 1, 1) }
        if above > 0 { faded(pulse(1.2)).px(x + 3, y + 4, 1, 1, 1) }   // a grain in the neck
    }

    private func desk(_ x: Int, _ y: Int, working: Bool, open: Bool) {
        px(x + 1, y + 14, 28, 1, Self.boardShadow)                   // shadow on the boards
        outlined(x, y, 30, 9, fill: 3)
        outlined(x, y + 8, 30, 6, fill: 2)
        px(x + 10, y + 9, 1, 4, 1); px(x + 20, y + 9, 1, 4, 1)
        px(x + 3, y + 2, 5, 4, 2); px(x + 4, y + 3, 3, 1, 1)         // papers
        if open {
            outlined(x + 9, y - 4, 12, 9, fill: 1)
            px(x + 14, y - 1, 2, 2, working && frame % 4 < 2 ? 3 : 2)
            px(x + 8, y + 5, 14, 2, 0)
        } else {
            outlined(x + 9, y + 2, 12, 4, fill: 1)
        }
        // Mug, steaming while there is work on.
        outlined(x + 23, y + 2, 4, 4, fill: 3)
        px(x + 27, y + 3, 1, 2, 0)
        if working {
            for wisp in 0..<2 {                                      // steam rises and thins out
                let rise = (glide * 0.5 + Double(wisp) / 2).truncatingRemainder(dividingBy: 1)
                let (p, sx, sy) = at(Double(x + 24) + swing(0.6, Double(wisp) / 2) * 0.8, Double(y - 1) - rise * 5)
                p.faded(sin(.pi * rise) * 0.9).px(sx, sy, 1, 1, 1)
            }
        }
        if working {
            let tap = (frame / 2) % 2
            outlined(x + 5, y + 4 - tap, 4, 4, fill: 2)
            outlined(x + 21, y + 3 + tap, 4, 4, fill: 2)
        }
    }

    enum Bubble {
        case alert
        case done
        case writing
        case failed
        case tool(String?)
    }

    private func bubble(_ x: Int, _ y: Int, _ kind: Bubble, inverted: Bool = false) {
        let flash = inverted
        px(x + 1, y, 10, 1, 0); px(x, y + 1, 12, 8, 0); px(x + 1, y + 9, 10, 1, 0)
        px(x + 1, y + 1, 10, 8, flash ? 0 : 3)
        let tail = pal.dark && !flash ? 3 : 0                         // on dark boards the tail is the bubble's own colour
        px(x + 4, y + 10, 3, 1, tail); px(x + 5, y + 11, 1, 1, tail)
        let ink = flash ? 3 : 0
        switch kind {
        case .alert:
            px(x + 5, y + 2, 2, 4, ink); px(x + 5, y + 7, 2, 1, ink)
        case .done:
            for (dx, dy) in [(2, 5), (3, 6), (4, 7), (5, 6), (6, 5), (7, 4), (8, 3)] { px(x + dx, y + dy - 1, 1, 2, ink) }
        case .failed:                                                           // a cross: the last step went wrong
            for i in 0..<5 { px(x + 3 + i, y + 2 + i, 2, 1, ink); px(x + 7 - i, y + 2 + i, 2, 1, ink) }
        case .writing:                                                          // lines of a reply
            px(x + 2, y + 2, 8, 1, ink); px(x + 2, y + 4, 7, 1, ink)
            px(x + 2, y + 6, 2 + (frame / 2) % 6, 1, ink)
        case .tool(let name):
            let tool = (name ?? "").lowercased()
            if tool.contains("bash") || tool.contains("shell") || tool.contains("terminal") {   // a prompt
                px(x + 2, y + 3, 1, 1, ink); px(x + 3, y + 4, 1, 1, ink); px(x + 2, y + 5, 1, 1, ink)
                if frame % 6 < 4 { px(x + 5, y + 6, 4, 1, ink) }
            } else if tool.contains("web") || tool.contains("chrome") || tool.contains("fetch") {   // a globe
                px(x + 4, y + 2, 4, 1, ink); px(x + 4, y + 7, 4, 1, ink); px(x + 3, y + 3, 1, 4, ink); px(x + 8, y + 3, 1, 4, ink)
                px(x + 4, y + 5, 4, 1, ink); px(x + 6, y + 3, 1, 4, ink)
            } else if tool.contains("edit") || tool.contains("write") || tool.contains("file") {   // a pencil
                for i in 0..<5 { px(x + 7 - i, y + 2 + i, 2, 1, ink) }
                px(x + 2, y + 7, 1, 1, ink); px(x + 5, y + 7, 4, 1, ink)
            } else if tool.contains("read") || tool.contains("grep") || tool.contains("glob") || tool.contains("search") {
                px(x + 3, y + 2, 3, 1, ink); px(x + 2, y + 3, 1, 3, ink); px(x + 6, y + 3, 1, 3, ink)   // a magnifier
                px(x + 3, y + 6, 3, 1, ink); px(x + 7, y + 7, 1, 1, ink); px(x + 8, y + 8, 1, 1, ink)
            } else if tool.contains("agent") || tool.contains("task") || tool.contains("workflow") {   // a gull
                px(x + 2, y + 3, 1, 1, ink); px(x + 9, y + 3, 1, 1, ink); px(x + 3, y + 4, 2, 1, ink)
                px(x + 7, y + 4, 2, 1, ink); px(x + 5, y + 5, 2, 1, ink)
            } else {
                let dots = (frame / 3) % 4
                for d in 0..<3 where d < dots { px(x + 2 + d * 3, y + 4, 2, 2, ink) }
            }
        }
    }

    private func cargo(_ session: AgentSession, deskX: Int, deskY: Int) {
        let fraction = session.contextFraction
        let count = fraction < 0.02 ? 0 : min(5, Int((fraction * 5).rounded(.up)))
        for i in 0..<count {
            let x = deskX - 21 + (i % 2) * 9, y = deskY + 7 - (i / 2) * 7
            outlined(x, y, 9, 8, fill: 2)
            // Nearly out of room: the top crate glows.
            if fraction >= 0.8, i == count - 1 { faded(pulse(0.8)).px(x + 1, y + 1, 7, 6, 3) }
            px(x + 1, y + 3, 7, 1, 1); px(x + 4, y + 1, 1, 6, 1)
        }
    }

    private func gulls(_ count: Int, _ cell: DeckLayout.Cell, seed: Int) {
        let n = min(count, 6)
        guard n > 0 else { return }
        for g in 0..<n {
            let angle = glide * 1.1 + Double(g) * 2 * .pi / Double(n) + Double(seed % 7)
            let (p, x, y) = at(Double(cell.x + cell.w / 2 - 2) + cos(angle) * Double(cell.w / 2 - 10),
                               Double(cell.y + 21) + sin(angle) * 8 + swing(0.5, Double(g) / 6) * 0.8)
            if (frame + g) % 4 < 2 {                                    // wings up
                p.px(x, y, 2, 1, 4); p.px(x + 5, y, 2, 1, 4); p.px(x + 1, y + 1, 2, 1, 4); p.px(x + 4, y + 1, 2, 1, 4)
                p.px(x + 3, y + 2, 1, 1, 4)
            } else {                                                    // wings down
                p.px(x + 1, y + 1, 5, 1, 4); p.px(x, y + 2, 2, 1, 4); p.px(x + 5, y + 2, 2, 1, 4)
                p.px(x + 3, y + 2, 1, 1, 4)
            }
        }
    }

    private func station(_ session: AgentSession, _ cell: DeckLayout.Cell, selected: Bool, hovered: Bool, lifted: Bool,
                         unread: Bool = false, now: Date) {
        let seed = Self.hash(session.sessionId)
        let own = Double(seed % 100) / 100                             // so the crew do not all move in step
        let deskX = cell.deskX, deskY = cell.deskY
        let state = session.state
        let idleFor = now.timeIntervalSince(session.statusUpdatedAt)

        if selected || hovered {
            let shade = selected ? Self.inkMark : 1, x0 = cell.x + 2, y0 = cell.y + 2, x1 = cell.x + cell.w - 3, y1 = cell.y + DeckLayout.cellH - 4
            // Hovered, not selected: the mid shade by day; at night that is too close to the boards.
            let corner = !selected && pal.dark ? faded(0.55) : self
            let tint = !selected && pal.dark ? Self.inkMark : shade
            for (cx, cy, dx, dy) in [(x0, y0, 1, 1), (x1, y0, -1, 1), (x0, y1, 1, -1), (x1, y1, -1, -1)] {
                corner.px(dx > 0 ? cx : cx - 6, cy, 7, 1, tint)
                corner.px(cx, dy > 0 ? cy : cy - 6, 1, 7, tint)
            }
        }
        cargo(session, deskX: deskX, deskY: deskY)
        if session.remoteControlOn {                                   // signal lamp: Remote Control is on
            px(deskX + 1, deskY - 7, 1, 7, Self.inkMark)
            px(deskX, deskY - 9, 3, 2, 2)
            faded(pulse(0.6)).px(deskX, deskY - 9, 3, 2, 0)
        }

        // At night a screen lights whoever is working at it, and a call for help shows from across the deck.
        if pal.dark, !lifted, state == .working || state == .needsYou {
            let warm = state == .needsYou
            let gx = CGFloat(warm ? deskX + 40 : deskX + 15) * s, gy = CGFloat(deskY - (warm ? 4 : 2)) * s
            let reach = CGFloat(warm ? 20 : 24) * s
            let strength = warm ? 0.22 + 0.2 * pulse(1.1) : 0.2 + 0.05 * pulse(1.7, own)
            let light = warm ? Color(red: 1, green: 0.55, blue: 0.15) : Color(red: 0.55, green: 0.8, blue: 1)
            ctx.fill(Path(ellipseIn: CGRect(x: gx - reach, y: gy - reach * 0.8, width: reach * 2, height: reach * 1.6)),
                     with: .radialGradient(Gradient(colors: [light.opacity(strength), light.opacity(0)]),
                                           center: CGPoint(x: gx, y: gy), startRadius: 0, endRadius: reach))
        }

        // Where the head is, between pixels. The crew member and their bubble are drawn there.
        var headX = Double(deskX + 8), headY = Double(deskY - 12)
        switch state {
        case .working:
            headY += pulse(0.9, own) * 0.9                              // leaning into the keys
            if !lifted {
                let (p, x, y) = at(headX, headY)
                p.crew(session, x: x, y: y, eyesClosed: (frame + seed) % 40 < 2, waving: false)
            }
            desk(deskX, deskY, working: !lifted, open: true)
            if !lifted {
                // What it is doing this moment: writing a reply, using a tool, or still thinking.
                let last = session.info.feed.last { $0.kind != .note }
                let (b, x, y) = at(headX + 1, headY - 14 + swing(0.3, own) * 0.5)
                b.bubble(x, y, last?.kind == .assistant ? .writing : last?.failed == true ? .failed
                         : .tool(last?.kind == .tool ? last?.title : nil))
            }
        case .needsYou:
            desk(deskX, deskY, working: false, open: true)
            headX = Double(deskX + 33)
            headY = Double(deskY - 6) - abs(swing(0.9, own)) * 2.4       // hopping for attention
            if !lifted {
                let (g, gx, gy) = at(headX, Double(deskY + 10))
                g.px(gx + 3, gy, 8, 1, Self.boardShadow)                               // shadow stays on the boards while they hop
                let (p, x, y) = at(headX, headY)
                p.crew(session, x: x, y: y, eyesClosed: false, waving: true)
                let (b, bx, by) = at(headX + 1, headY - 14)
                b.bubble(bx, by, .alert)
                // The flash is the bubble turning to ink, which at night would be it going dark; the glow does that job there.
                if !pal.dark { b.faded(pulse(1.1)).bubble(bx, by, .alert, inverted: true) }
            }
        default:
            let asleep = idleFor > 600
            let fresh = state == .idle && idleFor < 12                 // just finished a turn
            desk(deskX, deskY, working: false, open: false)
            if unread { letter(deskX + 1, deskY - 5) }
            if let minutes = session.idleCompactMinutes(now: now) {
                hourglass(deskX + 14, deskY - 9, left: Double(minutes) / 25)
            }
            headX = Double(deskX + 33)
            var walking = false
            if !asleep, !fresh {
                // A short stroll beside the desk: out, pause, back, pause.
                let reach = Double(max(0, min(10, cell.x + cell.w - Int(headX) - 15)))
                let c = still ? 3 : (t + Double(seed % 16)).truncatingRemainder(dividingBy: 11)
                if c < 2 { headX += c / 2 * reach; walking = reach > 0 }
                else if c < 5 { headX += reach }
                else if c < 7 { headX += (7 - c) / 2 * reach; walking = reach > 0 }
            }
            headY = Double(deskY - 6) - (fresh ? abs(swing(1, own)) * 2 : 0)
            if !lifted {
                let (g, gx, gy) = at(headX, Double(deskY + 10))
                g.px(gx + 3, gy, 8, 1, Self.boardShadow)
                let (p, x, y) = at(headX, headY)
                p.crew(session, x: x, y: y, eyesClosed: asleep || (frame + seed) % 40 < 2, waving: false, walking: walking)
                if fresh { p.bubble(x + 1, y - 14, .done) }
                if asleep {
                    for i in 0..<3 {                                   // each Z drifts up and away, fading as it goes
                        let rise = (glide * 0.28 + Double(i) / 3 + 0.17).truncatingRemainder(dividingBy: 1)
                        let (z, zx, zy) = at(headX + 13 + rise * 9 + swing(0.5, Double(i) / 3) * 0.8, headY - 2 - rise * 15)
                        let ink = z.faded(sin(.pi * rise))
                        ink.px(zx, zy, 3, 1, 4); ink.px(zx + 1, zy + 1, 1, 1, 4); ink.px(zx, zy + 2, 3, 1, 4)
                    }
                }
            }
        }
        gulls(session.runningSubagents, cell, seed: seed)
        if session.runningSubagents > 0 {                              // say what the gulls are, and how many
            let n = session.runningSubagents, ui = pal.ui
            let words = ctx.resolve(Text("\(n) subagent\(n == 1 ? "" : "s")")
                .font(.system(size: min(11.5, max(8.5, 3.8 * s)), weight: .semibold)).foregroundColor(ui[0].opacity(0.78)))
            let mid = CGFloat(cell.x) * s + CGFloat(cell.w) * s / 2, y = CGFloat(cell.y + 3) * s
            let tagSize = min(11.5, max(8.5, 3.8 * s))
            let wide = DeckTextWidths.width("g\(tagSize)|\(n)") { words.measure(in: CGSize(width: 400, height: 40)).width }
            let tag = CGRect(x: mid - wide / 2 - 6, y: y - 1, width: wide + 12, height: tagSize + 5)
            ctx.fill(Path(roundedRect: tag, cornerRadius: tag.height / 2), with: .color(ui[3].opacity(0.94)))
            ctx.stroke(Path(roundedRect: tag, cornerRadius: tag.height / 2), with: .color(ui[2]), lineWidth: 1)
            ctx.draw(words, at: CGPoint(x: mid, y: tag.midY), anchor: .center)
        }

        if (selected || hovered) && !lifted {
            let (p, x, y) = at(headX + 3, headY - 22 + pulse(0.9) * 1.2)
            p.px(x, y, 7, 1, 4); p.px(x + 1, y + 1, 5, 1, 4); p.px(x + 2, y + 2, 3, 1, 4); p.px(x + 3, y + 3, 1, 1, 4)
        }

        nameplate(session, cell, selected: selected, unread: unread, idleFor: idleFor)
    }

    /// The station's card: name, a coloured state pill, model, and a context bar. This is the
    /// part meant to be read at a glance, so it uses plain type and colour rather than pixels.
    private func nameplate(_ session: AgentSession, _ cell: DeckLayout.Cell, selected: Bool, unread: Bool, idleFor: TimeInterval) {
        let state = session.state, ui = pal.ui
        let cellW = CGFloat(cell.w) * s
        let centre = CGFloat(cell.x) * s + cellW / 2
        let top = CGFloat(cell.deskY + 19) * s
        let inner = cellW - 22
        // The card may not reach into the station below.
        let room = CGFloat(cell.y + DeckLayout.cellH - cell.deskY - 19) * s + 2
        var size = min(13.5, max(9.5, 4.5 * s)), gap: CGFloat = 5, pad: CGFloat = 9
        if (size + gap) * 2 + pad > room { size = 8.5; gap = 2.5; pad = 5 }   // the smallest windows
        let small = size - 2
        let line = size + gap

        let minutes = Int(max(0, idleFor)) / 60
        let ago = minutes < 1 ? "now" : minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
        // What to call the state, and its colour. An unread reply is worth more than "Idle".
        let (word, tint): (String, Color) = {
            switch state {
            case .working: return ("Working \(ago)", Color(red: 0.14, green: 0.40, blue: 0.84))
            case .needsYou: return ("Needs you \(ago)", Color(red: 0.84, green: 0.38, blue: 0.04))
            case .idle: return unread ? ("Reply ready", Color(red: 0.10, green: 0.52, blue: 0.28)) : ("Idle \(ago)", ui[1])
            case .other: return (state.label, ui[1])
            }
        }()
        let dim = ui[0].opacity(0.78)
        let titleText = Text(session.displayTitle).font(.system(size: size, weight: .semibold)).foregroundColor(ui[0])
        // The neutral pill is a palette shade, so its words take the deck's colour; the others are white on colour.
        let neutral = state == .idle && !unread || { if case .other = state { return true } else { return false } }()
        let pillText = Text(word).font(.system(size: small, weight: .bold)).foregroundColor(neutral ? ui[3] : .white)
        let modelText = Text(Format.modelName(session.info.model)).font(.system(size: small, weight: .medium)).foregroundColor(dim)
        let percentText = Text(session.contextPercent).font(.system(size: small, weight: .medium).monospacedDigit()).foregroundColor(dim)
        let activityText = state == .working ? session.info.currentActivity.map {
            Text($0.prefix(120)).font(.system(size: small, design: .monospaced)).foregroundColor(ui[0].opacity(0.72))
        } : nil

        // Widths change about once a minute, so they are measured once and remembered.
        func width(_ kind: String, _ words: String, _ text: Text) -> CGFloat {
            DeckTextWidths.width("\(kind)\(size)|\(words)") { ctx.resolve(text).measure(in: CGSize(width: 2000, height: 40)).width }
        }
        let hasContext = session.info.contextTokens != nil && session.contextWindow > 0
        let pillW = min(inner, width("p", word, pillText) + 12)
        let modelW = width("m", Format.modelName(session.info.model), modelText)
        let percentW = width("c", session.contextPercent, percentText)
        let barW: CGFloat = min(34, inner * 0.2)
        // What fits beside the pill. The model name goes first, then the figure, then the bar.
        var showModel = true, showBar = hasContext, showPercent = hasContext
        func rowWidth() -> CGFloat {
            pillW + (showModel ? 7 + modelW : 0) + (showBar ? 7 + barW : 0) + (showPercent ? 4 + percentW : 0)
        }
        if rowWidth() > inner { showModel = false }
        if rowWidth() > inner { showPercent = false }
        if rowWidth() > inner { showBar = false }
        let rowW = rowWidth()
        let titleW = min(inner, width("t", session.displayTitle, titleText))
        let showActivity = activityLine && activityText != nil && line * 3 + pad <= room
        let activityW = showActivity ? min(inner, width("a", String(session.info.currentActivity?.prefix(120) ?? ""), activityText!)) : 0
        let cardW = min(cellW - 6, max(titleW, rowW, activityW) + 16)
        let cardH = line * (showActivity ? 3 : 2) + pad
        let card = CGRect(x: (centre - cardW / 2).rounded(), y: (top - 4).rounded(), width: cardW.rounded(), height: cardH.rounded())
        let shape = Path(roundedRect: card, cornerRadius: 6)
        ctx.fill(shape, with: .color(ui[3].opacity(0.94)))
        if state == .needsYou {
            ctx.stroke(shape, with: .color(tint.opacity(0.45 + 0.55 * pulse(0.9))), lineWidth: 2)
        } else {
            ctx.stroke(shape, with: .color(selected ? ui[0] : ui[2]), lineWidth: selected ? 1.5 : 1)
        }

        var y = top + line / 2 - 1
        ctx.draw(titleText, in: CGRect(x: centre - titleW / 2, y: y - line / 2, width: titleW, height: line))
        y += line + 1
        var x = centre - rowW / 2
        let pillRect = CGRect(x: x, y: y - (small + 5) / 2, width: pillW, height: small + 5)
        ctx.fill(Path(roundedRect: pillRect, cornerRadius: (small + 5) / 2), with: .color(tint))
        ctx.draw(pillText, in: pillRect.insetBy(dx: 6, dy: 0).offsetBy(dx: 0, dy: 1.5))
        x += pillW
        if showModel {
            ctx.draw(modelText, at: CGPoint(x: x + 7, y: y), anchor: .leading)
            x += 7 + modelW
        }
        if showBar {
            let track = CGRect(x: x + 7, y: y - 2.5, width: barW, height: 5)
            ctx.fill(Path(roundedRect: track, cornerRadius: 2.5), with: .color(ui[2]))
            let used = CGRect(x: x + 7, y: y - 2.5, width: max(3, barW * session.contextFraction), height: 5)
            ctx.fill(Path(roundedRect: used, cornerRadius: 2.5), with: .color(Palette.context(session.contextFraction)))
            x += 7 + barW
        }
        if showPercent { ctx.draw(percentText, at: CGPoint(x: x + 4, y: y), anchor: .leading) }
        if showActivity, let activityText {
            y += line
            ctx.draw(activityText, in: CGRect(x: centre - activityW / 2, y: y - line / 2, width: activityW, height: line))
        }
    }
}

/// Measured widths of the Deck's card text. Measuring is the costly part of drawing text, and
/// the words change about once a minute while the scene is drawn sixty times a second.
enum DeckTextWidths {
    private static let lock = NSLock()
    private static var known: [String: CGFloat] = [:]

    static func width(_ key: String, measure: () -> CGFloat) -> CGFloat {
        lock.lock()
        defer { lock.unlock() }
        if let width = known[key] { return width }
        if known.count > 600 { known.removeAll(keepingCapacity: true) }   // old minutes and old titles
        let width = measure()
        known[key] = width
        return width
    }
}

/// Made-up crew for checking the drawing without real sessions: `--render-deck out.png --demo`.
enum DeckDemo {
    static let reply = """
    Found it. The scanner reads **only the tail** of each transcript, so a long turn pushed the model line out of the window.

    ## What changed
    - `readInfo` widens the window once when no model is found
    - Tool results over 256 KB are skipped
      - they are screenshots, nothing is shown from them
    1. Rebuilt with `swift build -c release`
    2. Ran the scanner tests

    ```swift
    if info.model == nil, size > 4 << 20 {
        info = parse(path: path, size: size, window: 16 << 20)
    }
    ```

    | Transcript | Before | After |
    | --- | --- | --- |
    | 3 MB | 41 ms | 41 ms |
    | 38 MB | no model | 96 ms |

    > One caveat: a transcript with no assistant turn at all still reads twice.
    """

    static var sessions: [AgentSession] {
        func make(_ i: Int, _ name: String, _ status: String, _ model: String, context: Int, subagents: Int, idleMinutes: Double,
                  pace: Int = 0, writing: Bool = false, replies: Int = 0, provider: AgentProvider = .claude) -> AgentSession {
            var info = TranscriptInfo()
            info.title = name
            info.model = model
            info.contextTokens = context
            let at = Date().addingTimeInterval(-idleMinutes * 60)
            info.lastReplyAt = at
            switch provider {
            case .claude, .codex: info.feed = feed(i, at: at, writing: writing)
            case .lmStudio:
                info.contextWindowTokens = 262_144
                info.feed = [
                    FeedItem(id: "u\(i)", kind: .user, title: "", text: "Write tests for the date parser, then make them pass.", time: at.addingTimeInterval(-180)),
                    FeedItem(id: "a\(i)", kind: .assistant, title: "", text: "Reading the parser first.", time: at.addingTimeInterval(-170)),
                    FeedItem(id: "t\(i)a", kind: .tool, title: "Read", text: "Sources/Parser/DateParser.swift", time: at),
                    FeedItem(id: "t\(i)b", kind: .tool, title: "Write", text: "Tests/ParserTests/DateParserTests.swift", time: at),
                    FeedItem(id: "t\(i)c", kind: .tool, title: "Bash", text: "swift test --filter DateParserTests", time: Date()),
                ]
            }
            let subs = (0..<subagents).map {
                Subagent(id: "s\(i)-\($0)", description: "Helper \($0)", agentType: "Explore", model: model, finished: false, lastActivity: Date(),
                         usage: TokenUsage(input: 300, output: 4_200 + $0 * 1_900, messages: 6 + $0 * 3))
            }
            var usage = UsageSnapshot()
            usage.subagents = subs.reduce(TokenUsage()) { $0 + $1.usage }
            usage.main = TokenUsage(input: replies * 45, output: replies * 620, cacheRead: context / 3 * replies,
                                    cacheWrite: context / 2, messages: replies)
            // Output spread over the minutes before the session last replied, so the charts have a shape.
            let end = max(0, 59 - Int(idleMinutes))
            if replies > 0 {
                for m in max(0, end - replies / 2)...end {
                    usage.perMinuteOutput[m] = max(pace, 300) * ((m * 37 + i * 11) % 7 + 2) / 8
                }
            }
            usage.perMinuteOutput[58] = pace
            return AgentSession(pid: Int32(1000 + i), sessionId: "demo-session-\(i * 7919)", cwd: "/tmp/demo", name: name, status: status,
                                kind: "interactive", version: "0", startedAt: Date().addingTimeInterval(-3600),
                                statusUpdatedAt: at, tty: nil, transcriptPath: nil,
                                info: info, subagents: subs, usage: usage, provider: provider)
        }
        func feed(_ i: Int, at: Date, writing: Bool) -> [FeedItem] {
            var feed = [
                FeedItem(id: "u\(i)", kind: .user, title: "", text: "Why does the model show as a dash on long chats? Fix it and tell me what changed.", time: at.addingTimeInterval(-240)),
                FeedItem(id: "a\(i)", kind: .assistant, title: "", text: "I'll look at how the transcript tail is read.", time: at.addingTimeInterval(-230)),
                FeedItem(id: "t\(i)a", kind: .tool, title: "Read", text: "AgentDeck/Scanner.swift", time: at),
                FeedItem(id: "t\(i)b", kind: .tool, title: "Grep", text: "infoCache", time: at),
                FeedItem(id: "t\(i)c", kind: .tool, title: "Edit", text: "AgentDeck/Scanner.swift", time: at),
                FeedItem(id: "t\(i)d", kind: .tool, title: "Bash", text: "swift test", time: at, failed: true),
                FeedItem(id: "t\(i)e", kind: .tool, title: "Edit", text: "AgentDeck/Scanner.swift", time: at),
                FeedItem(id: "t\(i)f", kind: .tool, title: "Bash", text: "swift test", time: at),
                FeedItem(id: "r\(i)", kind: .assistant, title: "", text: reply, time: at),
                FeedItem(id: "n\(i)", kind: .note, title: "", text: "Compacted after 55m idle · 384k → 20k", time: at),
                FeedItem(id: "v\(i)", kind: .user, title: "", text: "/model opus", time: at),
                FeedItem(id: "w\(i)", kind: .assistant, title: "", text: "Switched. Building the release now.", time: at),
            ]
            if !writing {
                feed.append(FeedItem(id: "f\(i)", kind: .tool, title: "Bash", text: "swift build -c release", time: Date()))
                let files = ["Billing/InvoiceTotals.swift", "Scanner/TranscriptTail.swift", "Tests/RetryTests.swift",
                             "docs/setup.md", "Migrations/0042_accounts.sql", "Parser/Tokens.swift"]
                feed.append(FeedItem(id: "g\(i)", kind: .tool, title: "Read", text: files[(i - 1) % files.count], time: Date()))
            }
            return feed
        }
        return [
            make(1, "🚀 Ship the billing fix", "busy", "claude-fable-5-2", context: 362_000, subagents: 3, idleMinutes: 3, pace: 2_400, replies: 84),
            make(2, "Refactor the scanner", "idle", "claude-opus-5-5", context: 60_000, subagents: 0, idleMinutes: 0.1, replies: 12),
            make(3, "🐛 Flaky test hunt", "waiting_for_input", "claude-sonnet-5-5", context: 170_000, subagents: 0, idleMinutes: 1, replies: 41),
            make(4, "Docs pass", "idle", "claude-haiku-5-5", context: 230_000, subagents: 0, idleMinutes: 45, replies: 27),
            make(5, "Migration dry run", "busy", "claude-fable-5-2", context: 900_000, subagents: 1, idleMinutes: 12, pace: 900, writing: true, replies: 63),
            make(6, "Port the parser", "idle", "gpt-5.5-codex", context: 48_000, subagents: 0, idleMinutes: 4, replies: 9, provider: .codex),
            make(7, "Date parser tests", "busy", "qwen/qwen3-coder-next", context: 41_000, subagents: 0, idleMinutes: 2, pace: 600,
                 replies: 6, provider: .lmStudio),
        ]
    }
}
