import SwiftUI

/// The Deck can be a different place altogether. Every world draws the same things about
/// the same agents, each in its own manner: the ship in pixels, the others in smooth shapes.
enum DeckWorld: String, CaseIterable, Identifiable {
    case ship, space, zoo, kitchen, camp

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ship: return "The Ship"
        case .space: return "Space Station"
        case .zoo: return "The Zoo"
        case .kitchen: return "The Kitchen"
        case .camp: return "Campsite"
        }
    }

    /// A world other than the ship brings its own colours for the bars, panels and cards.
    var palette: DeckPalette? {
        switch self {
        case .ship: return nil
        case .space: return DeckPalette.named("night")
        case .zoo: return DeckPalette.meadow
        case .kitchen: return DeckPalette.copper
        case .camp: return DeckPalette.ember
        }
    }

    /// Dark places draw their marks in light ink.
    var dark: Bool { self == .space || self == .camp }

    var name: String {
        switch self {
        case .ship: return "S.S. AGENTDECK"
        case .space: return "AGENTDECK STATION"
        case .zoo: return "AGENTDECK ZOO"
        case .kitchen: return "AGENTDECK KITCHEN"
        case .camp: return "CAMP AGENTDECK"
        }
    }

    /// What the top bar calls the three states of the whole place.
    func status(working: Int, total: Int, pace: String) -> String {
        let words: (empty: String, quiet: String, busy: String)
        switch self {
        case .ship: words = ("IN PORT", "AT ANCHOR", "UNDER WAY")
        case .space: words = ("DOCKED", "IN ORBIT", "AT WARP")
        case .zoo: words = ("CLOSED FOR THE NIGHT", "QUIET", "OPEN")
        case .kitchen: words = ("CLOSED", "BETWEEN SERVICES", "IN SERVICE")
        case .camp: words = ("NOBODY AT CAMP", "EMBERS", "FIRES LIT")
        }
        if total == 0 { return words.empty }
        if working == 0 { return "\(words.quiet) · NO ACTIVE TURNS" }
        return "\(words.busy) · \(working)/\(total) AT WORK · \(pace) TOK/MIN"
    }

    /// What the top bar says when a plan limit is nearly spent.
    var stormLabel: String {
        switch self {
        case .ship: return "STORM"
        case .space: return "SOLAR STORM"
        case .zoo, .camp: return "RAIN"
        case .kitchen: return "SMOKE"
        }
    }

    /// The line along the bottom: who to click, and what the two fixtures are called here.
    var hint: String {
        let (who, bridge, bell): (String, String, String)
        switch self {
        case .ship: (who, bridge, bell) = ("a crew member", "Wheel", "Bell")
        case .space: (who, bridge, bell) = ("an astronaut", "Dish", "Beacon")
        case .zoo: (who, bridge, bell) = ("an animal", "Tent", "Bell")
        case .kitchen: (who, bridge, bell) = ("a chef", "Clipboard", "Service bell")
        case .camp: (who, bridge, bell) = ("a camper", "Map", "Bell")
        }
        return "Click \(who) to talk  ·  \(bridge): the bridge  ·  \(bell): who needs you  ·  Drag to reorder  ·  Drop files to attach  ·  KEY explains it all"
    }
}

extension DeckPalette {
    private static func theme(_ id: String, _ name: String, _ hex: [Int], dark: Bool = false) -> DeckPalette {
        func colour(_ h: Int) -> Color {
            Color(red: Double((h >> 16) & 0xff) / 255, green: Double((h >> 8) & 0xff) / 255, blue: Double(h & 0xff) / 255)
        }
        return DeckPalette(id: id, name: name, shades: hex.prefix(4).map(colour), sea: colour(hex[4]), crest: colour(hex[5]),
                           foam: colour(hex[6]), dark: dark)
    }

    /// The zoo's panels and cards: leaf greens on cream.
    static let meadow = theme("meadow", "Meadow", [0x1c3826, 0x4d7a4d, 0xb8db9e, 0xfafced, 0x8fc778, 0x78b366, 0xffffff])
    /// The kitchen's: copper and cream.
    static let copper = theme("copper", "Copper", [0x2b2118, 0x8a6a4f, 0xe6d3b8, 0xfffaf0, 0xf3e7d3, 0xd9c3a1, 0xffffff])
    /// The campsite's: firelight on a dark evening.
    static let ember = theme("ember", "Ember", [0xffe9c7, 0xd9a066, 0x5a3b4a, 0x241a2e, 0x1b1530, 0x3a2a4a, 0xffd28a], dark: true)
}

/// Draws the worlds that are not the ship. Positions are in the layout's virtual pixels,
/// like the ship's, but everything is drawn as smooth shapes at whatever size that comes to.
struct WorldPainter {
    var ctx: GraphicsContext
    let layout: DeckLayout
    let world: DeckWorld
    let pal: DeckPalette
    let t: Double
    let phase: Double
    var way = 0.0
    var storm = 0.0
    var still = false
    var activityLine = true

    private var s: CGFloat { layout.scale }
    private var glide: Double { still ? 0 : t }
    private func swing(_ hz: Double, _ offset: Double = 0) -> Double { sin((glide * hz + offset) * 2 * .pi) }
    private func pulse(_ hz: Double, _ offset: Double = 0) -> Double { (swing(hz, offset) + 1) / 2 }
    private func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * s, y: y * s) }
    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x * s, y: y * s, width: w * s, height: h * s) }
    private func oval(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Path { Path(ellipseIn: box(cx - rx, cy - ry, rx * 2, ry * 2)) }
    private func rgb(_ hex: Int, _ opacity: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255).opacity(opacity)
    }

    private func emoji(_ glyph: String, _ x: Double, _ y: Double, size: Double, opacity: Double = 1, flipped: Bool = false, turn: Double = 0) {
        var c = ctx
        c.opacity = min(1, max(0, opacity))
        c.translateBy(x: x * s, y: y * s)
        if turn != 0 { c.rotate(by: .radians(turn)) }
        if flipped { c.scaleBy(x: -1, y: 1) }
        c.draw(Text(glyph).font(.system(size: size * s)), at: .zero)
    }

    private func symbol(_ name: String, _ x: Double, _ y: Double, size: Double, color: Color) {
        var mark = ctx.resolve(Image(systemName: name))
        mark.shading = .color(color)
        let scale = size * s / max(mark.size.width, mark.size.height, 1)
        ctx.draw(mark, in: CGRect(x: x * s - mark.size.width * scale / 2, y: y * s - mark.size.height * scale / 2,
                                  width: mark.size.width * scale, height: mark.size.height * scale))
    }

    /// The colour that stands for a chat's model in every world.
    private func accent(_ session: AgentSession) -> Color {
        session.provider == .codex ? rgb(0x30c7b5) : Format.modelColor(session.info.model)
    }

    /// The symbol for what a working agent is doing this moment.
    private func doing(_ session: AgentSession) -> (symbol: String, failed: Bool) {
        guard let last = session.info.feed.last(where: { $0.kind != .note }) else { return ("ellipsis", false) }
        if last.kind == .assistant { return ("text.alignleft", false) }
        if last.failed { return ("xmark", true) }
        let tool = last.kind == .tool ? last.title.lowercased() : ""
        if tool.contains("bash") || tool.contains("shell") || tool.contains("terminal") { return ("terminal", false) }
        if tool.contains("web") || tool.contains("chrome") || tool.contains("fetch") { return ("globe", false) }
        if tool.contains("edit") || tool.contains("write") || tool.contains("file") { return ("pencil", false) }
        if tool.contains("read") || tool.contains("grep") || tool.contains("glob") || tool.contains("search") { return ("magnifyingglass", false) }
        if tool.contains("agent") || tool.contains("task") || tool.contains("workflow") { return ("person.2.fill", false) }
        return ("ellipsis", false)
    }

    // MARK: scene

    func paint(sessions: [AgentSession], size: CGSize, selected: String?, hovered: String?, now: Date,
               lifted: (id: String, at: CGPoint)? = nil, helmHovered: Bool = false, rations: [Double] = [],
               unread: Set<String> = [], rung: Double = 0, splash: Double? = nil, ripples: [DeckRipple] = []) {
        let needy = sessions.contains { $0.state == .needsYou }
        switch world {
        case .space: spaceBackdrop(size)
        case .kitchen: kitchenBackdrop(size)
        case .camp: campBackdrop(size, sessions: sessions)
        case .zoo, .ship: zooBackdrop(size)                              // the ship has its own painter and never comes here
        }
        for mark in ripples where !still { sparkle(at: mark.at, age: now.timeIntervalSince(mark.began) / DeckRipple.life) }
        passer(splash: splash)
        gauges(rations)
        bridge(hovered: helmHovered)
        bell(rung: rung, swaying: needy)
        weather(size)
        let cards = DeckPainter(ctx: ctx, layout: layout, pal: pal, t: t, phase: phase, way: way, storm: storm, still: still,
                                activityLine: activityLine)
        for (i, session) in sessions.enumerated() where i < layout.cells.count {
            let cell = layout.cells[i]
            let isSelected = session.id == selected, isHovered = session.id == hovered
            if isSelected || isHovered { brackets(cell, strong: isSelected) }
            let seed = DeckPainter.hash(session.sessionId)
            let idleFor = now.timeIntervalSince(session.statusUpdatedAt)
            if session.id != lifted?.id {
                switch world {
                case .space: pod(session, cell, seed: seed, idleFor: idleFor, unread: unread.contains(session.id), now: now)
                case .kitchen: station(session, cell, seed: seed, idleFor: idleFor, unread: unread.contains(session.id), now: now)
                case .camp: pitch(session, cell, seed: seed, idleFor: idleFor, unread: unread.contains(session.id), now: now)
                case .zoo, .ship: paddock(session, cell, seed: seed, idleFor: idleFor, unread: unread.contains(session.id), now: now)
                }
            }
            cards.nameplate(session, cell, selected: isSelected, unread: unread.contains(session.id), idleFor: idleFor)
        }
        if let lifted, let session = sessions.first(where: { $0.id == lifted.id }) {
            let x = Double(lifted.at.x / s), y = Double(lifted.at.y / s)
            let seed = DeckPainter.hash(session.sessionId)
            switch world {
            case .space: astronaut(x, y, accent: accent(session), tilt: swing(0.8) * 0.25, visor: rgb(0x5fd4ff))
            case .kitchen: emoji(Self.chef(seed), x, y, size: 17, turn: swing(1.2) * 0.2)
            case .camp: emoji(Self.camper(seed), x, y, size: 15, turn: swing(1.2) * 0.2)
            case .zoo, .ship: emoji(Self.animal(seed), x, y, size: 17, turn: swing(1.2) * 0.2)
            }
        }
        if sessions.isEmpty {
            let mid = CGPoint(x: CGFloat(layout.hullL + layout.hullR) / 2 * s, y: CGFloat(layout.hullTop + layout.hullBottom) / 2 * s)
            let nobody = world == .space ? "Nobody aboard. Press ⌘N to launch some." : world == .kitchen ? "Nobody on the line. Press ⌘N to call some in."
                : world == .camp ? "Nobody at camp. Press ⌘N to pitch a tent." : "No animals in today. Press ⌘N to bring some in."
            ctx.draw(Text(nobody).font(.system(size: 13, weight: .semibold)).foregroundColor(world.dark ? .white : pal[0]), at: mid)
        }
    }

    private func brackets(_ cell: DeckLayout.Cell, strong: Bool) {
        let color = (world.dark ? Color.white : pal[0]).opacity(strong ? 0.9 : 0.45)
        let x0 = Double(cell.x + 2), y0 = Double(cell.y + 2), x1 = Double(cell.x + cell.w - 2), y1 = Double(cell.y + DeckLayout.cellH - 4)
        var path = Path()
        for (cx, cy, dx, dy) in [(x0, y0, 1.0, 1.0), (x1, y0, -1.0, 1.0), (x0, y1, 1.0, -1.0), (x1, y1, -1.0, -1.0)] {
            path.move(to: pt(cx + dx * 7, cy)); path.addLine(to: pt(cx, cy)); path.addLine(to: pt(cx, cy + dy * 7))
        }
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: max(1.5, s * 0.6), lineCap: .round, lineJoin: .round))
    }

    /// A small tag over a station saying how many subagents the little things flying round it are.
    /// Left out when the scene is drawn so small that it would sit on the bubble below it.
    private func helpers(_ count: Int, _ cell: DeckLayout.Cell) {
        guard count > 0, s >= 1.5 else { return }
        let ink = world.dark ? Color.white.opacity(0.85) : pal[0].opacity(0.8)
        let size = min(11.5, max(8.5, 3.8 * s))
        let text = ctx.resolve(Text("\(count) subagent\(count == 1 ? "" : "s")").font(.system(size: size, weight: .semibold)).foregroundColor(ink))
        let wide = DeckTextWidths.width("g\(size)|\(count)") { text.measure(in: CGSize(width: 400, height: 40)).width }
        let mid = CGFloat(cell.x) * s + CGFloat(cell.w) * s / 2, y = CGFloat(cell.y + 3) * s
        let tag = CGRect(x: mid - wide / 2 - 6, y: y - 1, width: wide + 12, height: size + 5)
        ctx.fill(Path(roundedRect: tag, cornerRadius: tag.height / 2), with: .color(world.dark ? rgb(0x1b1f3b, 0.85) : pal[3].opacity(0.92)))
        ctx.draw(text, at: CGPoint(x: mid, y: tag.midY), anchor: .center)
    }

    /// A touch on empty space or grass: a ring of sparks that spreads and fades.
    private func sparkle(at point: CGPoint, age: Double) {
        guard age > 0, age < 1 else { return }
        let cx = Double(point.x / s), cy = Double(point.y / s)
        var path = Path()
        for step in 0..<10 {
            let angle = Double(step) / 10 * 2 * .pi + 0.3
            let r = 2 + age * 12
            path.addEllipse(in: box(cx + cos(angle) * r - 0.7, cy + sin(angle) * r - 0.7, 1.4, 1.4))
        }
        ctx.fill(path, with: .color((world.dark ? rgb(0xfff2a8) : world == .kitchen ? rgb(0xe8a23a) : Color.white).opacity(1 - age)))
    }

    /// Plan limits: fuel cells on the station, feed silos at the zoo. Each drains as its limit is spent.
    private func gauges(_ rations: [Double]) {
        let mid = Double(layout.hullTop + layout.hullBottom) / 2
        for (i, used) in rations.prefix(3).enumerated() {
            let x = Double(layout.hullR + 8 + i * 11), y = mid - 14, h = 28.0
            let left = max(0, min(1, 1 - used / 100))
            let low = used >= 80
            let tube = Path(roundedRect: box(x, y, 7, h), cornerRadius: 3.5 * s)
            ctx.fill(tube, with: .color(world.dark ? rgb(0x0e1330, 0.9) : rgb(0xffffff, 0.75)))
            let level = Path(roundedRect: box(x + 1, y + 1 + (h - 2) * (1 - left), 5, max(1, (h - 2) * left)), cornerRadius: 2.5 * s)
            let color = low ? rgb(0xff5a4d, 0.55 + 0.45 * pulse(0.8)) : world == .space ? rgb(0x45e0c0) : world == .camp ? rgb(0xffb347) : world == .kitchen ? rgb(0xc8553d) : rgb(0xf2b84b)
            ctx.fill(level, with: .color(color))
            ctx.stroke(tube, with: .color(world == .space ? rgb(0x8fa0ff, 0.8) : world == .camp ? rgb(0xffd28a, 0.7) : pal[0].opacity(0.7)), lineWidth: max(1, s * 0.4))
        }
    }

    // MARK: space

    private func spaceBackdrop(_ size: CGSize) {
        let all = Path(CGRect(origin: .zero, size: size))
        ctx.fill(all, with: .linearGradient(Gradient(colors: [rgb(0x070a1f), rgb(0x16103a), rgb(0x1f1238)]),
                                            startPoint: .zero, endPoint: CGPoint(x: size.width * 0.3, y: size.height)))
        // Nebulae: soft clouds of colour a long way off.
        for (i, hex) in [0x5b3fd6, 0x1fb6c9, 0xd6457f].enumerated() {
            let h = DeckPainter.hash(i, 77)
            let cx = Double(h % 1000) / 1000 * Double(layout.vw), cy = Double((h >> 10) % 1000) / 1000 * Double(layout.vh)
            let r = Double(layout.vw) * (0.22 + Double(i) * 0.05)
            ctx.fill(oval(cx, cy, r, r * 0.7), with: .radialGradient(Gradient(colors: [rgb(hex, 0.22), rgb(hex, 0)]),
                                                                     center: pt(cx, cy), startRadius: 0, endRadius: r * s))
        }
        // A planet low in one corner.
        let px = Double(layout.vw) - 14, py = Double(layout.vh) + 6, pr = 44.0
        ctx.fill(oval(px, py, pr, pr), with: .radialGradient(Gradient(colors: [rgb(0xffb86b), rgb(0xd9577a), rgb(0x4b2a7a)]),
                                                             center: pt(px - 16, py - 20), startRadius: 0, endRadius: pr * 1.3 * s))
        var ring = Path()
        ring.addEllipse(in: box(px - pr * 1.5, py - 9, pr * 3, 18))
        ctx.stroke(ring, with: .color(rgb(0xffe2b0, 0.35)), lineWidth: max(1, s * 0.9))

        // Three depths of stars. They drift, faster with the work being done, and stretch at speed.
        let stretch = way * 5
        for depth in 0..<3 {
            let speed = [0.25, 0.55, 1.0][depth]
            let shift = (phase * speed + glide * (0.6 + Double(depth) * 0.5)).truncatingRemainder(dividingBy: Double(layout.vw + 40))
            var stars = Path()
            let count = (layout.vw * layout.vh) / [900, 1500, 2600][depth]
            for i in 0..<count {
                let h = DeckPainter.hash(i, 300 + depth)
                var x = Double(h % 4096) / 4096 * Double(layout.vw + 40) - shift
                if x < -20 { x += Double(layout.vw + 40) }
                let y = Double((h >> 12) % 4096) / 4096 * Double(layout.vh)
                let size = [0.5, 0.8, 1.2][depth] * (0.7 + Double((h >> 5) & 7) / 10)
                stars.addRoundedRect(in: box(x, y, size + stretch * speed, size), cornerSize: CGSize(width: size * s / 2, height: size * s / 2))
            }
            ctx.fill(stars, with: .color(Color.white.opacity([0.35, 0.6, 0.9][depth] * (0.75 + 0.25 * pulse(0.2, Double(depth) / 3)))))
        }
        // A truss along each row joins the pods into one station.
        var rows = Set<Int>()
        for cell in layout.cells where rows.insert(cell.y).inserted {
            let y = Double(cell.deskY + 15)
            let first = layout.cells.filter { $0.y == cell.y }.map(\.x).min() ?? cell.x
            let last = layout.cells.filter { $0.y == cell.y }.map { $0.x + $0.w }.max() ?? cell.x + cell.w
            ctx.fill(Path(roundedRect: box(Double(first) + 8, y - 1, Double(last - first) - 16, 2), cornerRadius: s),
                     with: .color(rgb(0x6f7bd6, 0.35)))
        }
    }

    private func astronaut(_ x: Double, _ y: Double, accent: Color, tilt: Double, visor: Color, arm: Double = 0) {
        var c = ctx
        c.translateBy(x: x * s, y: y * s)
        c.rotate(by: .radians(tilt))
        func r(_ rx: Double, _ ry: Double, _ w: Double, _ h: Double, _ corner: Double) -> Path {
            Path(roundedRect: CGRect(x: rx * s, y: ry * s, width: w * s, height: h * s), cornerRadius: corner * s)
        }
        c.fill(r(-7.5, -2, 15, 11, 3), with: .color(rgb(0xb9c2e8)))                      // pack
        c.fill(r(-5.5, -1, 11, 12, 4), with: .color(.white))                             // suit
        c.fill(r(-5.5, 4, 11, 2, 0), with: .color(accent))                               // the stripe says which model
        c.fill(r(-5, 10, 4, 5, 1.5), with: .color(.white)); c.fill(r(1, 10, 4, 5, 1.5), with: .color(.white))
        // Arms. One lifts to wave or type.
        var left = Path(), right = Path()
        left.move(to: CGPoint(x: -5 * s, y: 2 * s)); left.addLine(to: CGPoint(x: -9 * s, y: 7 * s))
        right.move(to: CGPoint(x: 5 * s, y: 2 * s)); right.addLine(to: CGPoint(x: (9 + arm * 1.5) * s, y: (7 - arm * 11) * s))
        let sleeve = StrokeStyle(lineWidth: 3 * s, lineCap: .round)
        c.stroke(left, with: .color(.white), style: sleeve); c.stroke(right, with: .color(.white), style: sleeve)
        c.fill(Path(ellipseIn: CGRect(x: -7 * s, y: -13 * s, width: 14 * s, height: 13 * s)), with: .color(.white))   // helmet
        c.fill(r(-5, -10, 10, 7, 3.5), with: .linearGradient(Gradient(colors: [visor, rgb(0x16204a)]),
                                                             startPoint: CGPoint(x: -5 * s, y: -10 * s), endPoint: CGPoint(x: 5 * s, y: -3 * s)))
        c.fill(r(-3.5, -9, 3, 1.4, 0.7), with: .color(Color.white.opacity(0.7)))         // a glint
    }

    private func pod(_ session: AgentSession, _ cell: DeckLayout.Cell, seed: Int, idleFor: TimeInterval, unread: Bool, now: Date) {
        let own = Double(seed % 100) / 100
        let cx = Double(cell.x) + Double(cell.w) / 2, base = Double(cell.deskY + 12)
        let state = session.state
        let accent = accent(session)

        // The ring round the pod is how full its context is.
        let ringY = base - 18, radius = 22.0
        ctx.stroke(oval(cx, ringY, radius, radius), with: .color(rgb(0x8fa0ff, 0.22)), lineWidth: max(1.5, s * 0.9))
        let fraction = session.contextFraction
        if fraction > 0.01 {
            var arc = Path()
            arc.addArc(center: pt(cx, ringY), radius: radius * s, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
            let hot = fraction >= 0.8 ? 0.6 + 0.4 * pulse(0.8) : 1
            ctx.stroke(arc, with: .color(Palette.context(fraction).opacity(hot)), style: StrokeStyle(lineWidth: max(2, s * 1.3), lineCap: .round))
        }
        // The platform, with a glow underneath while there is work on.
        if state == .working {
            ctx.fill(oval(cx, base + 3, 16, 5), with: .radialGradient(Gradient(colors: [rgb(0x59d0ff, 0.5 + 0.25 * pulse(2.2, own)), rgb(0x59d0ff, 0)]),
                                                                      center: pt(cx, base + 3), startRadius: 0, endRadius: 16 * s))
        }
        ctx.fill(oval(cx, base, 20, 4.5), with: .linearGradient(Gradient(colors: [rgb(0xdfe4ff), rgb(0x7f8ac9)]),
                                                                startPoint: pt(cx, base - 4), endPoint: pt(cx, base + 4)))
        if state == .needsYou {
            ctx.stroke(oval(cx, base, 20 + 4 * pulse(1.1), 4.5 + 1.5 * pulse(1.1)), with: .color(rgb(0xff8a1f, 1 - pulse(1.1) * 0.7)),
                       lineWidth: max(1.5, s * 0.8))
        }
        if session.remoteControlOn {                                    // an aerial: Remote Control is on
            var mast = Path(); mast.move(to: pt(cx - 19, base)); mast.addLine(to: pt(cx - 19, base - 12))
            ctx.stroke(mast, with: .color(rgb(0xdfe4ff)), lineWidth: max(1, s * 0.5))
            ctx.fill(oval(cx - 19, base - 13, 1.6, 1.6), with: .color(rgb(0xff5a4d, 0.4 + 0.6 * pulse(0.6))))
        }

        let asleep = state != .working && state != .needsYou && idleFor > 600
        let visor = asleep ? rgb(0x39406e) : state == .needsYou ? rgb(0xffb35c) : rgb(0x5fd4ff)
        switch state {
        case .working:
            // At the console: a screen that flickers, an arm that types.
            let tap = Int(t * 8) % 2 == 0 ? 0.25 : 0.4
            astronaut(cx - 5, base - 16 + pulse(0.9, own) * 0.8, accent: accent, tilt: 0.06, visor: visor, arm: tap)
            ctx.fill(Path(roundedRect: box(cx + 5, base - 13, 12, 9), cornerRadius: 1.5 * s), with: .color(rgb(0x1b2350)))
            ctx.fill(Path(roundedRect: box(cx + 6, base - 12, 10, 7), cornerRadius: s), with: .color(rgb(0x59d0ff, 0.65 + 0.3 * pulse(1.7, own))))
            ctx.fill(Path(box(cx + 9, base - 4, 4, 4)), with: .color(rgb(0x7f8ac9)))
            let what = doing(session)
            let hx = cx - 5, hy = base - 39 + swing(0.3, own) * 0.6
            ctx.fill(oval(hx, hy, 6.5, 6.5), with: .color(rgb(what.failed ? 0xff5a4d : 0x59d0ff, 0.2)))
            ctx.stroke(oval(hx, hy, 6.5, 6.5), with: .color(rgb(what.failed ? 0xff8a80 : 0x9fe6ff, 0.9)), lineWidth: max(1, s * 0.5))
            symbol(what.symbol, hx, hy, size: 7.5, color: what.failed ? rgb(0xffb3ad) : .white)
        case .needsYou:
            astronaut(cx, base - 18 - abs(swing(0.9, own)) * 2.5, accent: accent, tilt: swing(0.9, own) * 0.08, visor: visor,
                      arm: 0.75 + swing(2.4, own) * 0.25)
            let hy = base - 42
            ctx.fill(oval(cx, hy, 6.5, 6.5), with: .color(rgb(0xff8a1f, 0.55 + 0.45 * pulse(1.1))))
            symbol("exclamationmark", cx, hy, size: 8, color: .white)
        default:
            // Adrift on a tether, turning slowly. Asleep after ten minutes.
            let fresh = state == .idle && idleFor < 12
            let ax = cx + swing(0.07, own) * 5, ay = base - 22 + swing(0.11, own + 0.3) * 3
            var tether = Path(); tether.move(to: pt(cx, base - 2)); tether.addQuadCurve(to: pt(ax, ay + 8), control: pt(cx + 6, base - 10))
            ctx.stroke(tether, with: .color(rgb(0xdfe4ff, 0.6)), lineWidth: max(1, s * 0.4))
            astronaut(ax, ay, accent: accent, tilt: swing(0.05, own) * 0.35, visor: visor)
            if fresh {
                ctx.fill(oval(cx, base - 42, 6.5, 6.5), with: .color(rgb(0x2ecc71, 0.85)))
                symbol("checkmark", cx, base - 42, size: 7.5, color: .white)
            }
            if asleep {
                for i in 0..<3 {
                    let rise = (glide * 0.25 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    ctx.draw(Text("z").font(.system(size: (4 + rise * 3) * s, weight: .bold, design: .rounded))
                        .foregroundColor(Color.white.opacity(sin(.pi * rise) * 0.8)), at: pt(ax + 10 + rise * 7, ay - 10 - rise * 12))
                }
            }
            if unread {                                                 // a message waiting: a finished turn not yet opened
                ctx.fill(oval(cx + 15, base - 6 - pulse(0.5) * 1.2, 5, 5), with: .color(rgb(0x2ecc71, 0.9)))
                symbol("envelope.fill", cx + 15, base - 6 - pulse(0.5) * 1.2, size: 6, color: .white)
            }
            if let minutes = session.idleCompactMinutes(now: now) {
                symbol(minutes > 8 ? "hourglass.tophalf.filled" : "hourglass.bottomhalf.filled", cx - 11, base - 6, size: 7, color: rgb(0xffb35c))
            }
        }
        // Subagents are drones in orbit round the pod.
        let drones = min(session.runningSubagents, 6)
        for d in 0..<drones {
            let angle = glide * 0.9 + Double(d) * 2 * .pi / Double(drones) + Double(seed % 7)
            let dx = cx + cos(angle) * 27, dy = ringY + sin(angle) * 9
            ctx.fill(oval(dx, dy, 2.2, 1.6), with: .color(rgb(0xdfe4ff)))
            ctx.fill(oval(dx, dy, 0.8, 0.8), with: .color(rgb(0x45e0c0, 0.5 + 0.5 * pulse(1.5, Double(d) / 6))))
        }
        helpers(session.runningSubagents, cell)
    }

    // MARK: zoo

    static let animals = ["🦁", "🐼", "🦊", "🐘", "🦒", "🐵", "🐧", "🦓", "🐯", "🐨", "🦛", "🦘"]
    static func animal(_ seed: Int) -> String { animals[seed % animals.count] }

    private func zooBackdrop(_ size: CGSize) {
        let all = Path(CGRect(origin: .zero, size: size))
        ctx.fill(all, with: .linearGradient(Gradient(colors: [rgb(0xa9dc8a), rgb(0x8fcb78)]), startPoint: .zero,
                                            endPoint: CGPoint(x: 0, y: size.height)))
        // Darker patches of grass.
        for i in 0..<14 {
            let h = DeckPainter.hash(i, 51)
            let x = Double(h % 1000) / 1000 * Double(layout.vw), y = Double((h >> 10) % 1000) / 1000 * Double(layout.vh)
            ctx.fill(oval(x, y, 18 + Double(h % 14), 7 + Double(h % 5)), with: .color(rgb(0x7dbd68, 0.45)))
        }
        // A sandy path runs in front of each row of paddocks.
        var rows = Set<Int>()
        for cell in layout.cells where rows.insert(cell.y).inserted {
            ctx.fill(Path(roundedRect: box(Double(layout.hullL) - 4, Double(cell.deskY + 17), Double(layout.hullR - layout.hullL) + 50, 26),
                          cornerRadius: 13 * s), with: .color(rgb(0xf1e2b8, 0.9)))
        }
        // A pond, and trees round the edge.
        ctx.fill(oval(Double(layout.vw) - 22, Double(layout.vh) - 12, 30, 12), with: .color(rgb(0x7cc7e8)))
        ctx.fill(oval(Double(layout.vw) - 26, Double(layout.vh) - 14, 12, 3), with: .color(rgb(0xffffff, 0.35)))
        emoji("🦆", Double(layout.vw) - 20 + swing(0.05) * 8, Double(layout.vh) - 14, size: 7)
        let trees = ["🌳", "🌲", "🌳", "🌴", "🌷", "🌻"]
        for i in 0..<12 {
            let h = DeckPainter.hash(i, 9)
            let along = Double(h % 1000) / 1000
            let top = i % 2 == 0
            let x = 8 + along * Double(layout.vw - 16)
            let y = top ? Double(max(6, layout.hullTop - 8)) - Double(h % 5) : Double(min(layout.vh - 6, layout.hullBottom + 10)) + Double(h % 5)
            guard top ? layout.hullTop > 14 : layout.vh - layout.hullBottom > 16 else { continue }
            if !top, x > Double(layout.vw) - 60 { continue }               // not in the pond
            let kind = trees[(h >> 7) % trees.count]
            emoji(kind, x, y, size: kind == "🌷" || kind == "🌻" ? 7 : 13, turn: swing(0.15, along) * 0.03)
        }
        // The little train goes round as fast as the work is going, and waits at the gate when nothing is.
        let track = Double(layout.vw) + 40
        // It stops where it is when the work does: `phase` only advances while there is output.
        let along = (phase * 1.4).truncatingRemainder(dividingBy: track)
        let below = layout.vh - layout.hullBottom > 14
        let ty = below ? Double(layout.hullBottom) + 5 : Double(layout.cells.last?.deskY ?? layout.hullBottom - 30) + 31
        if ty < Double(layout.vh) - 4 {
            if below { ctx.fill(Path(box(0, ty + 4.5, Double(layout.vw), 0.8)), with: .color(rgb(0x7a5a36, 0.55))) }   // its track
            emoji("🚂", track - along - 20, ty, size: 10)
            if way > 0.02 {
                for puff in 0..<3 {
                    let age = (glide * 0.8 + Double(puff) / 3).truncatingRemainder(dividingBy: 1)
                    ctx.fill(oval(track - along - 13 + age * 9, ty - 6 - age * 6, 1.5 + age * 2, 1.5 + age * 2), with: .color(Color.white.opacity((1 - age) * 0.7)))
                }
            }
        }
    }

    private func paddock(_ session: AgentSession, _ cell: DeckLayout.Cell, seed: Int, idleFor: TimeInterval, unread: Bool, now: Date) {
        let own = Double(seed % 100) / 100
        let cx = Double(cell.x) + Double(cell.w) / 2, base = Double(cell.deskY + 6)
        let state = session.state
        let who = Self.animal(seed)

        // The paddock: a patch of earth with a fence along the front.
        ctx.fill(oval(cx, base - 4, 30, 13), with: .color(rgb(0xd9bd8a)))
        ctx.fill(oval(cx, base - 5, 26, 10), with: .color(rgb(0xe8d2a6)))
        if state == .needsYou {
            ctx.stroke(oval(cx, base - 4, 30 + 2 * pulse(1.1), 13 + pulse(1.1)), with: .color(rgb(0xe8690b, 0.4 + 0.6 * pulse(1.1))), lineWidth: max(2, s))
        }
        // A pennant in the model's colour.
        var pole = Path(); pole.move(to: pt(cx - 27, base - 2)); pole.addLine(to: pt(cx - 27, base - 20))
        ctx.stroke(pole, with: .color(rgb(0x7a5a36)), lineWidth: max(1, s * 0.6))
        var flag = Path()
        flag.move(to: pt(cx - 27, base - 20)); flag.addLine(to: pt(cx - 19 + swing(0.6, own) * 0.8, base - 17.5)); flag.addLine(to: pt(cx - 27, base - 15))
        ctx.fill(flag, with: .color(accent(session)))
        if session.remoteControlOn { emoji("📡", cx + 27, base - 14, size: 6) }

        // The trough is how full its context is.
        let fraction = session.contextFraction
        ctx.fill(Path(roundedRect: box(cx - 24, base + 2, 16, 4.5), cornerRadius: 2 * s), with: .color(rgb(0x7a5a36)))
        if fraction > 0.01 {
            let hot = fraction >= 0.8 ? 0.6 + 0.4 * pulse(0.8) : 1
            ctx.fill(Path(roundedRect: box(cx - 23, base + 3, max(1.5, 14 * fraction), 2.5), cornerRadius: 1.2 * s),
                     with: .color(Palette.context(fraction).opacity(hot)))
        }

        let asleep = state != .working && state != .needsYou && idleFor > 600
        var ax = cx, ay = base - 12.0, turn = 0.0, flipped = false
        switch state {
        case .working:
            // Hard at it behind a laptop.
            ax = cx - 5; ay += pulse(3.2, own) * 1.2
            turn = swing(1.6, own) * 0.05
        case .needsYou:
            ay -= abs(swing(1.0, own)) * 5                                 // jumping at the fence
            turn = swing(1.0, own) * 0.12
        default:
            if !asleep {
                // A slow amble from one side of the paddock to the other, facing the way it goes.
                let c = still ? 0 : (t * 0.09 + own).truncatingRemainder(dividingBy: 1)
                ax = cx + (c < 0.5 ? -10 + c * 40 : 10 - (c - 0.5) * 40)
                flipped = c < 0.5
                ay += abs(swing(0.8, own)) * 0.8
            }
        }
        ctx.fill(oval(ax, base - 2, 8, 2), with: .color(rgb(0x7a5a36, 0.3)))   // its shadow stays on the ground
        emoji(who, ax, ay, size: 17, opacity: asleep ? 0.85 : 1, flipped: flipped, turn: asleep ? 0.5 : turn)

        func bubble(_ name: String, tint: Color, ink: Color) { thought(name, at: ax + 12, base - 31, tint: tint, ink: ink) }
        switch state {
        case .working:
            emoji("💻", cx + 9, base - 6, size: 9)
            let what = doing(session)
            bubble(what.symbol, tint: what.failed ? rgb(0xffd9d5) : .white, ink: what.failed ? rgb(0xc0392b) : pal[0])
        case .needsYou:
            bubble("exclamationmark", tint: rgb(0xe8690b, 0.6 + 0.4 * pulse(1.1)), ink: .white)
        default:
            if state == .idle, idleFor < 12 { bubble("checkmark", tint: rgb(0x2e9e5b), ink: .white) }
            if asleep {
                for i in 0..<2 {
                    let rise = (glide * 0.25 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
                    emoji("💤", ax + 10 + rise * 5, ay - 8 - rise * 10, size: 5 + rise * 2, opacity: sin(.pi * rise))
                }
            }
            // Both above the fence, which is drawn after them.
            if unread { emoji("✉️", cx + 23, base - 9 - pulse(0.5) * 1.5, size: 8) }
            if session.idleCompactMinutes(now: now) != nil { emoji("⏳", cx - 14, base - 8, size: 6.5) }
        }
        // The fence, in front of whoever lives here.
        var fence = Path()
        for i in 0..<7 {
            let fx = cx - 4 + Double(i) * 5
            fence.addRoundedRect(in: box(fx, base + 1 - sin(Double(i) / 6 * .pi) * 2.2, 1.6, 6), cornerSize: CGSize(width: s * 0.6, height: s * 0.6))
        }
        ctx.fill(fence, with: .color(rgb(0x8a6a44)))
        // Subagents are birds circling overhead.
        let birds = min(session.runningSubagents, 6)
        for b in 0..<birds {
            let angle = glide * 0.8 + Double(b) * 2 * .pi / Double(birds) + Double(seed % 7)
            emoji("🐦", cx + cos(angle) * 26, base - 27 + sin(angle) * 7, size: 8.5, flipped: sin(angle) > 0)
        }
        helpers(session.runningSubagents, cell)
    }

    // MARK: things at the edge

    /// Something that goes past now and then: a comet, a balloon, a fly, an owl. Poke it.
    private func passer(splash: Double?) {
        guard !still, let place = layout.whale(at: t) else { return }
        let x = place.x + 8, y = place.y + 2 + swing(0.3) * 1.5
        let poked = splash != nil
        switch world {
        case .space:
            var tail = Path(); tail.move(to: pt(x, y)); tail.addLine(to: pt(x + 30, y - 6))
            ctx.stroke(tail, with: .linearGradient(Gradient(colors: [rgb(0xfff2a8), rgb(0xfff2a8, 0)]), startPoint: pt(x, y), endPoint: pt(x + 30, y - 6)),
                       style: StrokeStyle(lineWidth: 2.2 * s, lineCap: .round))
            ctx.fill(oval(x, y, 2.6, 2.6), with: .color(rgb(0xffffff)))
        case .kitchen:
            if !poked { emoji("🪰", x + swing(2.3) * 3, y + swing(3.1) * 2, size: 7) }
        case .camp:
            if !poked { emoji("🦉", x, y, size: 10, turn: swing(0.5) * 0.1) }
        case .zoo, .ship:
            if !poked { emoji("🎈", x, y, size: 11, turn: swing(0.4) * 0.12) }
        }
        if let splash, splash < 1 {                                        // poked
            var burst = Path()
            for i in 0..<12 {
                let angle = Double(i) / 12 * 2 * .pi
                let r = 3 + splash * 14
                burst.addEllipse(in: box(x + cos(angle) * r - 0.8, y + sin(angle) * r - 0.8, 1.6, 1.6))
            }
            ctx.fill(burst, with: .color((world.dark ? rgb(0xfff2a8) : rgb(0xff5a7a)).opacity(1 - splash)))
            let leaves = world == .zoo ? "🎉" : world == .kitchen ? "💥" : world == .camp ? "🪶" : ""
            if !leaves.isEmpty { emoji(leaves, x, y - splash * 4, size: 9, opacity: 1 - splash) }
        }
    }

    /// Where the wheel is on the ship: the way in to the bridge.
    private func bridge(hovered: Bool) {
        let x = Double(layout.hullL + 15), y = Double(layout.hullTop + layout.hullBottom) / 2
        if world == .space {
            // A dish that sweeps.
            ctx.fill(oval(x, y, 9, 9), with: .color(rgb(0x1b2350)))
            ctx.stroke(oval(x, y, 9, 9), with: .color(rgb(0x8fa0ff, hovered ? 1 : 0.7)), lineWidth: max(1.2, s * (hovered ? 0.9 : 0.5)))
            ctx.stroke(oval(x, y, 5, 5), with: .color(rgb(0x8fa0ff, 0.4)), lineWidth: max(1, s * 0.4))
            var sweep = Path(); sweep.move(to: pt(x, y)); sweep.addLine(to: pt(x + cos(glide * 1.2) * 8.5, y + sin(glide * 1.2) * 8.5))
            ctx.stroke(sweep, with: .color(rgb(0x45e0c0)), style: StrokeStyle(lineWidth: max(1, s * 0.6), lineCap: .round))
        } else {
            let sign = world == .kitchen ? "📋" : world == .camp ? "🗺️" : "🎪"
            emoji(sign, x, y - (hovered ? 1.5 : 0), size: hovered ? 17 : 15)
        }
    }

    /// Where the ship's bell is: it calls up whoever is waiting.
    private func bell(rung: Double, swaying: Bool) {
        let x = Double(layout.bell.x + 4), y = Double(layout.bell.y + 3)
        let amount = max(rung, swaying ? 0.3 : 0)
        if world == .space {
            // A beacon: it pulses while anyone needs you and throws out rings when rung.
            ctx.fill(Path(roundedRect: box(x - 1.2, y - 1, 2.4, 9), cornerRadius: s), with: .color(rgb(0x7f8ac9)))
            ctx.fill(oval(x, y - 2, 3.2, 3.2), with: .color(rgb(0xff8a1f, amount > 0 ? 0.5 + 0.5 * pulse(1.4) : 0.45)))
            if rung > 0.5, still { symbol("wave.3.right", x + 8, y - 2, size: 6, color: .white) }
            if rung > 0, !still {
                for ring in 0..<2 {
                    let spread = (1 - rung) * 12 + Double(ring) * 4
                    ctx.stroke(oval(x, y - 2, 3 + spread, 3 + spread), with: .color(rgb(0xff8a1f, rung * 0.8)), lineWidth: max(1, s * 0.5))
                }
            }
        } else {
            // The kitchen's is the bell on the pass: it does not swing, it jumps when struck.
            if world == .kitchen { emoji("🛎️", x, y - (amount > 0.5 ? abs(swing(4)) * 1.5 : amount > 0 ? abs(swing(1.2)) * 0.8 : 0), size: 10) }
            else { emoji("🔔", x, y, size: 10, turn: swing(amount > 0.5 ? 3.2 : 1.1) * amount * 0.5) }
            if rung > 0.5 { symbol("wave.3.right", x + 9, y, size: 6, color: world.dark ? .white : pal[0]) }
        }
    }

    /// A plan limit nearly spent: a solar storm of meteors, rain over the zoo and the camp, smoke in the kitchen.
    private func weather(_ size: CGSize) {
        guard storm > 0 else { return }
        let all = Path(CGRect(origin: .zero, size: size))
        if world == .kitchen {
            // Something is burning: a haze, and smoke rolling up from the stoves.
            ctx.fill(all, with: .color(rgb(0x4a4038, 0.22 * storm)))
            let count = Int((Double(layout.vw) / 14 * storm).rounded(.up))
            for i in 0..<count {
                let h = DeckPainter.hash(i, 613)
                let rise = (Double((h >> 6) % 1000) / 1000 + glide * (0.05 + Double(h & 7) / 200)).truncatingRemainder(dividingBy: 1)
                let x = Double(h % 4096) / 4096 * Double(layout.vw) + swing(0.2, Double(i) / 9) * 4
                let r = 5 + rise * 14
                ctx.fill(oval(x, Double(layout.vh) * (1 - rise), r, r * 0.8), with: .color(rgb(0x6b625a, sin(.pi * rise) * 0.28 * min(1, 0.4 + storm))))
            }
            return
        }
        let meteors = world == .space
        ctx.fill(all, with: .color((meteors ? rgb(0xff3b30) : rgb(0x1f2933)).opacity((meteors ? 0.10 : 0.16) * storm)))
        let count = Int((Double(layout.vw * layout.vh) / (meteors ? 2600 : 520) * storm).rounded(.up))
        let span = Double(layout.vh + 30), slant = meteors ? 1.1 : 0.3
        var streaks = Path()
        for i in 0..<count {
            let h = DeckPainter.hash(i, 911)
            let speed = (meteors ? 60.0 : 130.0) + Double((h >> 5) & 31)
            let fall = (Double((h >> 10) % 2048) / 2048 * span + glide * speed).truncatingRemainder(dividingBy: span)
            let x = Double(h % 4096) / 4096 * (Double(layout.vw) + span * slant) - fall * slant, y = fall - 15
            let length = meteors ? 9.0 : 5.0
            streaks.move(to: pt(x, y)); streaks.addLine(to: pt(x - length * slant, y + length))
        }
        ctx.stroke(streaks, with: .color((meteors ? rgb(0xffb35c) : rgb(0xdff1ff)).opacity(0.75 * min(1, 0.35 + storm))),
                   style: StrokeStyle(lineWidth: max(1, s * (meteors ? 0.7 : 0.5)), lineCap: .round))
        if !meteors {
            for i in 0..<3 {
                let x = (Double(i) * 0.37 * Double(layout.vw) + glide * 3).truncatingRemainder(dividingBy: Double(layout.vw + 40)) - 20
                emoji("☁️", x, 9 + Double(i % 2) * 5, size: 16, opacity: min(1, storm * 1.5))
            }
        }
    }

    /// What a working agent is doing, in a bubble beside its head.
    private func thought(_ name: String, at x: Double, _ y: Double, tint: Color, ink: Color) {
        ctx.fill(oval(x, y, 7, 7), with: .color(tint))
        ctx.fill(oval(x - 6, y + 7, 1.6, 1.6), with: .color(tint))
        symbol(name, x, y, size: 8, color: ink)
    }

    // MARK: kitchen

    static let chefs = ["🧑‍🍳", "👩‍🍳", "👨‍🍳", "🧑🏽‍🍳", "👩🏻‍🍳", "👨🏿‍🍳", "👩🏾‍🍳", "🧑🏼‍🍳"]
    static func chef(_ seed: Int) -> String { chefs[seed % chefs.count] }

    private func kitchenBackdrop(_ size: CGSize) {
        let all = Path(CGRect(origin: .zero, size: size))
        ctx.fill(all, with: .color(rgb(0xf6ecdb)))
        // A tiled wall.
        var grout = Path()
        for x in stride(from: 0, through: layout.vw, by: 12) { grout.addRect(box(Double(x), 0, 0.5, Double(layout.vh))) }
        for y in stride(from: 0, through: layout.vh, by: 12) { grout.addRect(box(0, Double(y), Double(layout.vw), 0.5)) }
        ctx.fill(grout, with: .color(rgb(0xd9c7a8, 0.6)))
        // The ticket rail: orders slide along it as fast as the work is going.
        let railY = Double(max(5, layout.hullTop - 12))
        if layout.hullTop > 16 {
            ctx.fill(Path(roundedRect: box(6, railY, Double(layout.vw) - 12, 2), cornerRadius: s), with: .color(rgb(0x8f979e)))
            let gap = 26.0
            let scroll = phase * 0.9 + glide * 0.6
            let slide = scroll.truncatingRemainder(dividingBy: gap)
            let passed = Int((scroll / gap).rounded(.down))             // each ticket keeps its own number as it slides
            var tickets = Path(), lines = Path()
            for k in 0...(layout.vw / Int(gap) + 1) {
                let x = Double(layout.vw) - Double(k) * gap + slide - 10
                guard x > 8, x < Double(layout.vw) - 16 else { continue }
                tickets.addRoundedRect(in: box(x, railY + 1.5, 8, 11), cornerSize: CGSize(width: s * 0.6, height: s * 0.6))
                for row in 0..<3 { lines.addRect(box(x + 1.5, railY + 4.5 + Double(row) * 2.4, 5 - Double(abs(k - passed + row) % 3), 0.7)) }
            }
            ctx.fill(tickets, with: .color(.white))
            ctx.fill(lines, with: .color(rgb(0x8a6a4f, 0.7)))
        }
        // A steel counter runs under each row of stations.
        var rows = Set<Int>()
        for cell in layout.cells where rows.insert(cell.y).inserted {
            let top = Double(cell.deskY + 6)
            let counter = Path(roundedRect: box(Double(layout.hullL) - 4, top, Double(layout.hullR - layout.hullL) + 50, 38), cornerRadius: 4 * s)
            ctx.fill(counter, with: .linearGradient(Gradient(colors: [rgb(0xe3e7ea), rgb(0xb9c0c6)]), startPoint: pt(0, top), endPoint: pt(0, top + 38)))
            ctx.fill(Path(box(Double(layout.hullL) - 4, top, Double(layout.hullR - layout.hullL) + 50, 1.2)), with: .color(rgb(0xffffff, 0.8)))
        }
        // Pans hang along the bottom wall where there is room.
        if layout.vh - layout.hullBottom > 18 {
            for i in 0..<(layout.vw / 46) {
                emoji(["🍳", "🥘", "🔪", "🧄", "🧅", "🥄"][i % 6], 24 + Double(i) * 46, Double(layout.hullBottom) + 12, size: 9, turn: swing(0.2, Double(i) / 5) * 0.06)
            }
        }
    }

    private func station(_ session: AgentSession, _ cell: DeckLayout.Cell, seed: Int, idleFor: TimeInterval, unread: Bool, now: Date) {
        let own = Double(seed % 100) / 100
        let cx = Double(cell.x) + Double(cell.w) / 2, base = Double(cell.deskY + 6)
        let state = session.state
        // The stove.
        let stove = Path(roundedRect: box(cx - 4, base - 5, 26, 9), cornerRadius: 2 * s)
        ctx.fill(stove, with: .color(rgb(0x4a4f57)))
        ctx.fill(Path(roundedRect: box(cx - 2, base - 6.2, 9, 1.6), cornerRadius: s * 0.8), with: .color(rgb(0x23262b)))
        ctx.fill(Path(roundedRect: box(cx + 11, base - 6.2, 9, 1.6), cornerRadius: s * 0.8), with: .color(rgb(0x23262b)))
        if state == .needsYou {
            ctx.stroke(Path(roundedRect: box(cx - 30 - pulse(1.1), base - 30, 60 + 2 * pulse(1.1), 38), cornerRadius: 6 * s),
                       with: .color(rgb(0xe8690b, 0.35 + 0.65 * pulse(1.1))), lineWidth: max(2, s))
        }
        // A cloth in the model's colour hangs on the oven door.
        ctx.fill(Path(roundedRect: box(cx + 15, base - 3, 5, 6), cornerRadius: s),
                 with: .color(accent(session)))
        if session.remoteControlOn { emoji("📻", cx + 28, base + 1, size: 6) }

        // Dirty plates pile up as the context fills.
        let fraction = session.contextFraction
        let plates = fraction < 0.02 ? 0 : min(5, Int((fraction * 5).rounded(.up)))
        for i in 0..<plates {
            let py = base + 1 - Double(i) * 2.4
            let top = i == plates - 1 && fraction >= 0.8
            ctx.fill(oval(cx - 20, py, 7, 2.2), with: .color(top ? rgb(0xff5a4d, 0.6 + 0.4 * pulse(0.8)) : .white))
            ctx.stroke(oval(cx - 20, py, 7, 2.2), with: .color(rgb(0x9aa2a9)), lineWidth: max(0.8, s * 0.3))
        }

        let asleep = state != .working && state != .needsYou && idleFor > 600
        var ax = cx - 8, ay = base - 15.0, turn = 0.0
        switch state {
        case .working: ay += pulse(2.6, own) * 0.9; turn = swing(1.3, own) * 0.04
        case .needsYou: ay -= abs(swing(1.0, own)) * 4; turn = swing(1.0, own) * 0.1
        default: if !asleep { ax += swing(0.08, own) * 3 }
        }
        emoji(Self.chef(seed), ax, ay, size: 17, opacity: asleep ? 0.85 : 1, turn: asleep ? 0.35 : turn)

        switch state {
        case .working:
            // A pan on the flame, tossed as it cooks, and steam off it.
            ctx.fill(oval(cx + 15, base - 7, 3.5 + pulse(5, own), 1.6), with: .color(rgb(0xff8a1f, 0.85)))
            emoji("🍳", cx + 15, base - 10 - abs(swing(1.7, own)) * 1.6, size: 10, turn: swing(1.7, own) * 0.18)
            for puff in 0..<3 {
                let rise = (glide * 0.6 + Double(puff) / 3 + own).truncatingRemainder(dividingBy: 1)
                ctx.fill(oval(cx + 15 + swing(0.5, Double(puff) / 3) * 2, base - 14 - rise * 12, 1.5 + rise * 2.5, 1.5 + rise * 2.5),
                         with: .color(rgb(0xffffff, sin(.pi * rise) * 0.75)))
            }
            let what = doing(session)
            thought(what.symbol, at: ax + 13, base - 34, tint: what.failed ? rgb(0xffd9d5) : .white, ink: what.failed ? rgb(0xc0392b) : pal[0])
        case .needsYou:
            thought("exclamationmark", at: ax + 13, base - 34, tint: rgb(0xe8690b, 0.6 + 0.4 * pulse(1.1)), ink: .white)
        default:
            if state == .idle, idleFor < 12 { thought("checkmark", at: ax + 13, base - 34, tint: rgb(0x2e9e5b), ink: .white) }
            if asleep {
                for i in 0..<2 {
                    let rise = (glide * 0.25 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
                    emoji("💤", ax + 10 + rise * 5, ay - 8 - rise * 10, size: 5 + rise * 2, opacity: sin(.pi * rise))
                }
            }
            if unread {
                // Order up: a finished plate on the pass that nobody has collected.
                ctx.fill(oval(cx + 24, base - 9, 7 + pulse(0.6), 7 + pulse(0.6)), with: .color(rgb(0x2e9e5b, 0.25)))
                emoji("🍲", cx + 24, base - 9 - pulse(0.5), size: 10)
            }
            if session.idleCompactMinutes(now: now) != nil { emoji("⏲️", cx + 7, base - 10, size: 7, turn: swing(3) * 0.06) }
        }
        // Subagents are mice running errands round the station.
        let mice = min(session.runningSubagents, 6)
        for m in 0..<mice {
            let angle = glide * 1.1 + Double(m) * 2 * .pi / Double(mice) + Double(seed % 7)
            emoji("🐭", cx + cos(angle) * 27, base - 20 + sin(angle) * 9, size: 6, flipped: sin(angle) < 0)
        }
        helpers(session.runningSubagents, cell)
    }

    // MARK: camp

    static let campers = ["🧑", "👩", "👨", "🧔", "👱‍♀️", "👩‍🦰", "🧑‍🦱", "👨‍🦳", "👩🏾", "🧑🏻", "👨🏽", "👩‍🦳"]
    static func camper(_ seed: Int) -> String { campers[seed % campers.count] }

    private func campBackdrop(_ size: CGSize, sessions: [AgentSession]) {
        let all = Path(CGRect(origin: .zero, size: size))
        // Dusk: deep blue overhead, the last of the light low down.
        ctx.fill(all, with: .linearGradient(Gradient(stops: [.init(color: rgb(0x121233), location: 0), .init(color: rgb(0x3a2a5c), location: 0.22),
                                                             .init(color: rgb(0x1f2a2e), location: 0.3), .init(color: rgb(0x16211d), location: 1)]),
                                            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        let horizon = Double(layout.vh) * 0.26
        // Stars, the moon, and hills against the sky.
        var stars = Path()
        for i in 0..<(layout.vw / 5) {
            let h = DeckPainter.hash(i, 440)
            stars.addEllipse(in: box(Double(h % 4096) / 4096 * Double(layout.vw), Double((h >> 12) % 1000) / 1000 * horizon * 0.85, 0.7, 0.7))
        }
        ctx.fill(stars, with: .color(Color.white.opacity(0.55 + 0.25 * pulse(0.15))))
        if horizon > 22 { emoji("🌙", Double(layout.vw) - 22, 12, size: 11) }
        var hills = Path()
        hills.move(to: pt(0, horizon + 4))
        for i in 0...8 {
            let x = Double(layout.vw) * Double(i) / 8
            hills.addQuadCurve(to: pt(x, horizon + 2 + Double(i % 2) * 3), control: pt(x - Double(layout.vw) / 16, horizon - 12 - Double((i * 37) % 9)))
        }
        hills.addLine(to: pt(Double(layout.vw), horizon + 8)); hills.addLine(to: pt(0, horizon + 8)); hills.closeSubpath()
        ctx.fill(hills, with: .color(rgb(0x1a2130)))
        // Shooting stars come more often the more work is being done.
        if way > 0.02, !still, horizon > 20 {
            // A fixed beat, so a change of pace cannot scramble it: the pace only decides how many beats have a star.
            let every = 2.5
            let cycle = (t / every).truncatingRemainder(dividingBy: 1), which = Int(t / every)
            let chance = Int(15 + way * 80)
            if cycle < 0.18, DeckPainter.hash(which, 5) % 100 < chance {
                let h = DeckPainter.hash(which, 71)
                let x = Double(h % 1000) / 1000 * Double(layout.vw) * 0.8 + 10 + cycle * 60, y = 4 + Double((h >> 10) % 100) / 100 * horizon * 0.4 + cycle * 22
                var streak = Path(); streak.move(to: pt(x, y)); streak.addLine(to: pt(x - 12, y - 4.5))
                ctx.stroke(streak, with: .linearGradient(Gradient(colors: [rgb(0xffffff, 0.95 * (1 - cycle / 0.18)), rgb(0xffffff, 0)]),
                                                         startPoint: pt(x, y), endPoint: pt(x - 12, y - 4.5)),
                           style: StrokeStyle(lineWidth: max(1, s * 0.6), lineCap: .round))
            }
        }
        // Pines round the clearing.
        for i in 0..<14 {
            let h = DeckPainter.hash(i, 23)
            let top = i % 2 == 0
            guard top ? layout.hullTop > 22 : layout.vh - layout.hullBottom > 16 else { continue }
            let x = 6 + Double(h % 1000) / 1000 * Double(layout.vw - 12)
            let y = top ? Double(layout.hullTop) - 6 - Double(h % 4) : Double(min(layout.vh - 5, layout.hullBottom + 9)) + Double(h % 4)
            if top, y < horizon + 2 { continue }                           // no room between the hills and the first tents
            emoji("🌲", x, y, size: 12 + Double(h % 4), opacity: 0.9)
        }
        // Each fire lights the ground round it.
        for (i, session) in sessions.enumerated() where i < layout.cells.count && session.state == .working {
            let cell = layout.cells[i]
            let cx = Double(cell.x) + Double(cell.w) / 2 + 12, y = Double(cell.deskY + 4)
            let flicker = 0.85 + 0.15 * pulse(2.3, Double(i) / 5)
            ctx.fill(oval(cx, y, 34, 20), with: .radialGradient(Gradient(colors: [rgb(0xff9a3d, 0.34 * flicker), rgb(0xff9a3d, 0)]),
                                                                center: pt(cx, y), startRadius: 0, endRadius: 34 * s))
        }
    }

    private func pitch(_ session: AgentSession, _ cell: DeckLayout.Cell, seed: Int, idleFor: TimeInterval, unread: Bool, now: Date) {
        let own = Double(seed % 100) / 100
        let cx = Double(cell.x) + Double(cell.w) / 2, base = Double(cell.deskY + 8)
        let state = session.state
        let asleep = state != .working && state != .needsYou && idleFor > 600
        ctx.fill(oval(cx, base, 30, 6), with: .color(rgb(0x24332b)))                      // the clearing

        // The tent, with a pennant in the model's colour.
        emoji("⛺", cx - 14, base - 9, size: 19)
        var pole = Path(); pole.move(to: pt(cx - 14, base - 18)); pole.addLine(to: pt(cx - 14, base - 25))
        ctx.stroke(pole, with: .color(rgb(0xd9c7a8)), lineWidth: max(1, s * 0.5))
        var flag = Path()
        flag.move(to: pt(cx - 14, base - 25)); flag.addLine(to: pt(cx - 7 + swing(0.6, own) * 0.8, base - 23)); flag.addLine(to: pt(cx - 14, base - 21))
        ctx.fill(flag, with: .color(accent(session)))
        if session.remoteControlOn { emoji("📻", cx - 27, base - 2, size: 6) }
        if unread, state != .working, state != .needsYou {              // pinned to the tent: a reply not yet opened
            emoji("✉️", cx - 22, base - 15 - pulse(0.5) * 1.2, size: 7.5)
        }

        // The woodpile is how full its context is.
        let fraction = session.contextFraction
        let logs = fraction < 0.02 ? 0 : min(5, Int((fraction * 5).rounded(.up)))
        for i in 0..<logs {
            let lx = cx + 23 + Double(i % 2) * 2.5 - Double(i / 2) * 1.2, ly = base - 1 - Double(i / 2) * 3.2 - Double(i % 2) * 0.3
            let top = i == logs - 1 && fraction >= 0.8
            ctx.fill(Path(roundedRect: box(lx - 4, ly - 1.5, 8, 3), cornerRadius: 1.5 * s), with: .color(top ? rgb(0xff5a4d, 0.6 + 0.4 * pulse(0.8)) : rgb(0x8a5a33)))
            ctx.fill(oval(lx + 4, ly, 1.2, 1.5), with: .color(rgb(0xd9a066)))
        }

        // The fire says what it is doing: high while it works, embers when idle, out when asleep.
        let fx = cx + 9, fy = base - 1
        ctx.fill(Path(roundedRect: box(fx - 5, fy - 0.5, 10, 2.4), cornerRadius: 1.2 * s), with: .color(rgb(0x5a3b2a)))
        switch state {
        case .working:
            // Higher the more it is writing this minute.
            let busy = min(1, Double(session.usage.perMinuteOutput.suffix(2).first ?? 0) / 4000)
            let size = 10 + busy * 5 + pulse(3.1, own) * 1.5
            emoji("🔥", fx + swing(2.2, own) * 0.4, fy - size * 0.42, size: size)
            for spark in 0..<3 {
                let rise = (glide * 0.7 + Double(spark) / 3 + own).truncatingRemainder(dividingBy: 1)
                ctx.fill(oval(fx + swing(0.9, Double(spark) / 3) * 3, fy - 8 - rise * 16, 0.7, 0.7), with: .color(rgb(0xffc56b, 1 - rise)))
            }
        case .needsYou:
            emoji("🔥", fx, fy - 3.2, size: 7.5)
        default:
            if asleep {
                let rise = (glide * 0.2 + own).truncatingRemainder(dividingBy: 1)
                ctx.fill(oval(fx + rise * 2, fy - 3 - rise * 9, 1.5 + rise * 2, 1.5 + rise * 2), with: .color(rgb(0xbfc5d2, sin(.pi * rise) * 0.35)))
            } else {
                ctx.fill(oval(fx, fy - 1, 3.5, 1.4), with: .color(rgb(0xff6a2b, 0.55 + 0.35 * pulse(0.7, own))))
                emoji("🔥", fx, fy - 2.4, size: 5, opacity: 0.8)
            }
        }

        // The camper: by the fire, waving a lantern, strolling, or gone to bed.
        if asleep {
            for i in 0..<2 {
                let rise = (glide * 0.25 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
                emoji("💤", cx - 6 + rise * 5, base - 20 - rise * 9, size: 5 + rise * 2, opacity: sin(.pi * rise))
            }
        } else {
            var ax = cx - 1, ay = base - 8.0, turn = 0.0
            switch state {
            case .working: ay += pulse(0.9, own) * 0.6
            case .needsYou: ay -= abs(swing(1.0, own)) * 3.5; turn = swing(1.0, own) * 0.1
            default: ax += swing(0.07, own) * 4
            }
            emoji(Self.camper(seed), ax, ay, size: 12, turn: turn)
            switch state {
            case .working:
                let what = doing(session)
                thought(what.symbol, at: ax + 2, base - 27, tint: what.failed ? rgb(0xffd9d5) : rgb(0xfff4dd), ink: what.failed ? rgb(0xc0392b) : rgb(0x3a2a1e))
            case .needsYou:
                ctx.fill(oval(ax + 9, ay - 2, 8 + 3 * pulse(1.1), 8 + 3 * pulse(1.1)), with: .color(rgb(0xff8a1f, 0.25 * (1 - pulse(1.1) * 0.6))))
                emoji("🏮", ax + 9, ay - 3, size: 8, turn: swing(1.6, own) * 0.35)
                thought("exclamationmark", at: ax + 2, base - 28, tint: rgb(0xe8690b, 0.6 + 0.4 * pulse(1.1)), ink: .white)
            default:
                if state == .idle, idleFor < 12 { thought("checkmark", at: ax + 2, base - 27, tint: rgb(0x2e9e5b), ink: .white) }
            }
        }
        if session.idleCompactMinutes(now: now) != nil { emoji("⏳", cx + 17, base - 9, size: 6.5) }

        // Subagents are fireflies.
        let flies = min(session.runningSubagents, 6)
        for f in 0..<flies {
            let drift = glide * 0.35 + Double(f) * 1.7 + Double(seed % 7)
            let x = cx + cos(drift) * 24 + sin(drift * 2.3) * 4, y = base - 24 + sin(drift * 1.4) * 9
            let glow = 0.35 + 0.65 * pulse(0.7, Double(f) / 6)
            ctx.fill(oval(x, y, 3.2, 3.2), with: .radialGradient(Gradient(colors: [rgb(0xe9ff7a, 0.55 * glow), rgb(0xe9ff7a, 0)]),
                                                                 center: pt(x, y), startRadius: 0, endRadius: 3.2 * s))
            ctx.fill(oval(x, y, 0.9, 0.9), with: .color(rgb(0xf6ffb0, glow)))
        }
        helpers(session.runningSubagents, cell)
    }
}
