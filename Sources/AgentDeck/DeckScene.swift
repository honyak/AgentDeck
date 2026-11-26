import SwiftUI

/// Four shades, darkest first, in the manner of an old handheld screen.
struct DeckPalette: Identifiable, Equatable {
    let id: String
    let name: String
    let shades: [Color]

    subscript(_ shade: Int) -> Color { shades[min(max(shade, 0), 3)] }

    private static func make(_ id: String, _ name: String, _ hex: [Int]) -> DeckPalette {
        DeckPalette(id: id, name: name, shades: hex.map {
            Color(red: Double(($0 >> 16) & 0xff) / 255, green: Double(($0 >> 8) & 0xff) / 255, blue: Double($0 & 0xff) / 255)
        })
    }

    static let all: [DeckPalette] = [
        make("classic", "Classic Green", [0x081820, 0x346856, 0x88c070, 0xe0f8d0]),
        make("harbor", "Harbor Blue", [0x0b1a2e, 0x26466d, 0x6fa8c7, 0xeaf6ff]),
        make("pocket", "Pocket Grey", [0x1e1e1e, 0x5a5a55, 0xa6a69c, 0xe6e6da]),
        make("amber", "Amber", [0x2b1700, 0x7a4a00, 0xe09a1f, 0xffe7a6]),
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
        let x: Int
        let y: Int
        let walking: Bool
        let facingRight: Bool
    }

    /// The ship's cat patrols the lower rail and stops for a sit at each end. When someone
    /// is waiting on you it sits on their desk instead, until you answer.
    func cat(at t: Double, keeping watch: String? = nil) -> CatPlace? {
        if let cell = cells.first(where: { $0.id == watch }) {
            return CatPlace(x: cell.deskX, y: cell.deskY - 4, walking: false, facingRight: false)
        }
        let span = hullR - hullL - 50
        guard span > 40 else { return nil }
        let cycle = t.truncatingRemainder(dividingBy: 64) / 64
        let y = hullBottom - 13, left = hullL + 22
        if cycle < 0.4 { return CatPlace(x: left + Int(cycle / 0.4 * Double(span)), y: y, walking: true, facingRight: true) }
        if cycle < 0.5 { return CatPlace(x: left + span + 2, y: y, walking: false, facingRight: true) }
        if cycle < 0.9 { return CatPlace(x: left + Int((1 - (cycle - 0.5) / 0.4) * Double(span)), y: y, walking: true, facingRight: false) }
        return CatPlace(x: left, y: y, walking: false, facingRight: false)
    }

    func hitsCat(_ point: CGPoint, t: Double, keeping watch: String? = nil) -> Bool {
        guard let c = cat(at: t, keeping: watch) else { return false }
        let x = Int(point.x / scale), y = Int(point.y / scale)
        return x >= c.x - 5 && x <= c.x + 17 && y >= c.y - 7 && y <= c.y + 11
    }

    func hitsHelm(_ point: CGPoint) -> Bool {
        let x = Int(point.x / scale), y = Int(point.y / scale), mid = (hullTop + hullBottom) / 2
        return x >= hullL + 3 && x <= hullL + 27 && abs(y - mid) <= 12
    }

    /// Left and right edge of the deck on row `y`: a rounded stern and a pointed bow.
    func edges(_ y: Int) -> (l: Int, r: Int) {
        let half = Double(hullBottom - hullTop) / 2
        let mid = Double(hullTop) + half
        let d = min(1, abs(Double(y) + 0.5 - mid) / half)
        return (hullL + Int(5 * pow(d, 4)), hullR + Int(Double(Self.bowLen) * (1 - pow(d, 1.7))))
    }
}

/// Keeps the sea scrolling smoothly while the ship's speed changes.
final class DeckMotion {
    var phase = 0.0
    var last: Date?

    func advance(to date: Date, speed: Double) {
        if let last { phase += speed * min(0.5, max(0, date.timeIntervalSince(last))) }
        last = date
    }
}

/// The ship, drawn fresh each frame from the sessions. Nothing here keeps state.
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

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: false) { ctx, size in
            let working = sessions.contains { $0.state == .working }
            // Square root, so one busy agent already moves the ship and ten do not blur it.
            let drive = working ? min(1, (Double(max(pace, 0)) / 20_000).squareRoot()) : 0
            motion.advance(to: date, speed: working ? 8 + 36 * drive : 0)
            DeckPainter(ctx: ctx, layout: layout, pal: palette, t: date.timeIntervalSinceReferenceDate,
                        phase: motion.phase, underWay: working, storm: storm, drive: drive)
                .paint(sessions: sessions, size: size, selected: selected, hovered: hovered, now: date,
                       lifted: lifted, meow: meow, helmHovered: helmHovered, rations: rations, unread: unread)
        }
    }
}

struct DeckPainter {
    let ctx: GraphicsContext
    let layout: DeckLayout
    let pal: DeckPalette
    let t: Double
    let phase: Double
    let underWay: Bool
    var storm = 0.0
    /// 0...1: how hard the crew is producing. Lengthens the wake.
    var drive = 0.0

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
        ctx.fill(Path(pixelRect(x, y, w, h)), with: .color(pal[shade]))
    }

    /// Rows of "0123" shade digits; anything else is see-through.
    private func sprite(_ rows: [String], _ x: Int, _ y: Int, flipped: Bool = false) {
        for (r, source) in rows.enumerated() {
            let row = flipped ? String(source.reversed()) : source
            var runStart = 0, runShade = -1, c = 0
            for ch in row.utf8 {
                let shade = (ch >= 48 && ch <= 51) ? Int(ch) - 48 : -1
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
               rations: [Double] = [], unread: Set<String> = []) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(pal[1]))
        sea()
        whale()
        wake()
        hull(helmHovered: helmHovered, rations: rations)
        rain()                                                         // under the crew, so labels stay clean
        for (i, session) in sessions.enumerated() where i < layout.cells.count {
            station(session, layout.cells[i], selected: session.id == selected, hovered: session.id == hovered,
                    lifted: session.id == lifted?.id, unread: unread.contains(session.id), now: now)
        }
        // Spare places on deck get a cargo hatch rather than bare boards.
        if let last = layout.cells.last, let first = layout.cells.first, !sessions.isEmpty {
            var x = last.x + last.w
            while x + last.w <= layout.hullR, last.y > first.y || layout.cells.count == 1 {
                hatch(x + (last.w - 34) / 2, last.y + 28)
                x += last.w
            }
        }
        cat(meow: meow, keeping: DeckCrew.longestWaiting(sessions))
        if let lifted, let session = sessions.first(where: { $0.id == lifted.id }) {
            let x = Int(lifted.at.x / s) - 7, y = Int(lifted.at.y / s) - 12
            px(x + 2, y + 19, 10, 2, 2)                                // shadow under the dangling feet
            crew(session, x: x, y: y, eyesClosed: false, waving: false, walking: true)
        }
        if sessions.isEmpty {
            let mid = CGPoint(x: CGFloat(layout.hullL + layout.hullR) / 2 * s, y: CGFloat(layout.hullTop + layout.hullBottom) / 2 * s)
            ctx.draw(Text("No crew aboard. Press ⌘N to sign some on.")
                .font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(pal[0]), at: mid)
        }
    }

    /// Rain when a plan limit is nearly spent: heavier the closer it gets.
    private func rain() {
        guard storm > 0 else { return }
        let drops = Int(storm * Double(layout.vw * layout.vh) / 560) + 6
        var rain = Path()
        for i in 0..<drops {
            let h = Self.hash(i, 911)
            let x = ((h % (layout.vw + 60)) - frame * 3 % (layout.vw + 60) + layout.vw + 60) % (layout.vw + 60)
            let y = ((h >> 9) % layout.vh + frame * 7) % layout.vh
            rain.addRect(pixelRect(x, y, 1, 2))
            rain.addRect(pixelRect(x - 1, y + 2, 1, 2))
        }
        ctx.fill(rain, with: .color(pal[2]))
    }

    private func sea() {
        let shift = Int(phase)
        let first = shift / 28 - 1
        // Waves never overlap one another. Batch each shade instead of issuing
        // thousands of individual Canvas fills on a large display every frame.
        var waves = Path(), glints = Path()
        for k in first...(first + layout.vw / 28 + 2) {
            for gy in 0...(layout.vh / 14) {
                let h = Self.hash(k, gy)
                guard h % 100 < 46 + Int(storm * 34) else { continue }
                let x = k * 28 - shift + (h >> 8) % 14, y = gy * 14 + (h >> 12) % 8
                if h % 100 < 5 {
                    if (frame / 3 + h) % 3 == 0 { glints.addRect(pixelRect(x, y, 1, 1)) }
                    else { waves.addRect(pixelRect(x, y, 1, 1)) }
                } else if (frame / 5 + h) % 2 == 0 {
                    waves.addRect(pixelRect(x + 1, y, 2, 1))
                    waves.addRect(pixelRect(x, y + 1, 1, 1))
                    waves.addRect(pixelRect(x + 3, y + 1, 1, 1))
                } else {
                    waves.addRect(pixelRect(x, y, 1, 1))
                    waves.addRect(pixelRect(x + 3, y, 1, 1))
                    waves.addRect(pixelRect(x + 1, y + 1, 2, 1))
                }
            }
        }
        ctx.fill(waves, with: .color(pal[2]))
        ctx.fill(glints, with: .color(pal[3]))
    }

    private static let whaleRows = [
        "....000000......",
        "..0000000000..0.",
        ".000000000000.00",
        "0030000000000000",
        ".02222222222200.",
    ]

    /// Swims past in the open water above the ship about once a minute.
    private func whale() {
        guard layout.hullTop >= 20 else { return }
        let u = t.truncatingRemainder(dividingBy: 55) / 55
        guard u < 0.45 else { return }
        let x = layout.vw + 20 - Int(u / 0.45 * Double(layout.vw + 60))
        let y = layout.hullTop / 2 - 1
        sprite(Self.whaleRows, x, y)
        if Int(t) % 5 < 2 {
            let up = frame % 2
            px(x + 3, y - 2 - up, 1, 2, 3); px(x + 2, y - 4 - up, 1, 1, 3); px(x + 4, y - 4 - up, 1, 1, 3)
        }
    }

    private func wake() {
        guard underWay else { return }
        let mid = (layout.hullTop + layout.hullBottom) / 2
        let slide = Int(phase) % 12
        for k in 0..<(3 + Int((drive * 8).rounded())) {
            let x = layout.hullL - 8 - k * 12 - slide
            px(x, layout.hullTop + 3 - k * 3, 6, 1, 3)
            px(x, layout.hullBottom - 2 + k * 3, 6, 1, 3)
            px(x + 3, mid + ((k + frame / 2) % 3 - 1) * 5, 4, 1, 2)
        }
        let tip = layout.hullR + DeckLayout.bowLen + 2
        for i in 0..<3 {
            let flick = (frame / 2 + i) % 2
            px(tip - i * 5 + flick, mid - 4 - i * 4, 2, 1, 3)
            px(tip - i * 5 + flick, mid + 3 + i * 4, 2, 1, 3)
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
        px(x + 1, y + 12, 9, 1, 2)                                   // shadow on the boards
        px(x + 2, y, 6, 12, 0); px(x + 1, y + 1, 8, 10, 0); px(x, y + 2, 10, 8, 0)
        px(x + 2, y + 1, 6, 10, 3); px(x + 1, y + 2, 8, 8, 3)
        let low = used >= 80
        let level = used >= 100 ? 0 : max(1, Int(((100 - min(max(used, 0), 100)) / 10).rounded()))
        if level > 0, !(low && (frame / 4) % 2 == 0) {               // the last of it flickers
            for row in (y + 11 - level)...(y + 10) {                  // narrower at the rounded top and bottom
                let narrow = row == y + 1 || row == y + 10
                px(x + (narrow ? 2 : 1), row, narrow ? 6 : 8, 1, 1)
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
        ctx.fill(rails, with: .color(pal[1]))
        ctx.fill(boards, with: .color(pal[3]))
        ctx.fill(seams, with: .color(pal[2]))
        // Butt joints, staggered board to board.
        var row = 0, joints = Path()
        for y in stride(from: top + 3, to: bottom - 10, by: 8) {
            let e = layout.edges(y + 3)
            for x in stride(from: layout.hullL + 12 + (row * 37) % 96, to: e.r - 6, by: 96) where x > e.l + 4 {
                joints.addRect(pixelRect(x, y, 1, 7))
            }
            row += 1
        }
        ctx.fill(joints, with: .color(pal[2]))
        // Rail posts.
        var posts = Path()
        for x in stride(from: layout.hullL + 8, to: layout.hullR, by: 12) {
            posts.addRect(pixelRect(x, top + 1, 2, 1))
            posts.addRect(pixelRect(x, bottom - 2, 2, 1))
        }
        ctx.fill(posts, with: .color(pal[0]))
        let mid = (top + bottom) / 2
        sprite(Self.wheelRows, layout.hullL + 9, mid - 6)
        if helmHovered {
            let bob = (frame / 3) % 2, x = layout.hullL + 12, y = mid - 13 + bob
            px(x, y, 7, 1, 0); px(x + 1, y + 1, 5, 1, 0); px(x + 2, y + 2, 3, 1, 0); px(x + 3, y + 3, 1, 1, 0)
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
        guard let place = layout.cat(at: t, keeping: watch) else { return }
        let x = place.x, y = place.y
        if place.walking {
            sprite(Self.catRows, x, y, flipped: !place.facingRight)
            let step = (frame / 2) % 2
            px(x + 2 + step, y + 6, 1, 1, 0); px(x + 4 - step, y + 6, 1, 1, 0)
            px(x + 8 + step, y + 6, 1, 1, 0); px(x + 10 - step, y + 6, 1, 1, 0)
        } else {
            sprite(Self.catSitting, x, y - 1, flipped: !place.facingRight)
            let flick = (frame / 4) % 2
            px(place.facingRight ? x - 1 - flick : x + 8 + flick, y + 5 - flick, 1, 1, 0)   // tail
        }
        if meow {
            let bx = x, by = y - 14
            px(bx + 1, by, 10, 1, 0); px(bx, by + 1, 12, 8, 0); px(bx + 1, by + 9, 10, 1, 0)
            px(bx + 1, by + 1, 10, 8, 3); px(bx + 4, by + 10, 3, 1, 0); px(bx + 5, by + 11, 1, 1, 0)
            px(bx + 3, by + 3, 2, 2, 0); px(bx + 7, by + 3, 2, 2, 0); px(bx + 3, by + 4, 6, 2, 0)
            px(bx + 4, by + 6, 4, 1, 0); px(bx + 5, by + 7, 2, 1, 0)                         // a heart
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
        if session.provider == .codex {
            sprite(Self.headset, x, y - 1)
        } else if model.contains("fable") || model.contains("mythos") {
            sprite(Self.captainHat, x, y - 2)
        } else if model.contains("opus") {
            sprite(Self.bandana, x, y)
        } else if model.contains("sonnet") {
            sprite(Self.cap, x, y)
        }
    }

    /// A sealed report left on the desk: this one finished a turn you have not read.
    private func letter(_ x: Int, _ y: Int) {
        let lift = (frame / 6) % 2
        outlined(x, y - lift, 11, 8, fill: 3)
        for (dx, dy) in [(1, 1), (2, 2), (3, 3), (4, 4), (5, 5), (6, 4), (7, 3), (8, 2), (9, 1)] { px(x + dx, y - lift + dy, 1, 1, 0) }
        px(x + 4, y - lift + 4, 3, 2, 0)                             // the seal
    }

    private func desk(_ x: Int, _ y: Int, working: Bool, open: Bool) {
        px(x + 1, y + 14, 28, 1, 2)                                  // shadow on the boards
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
        if working { px(x + 24 + (frame / 3) % 2, y - 1 - (frame / 3) % 2, 1, 1, 1) }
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
        case tool(String?)
    }

    private func bubble(_ x: Int, _ y: Int, _ kind: Bubble) {
        var flash = false
        if case .alert = kind { flash = (frame / 4) % 2 == 0 }
        px(x + 1, y, 10, 1, 0); px(x, y + 1, 12, 8, 0); px(x + 1, y + 9, 10, 1, 0)
        px(x + 1, y + 1, 10, 8, flash ? 0 : 3)
        px(x + 4, y + 10, 3, 1, 0); px(x + 5, y + 11, 1, 1, 0)
        let ink = flash ? 3 : 0
        switch kind {
        case .alert:
            px(x + 5, y + 2, 2, 4, ink); px(x + 5, y + 7, 2, 1, ink)
        case .done:
            for (dx, dy) in [(2, 5), (3, 6), (4, 7), (5, 6), (6, 5), (7, 4), (8, 3)] { px(x + dx, y + dy - 1, 1, 2, ink) }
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
            let hot = fraction >= 0.8 && i == count - 1 && (frame / 4) % 2 == 0
            outlined(x, y, 9, 8, fill: hot ? 3 : 2)
            px(x + 1, y + 3, 7, 1, 1); px(x + 4, y + 1, 1, 6, 1)
        }
    }

    private func gulls(_ count: Int, _ cell: DeckLayout.Cell, seed: Int) {
        let n = min(count, 6)
        guard n > 0 else { return }
        for g in 0..<n {
            let angle = t * 1.1 + Double(g) * 2 * .pi / Double(n) + Double(seed % 7)
            let x = cell.x + cell.w / 2 - 2 + Int(cos(angle) * Double(cell.w / 2 - 10))
            let y = cell.y + 18 + Int(sin(angle) * 11)
            if (frame + g) % 4 < 2 {
                px(x, y, 1, 1, 0); px(x + 4, y, 1, 1, 0); px(x + 1, y + 1, 3, 1, 0); px(x + 2, y + 2, 1, 1, 1)
            } else {
                px(x, y + 1, 5, 1, 0); px(x + 2, y + 2, 1, 1, 1)
            }
        }
    }

    private func station(_ session: AgentSession, _ cell: DeckLayout.Cell, selected: Bool, hovered: Bool, lifted: Bool,
                         unread: Bool = false, now: Date) {
        let seed = Self.hash(session.sessionId)
        let deskX = cell.deskX, deskY = cell.deskY
        let state = session.state
        let idleFor = now.timeIntervalSince(session.statusUpdatedAt)

        if selected || hovered {
            let shade = selected ? 0 : 1, x0 = cell.x + 2, y0 = cell.y + 2, x1 = cell.x + cell.w - 3, y1 = cell.y + DeckLayout.cellH - 4
            for (cx, cy, dx, dy) in [(x0, y0, 1, 1), (x1, y0, -1, 1), (x0, y1, 1, -1), (x1, y1, -1, -1)] {
                px(dx > 0 ? cx : cx - 6, cy, 7, 1, shade)
                px(cx, dy > 0 ? cy : cy - 6, 1, 7, shade)
            }
        }
        cargo(session, deskX: deskX, deskY: deskY)
        if session.remoteControlOn {                                   // signal lamp: Remote Control is on
            px(deskX + 1, deskY - 7, 1, 7, 0)
            px(deskX, deskY - 9, 3, 2, frame % 8 < 4 ? 0 : 2)
        }

        var headX = deskX + 8, headY = deskY - 12
        switch state {
        case .working:
            headY += (frame / 4) % 2
            if !lifted { crew(session, x: headX, y: headY, eyesClosed: (frame + seed) % 40 < 2, waving: false) }
            desk(deskX, deskY, working: !lifted, open: true)
            if !lifted {
                // What it is doing this moment: writing a reply, using a tool, or still thinking.
                let last = session.info.feed.last { $0.kind != .note }
                bubble(headX + 1, headY - 14, last?.kind == .assistant ? .writing : .tool(last?.kind == .tool ? last?.title : nil))
            }
        case .needsYou:
            desk(deskX, deskY, working: false, open: true)
            headX = deskX + 33
            headY = deskY - 6 - ((frame / 2) % 2) * 2
            if !lifted {
                crew(session, x: headX, y: headY, eyesClosed: false, waving: true)
                bubble(headX + 1, headY - 14, .alert)
            }
        default:
            let asleep = idleFor > 600
            let fresh = state == .idle && idleFor < 12                 // just finished a turn
            desk(deskX, deskY, working: false, open: false)
            if unread { letter(deskX + 1, deskY - 5) }
            headX = deskX + 33
            var walking = false
            if !asleep, !fresh {
                // A short stroll beside the desk: out, pause, back, pause.
                let reach = Double(max(0, min(10, cell.x + cell.w - headX - 15)))
                let c = (t + Double(seed % 16)).truncatingRemainder(dividingBy: 11)
                if c < 2 { headX += Int(c / 2 * reach); walking = reach > 0 }
                else if c < 5 { headX += Int(reach) }
                else if c < 7 { headX += Int((7 - c) / 2 * reach); walking = reach > 0 }
            }
            headY = deskY - 6 - (fresh ? ((frame / 2) % 2) * 2 : 0)
            if !lifted {
                crew(session, x: headX, y: headY, eyesClosed: asleep || (frame + seed) % 40 < 2, waving: false, walking: walking)
                if fresh { bubble(headX + 1, headY - 14, .done) }
                if asleep {
                    for i in 0..<3 {
                        let zx = headX + 13 + i * 4, zy = headY - 2 - i * 5 - (frame / 4) % 3
                        px(zx, zy, 3, 1, 0); px(zx + 1, zy + 1, 1, 1, 0); px(zx, zy + 2, 3, 1, 0)
                    }
                }
            }
        }
        gulls(session.runningSubagents, cell, seed: seed)

        if (selected || hovered) && !lifted {
            let bob = (frame / 3) % 2, x = headX + 3, y = headY - 22 + bob
            px(x, y, 7, 1, 0); px(x + 1, y + 1, 5, 1, 0); px(x + 2, y + 2, 3, 1, 0); px(x + 3, y + 3, 1, 1, 0)
        }

        // Labels are real text so names stay readable at any size.
        let fontSize = min(13, max(9, 4.4 * s))
        let small = Font.system(size: fontSize - 1.5, weight: .semibold, design: .monospaced)
        let centre = CGFloat(cell.x) * s + CGFloat(cell.w) * s / 2
        let top = CGFloat(deskY + 18) * s
        let fits = max(6, Int(CGFloat(cell.w) * s / (fontSize * 0.64)) - 1)
        // An emoji is drawn two columns wide, so it counts as two.
        func clipped(_ text: String, _ limit: Int) -> String {
            var used = 0, kept = ""
            for ch in text {
                used += ch.unicodeScalars.contains { $0.properties.isEmojiPresentation } ? 2 : 1
                if used > limit - 1, kept.count < text.count - 1 { return kept + "…" }
                kept.append(ch)
            }
            return kept
        }
        ctx.draw(Text(clipped(session.displayTitle, fits)).font(.system(size: fontSize, weight: .bold, design: .monospaced)).foregroundColor(pal[0]),
                 at: CGPoint(x: centre, y: top), anchor: .top)
        let minutes = Int(max(0, idleFor)) / 60
        let ago = minutes < 1 ? "NOW" : minutes < 60 ? "\(minutes)M" : "\(minutes / 60)H\(minutes % 60)M"
        let status = "\(state.label.uppercased()) \(ago) · \(Format.modelName(session.info.model).uppercased()) · \(session.contextPercent)"
        ctx.draw(Text(clipped(status, fits + 2)).font(small).foregroundColor(pal[1]),
                 at: CGPoint(x: centre, y: top + fontSize + 3), anchor: .top)
        // What they are doing this minute, while they are doing it.
        if state == .working, let activity = session.info.currentActivity {
            ctx.draw(Text(clipped(activity, fits + 2)).font(small).foregroundColor(pal[1]),
                     at: CGPoint(x: centre, y: top + fontSize * 2 + 4), anchor: .top)
        }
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
                  pace: Int = 0, writing: Bool = false, codex: Bool = false) -> AgentSession {
            var info = TranscriptInfo()
            info.title = name
            info.model = model
            info.contextTokens = context
            let at = Date().addingTimeInterval(-idleMinutes * 60)
            info.feed = [
                FeedItem(id: "u\(i)", kind: .user, title: "", text: "Why does the model show as a dash on long chats? Fix it and tell me what changed.", time: at.addingTimeInterval(-240)),
                FeedItem(id: "a\(i)", kind: .assistant, title: "", text: "I'll look at how the transcript tail is read.", time: at.addingTimeInterval(-230)),
                FeedItem(id: "t\(i)a", kind: .tool, title: "Read", text: "AgentDeck/Scanner.swift", time: at),
                FeedItem(id: "t\(i)b", kind: .tool, title: "Grep", text: "infoCache", time: at),
                FeedItem(id: "t\(i)c", kind: .tool, title: "Edit", text: "AgentDeck/Scanner.swift", time: at),
                FeedItem(id: "t\(i)d", kind: .tool, title: "Bash", text: "swift test", time: at, failed: true),
                FeedItem(id: "t\(i)e", kind: .tool, title: "Edit", text: "AgentDeck/Scanner.swift", time: at),
                FeedItem(id: "t\(i)f", kind: .tool, title: "Bash", text: "swift test", time: at),
                FeedItem(id: "r\(i)", kind: .assistant, title: "", text: reply, time: at),
                FeedItem(id: "n\(i)", kind: .note, title: "", text: "Conversation compacted", time: at),
                FeedItem(id: "v\(i)", kind: .user, title: "", text: "/model opus", time: at),
                FeedItem(id: "w\(i)", kind: .assistant, title: "", text: "Switched. Building the release now.", time: at),
            ]
            if !writing {
                info.feed.append(FeedItem(id: "f\(i)", kind: .tool, title: "Bash", text: "swift build -c release", time: Date()))
                info.feed.append(FeedItem(id: "g\(i)", kind: .tool, title: "Read", text: "AgentDeck/DeckScene.swift", time: Date()))
            }
            let subs = (0..<subagents).map {
                Subagent(id: "s\(i)-\($0)", description: "Helper \($0)", agentType: "Explore", model: model, finished: false, lastActivity: Date())
            }
            var usage = UsageSnapshot()
            usage.perMinuteOutput[58] = pace
            return AgentSession(pid: Int32(1000 + i), sessionId: "demo-session-\(i * 7919)", cwd: "/tmp/demo", name: name, status: status,
                                kind: "interactive", version: "0", startedAt: Date().addingTimeInterval(-3600),
                                statusUpdatedAt: at, tty: nil, transcriptPath: nil,
                                info: info, subagents: subs, usage: usage, provider: codex ? .codex : .claude)
        }
        return [
            make(1, "🚀 Ship the billing fix", "busy", "claude-fable-5-2", context: 362_000, subagents: 3, idleMinutes: 3, pace: 2_400),
            make(2, "Refactor the scanner", "idle", "claude-opus-5-5", context: 60_000, subagents: 0, idleMinutes: 0.1),
            make(3, "🐛 Flaky test hunt", "waiting_for_input", "claude-sonnet-5-5", context: 170_000, subagents: 0, idleMinutes: 1),
            make(4, "Docs pass", "idle", "claude-haiku-5-5", context: 20_000, subagents: 0, idleMinutes: 45),
            make(5, "Migration dry run", "busy", "claude-fable-5-2", context: 900_000, subagents: 1, idleMinutes: 12, pace: 900, writing: true),
            make(6, "Port the parser", "idle", "gpt-5.5-codex", context: 48_000, subagents: 0, idleMinutes: 4, codex: true),
        ]
    }
}
