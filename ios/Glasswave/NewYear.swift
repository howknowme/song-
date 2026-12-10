import CoreMotion
import SwiftUI
import UIKit

// New Year decorations: glass ornaments and fir branches that hang on buttons, plus a garland over the
// three tabs. Everything is a small Verlet simulation: the phone's tilt is gravity, a shake jolts it,
// scrolling swings it, and pressing a button or switching tabs knocks it.

enum NewYear {
    static let key = "newYear"
    /// On by default from 1 December to 15 January.
    static var inSeason: Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: .now)
        return c.month == 12 || (c.month == 1 && (c.day ?? 1) <= 15)
    }
}

// MARK: - Palette

struct NYTone {
    let r, g, b: Double
    var color: Color { Color(red: r, green: g, blue: b) }
    func light(_ k: Double) -> Color { Color(red: r + (1 - r) * k, green: g + (1 - g) * k, blue: b + (1 - b) * k) }
    func dark(_ k: Double) -> Color { Color(red: r * (1 - k), green: g * (1 - k), blue: b * (1 - k)) }

    static let cranberry = NYTone(r: 0.557, g: 0.169, b: 0.227)  // #8e2b3a
    static let champagne = NYTone(r: 0.690, g: 0.553, b: 0.310)  // #b08d4f
    static let silver = NYTone(r: 0.490, g: 0.541, b: 0.600)     // #7d8a99
    static let pine = NYTone(r: 0.184, g: 0.353, b: 0.275)       // #2f5a46
    static let smoke = NYTone(r: 0.294, g: 0.365, b: 0.471)      // #4b5d78
}

private let needleTones = [Color(red: 0.122, green: 0.227, blue: 0.180),   // #1f3a2e
                           Color(red: 0.247, green: 0.420, blue: 0.310),   // #3f6b4f
                           Color(red: 0.478, green: 0.631, blue: 0.518)]   // #7aa184
private let bulbTones = [Color(red: 1.0, green: 0.83, blue: 0.54), Color(red: 1.0, green: 0.60, blue: 0.42),
                         Color(red: 1.0, green: 0.95, blue: 0.79), Color(red: 0.62, green: 0.85, blue: 0.72)]

enum NYKind {
    case ball(NYTone), icicle, star, cone
    /// A fir branch lying along the top edge; `right` grows to the right from the leading corner.
    case branch(right: Bool = true, cone: Bool = false)
}

// MARK: - Motion

/// Device tilt as in-plane gravity (screen coordinates, y down) and sudden moves as jolts.
final class NYMotion {
    static let shared = NYMotion()
    private let manager = CMMotionManager()
    private var users = 0
    private(set) var gravity = CGVector(dx: 0, dy: 1)
    private(set) var jolt = CGVector.zero

    func start() {
        users += 1
        guard users == 1, manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 60
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            var gx = motion.gravity.x, gy = -motion.gravity.y
            // Lying flat on a table, things should still hang down rather than float.
            let inPlane = (gx * gx + gy * gy).squareRoot()
            if inPlane < 0.45 { gy += 0.45 - inPlane }
            self.gravity = CGVector(dx: gx, dy: gy)
            self.jolt = CGVector(dx: -motion.userAcceleration.x, dy: motion.userAcceleration.y)
        }
    }

    func stop() {
        users = max(0, users - 1)
        if users == 0 { manager.stopDeviceMotionUpdates(); gravity = CGVector(dx: 0, dy: 1); jolt = .zero }
    }
}

// MARK: - Simulation

private extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    var length: CGFloat { (x * x + y * y).squareRoot() }
}

/// Keeps two points `rest` apart. `wa`/`wb` say how much each one moves (0 = pinned).
/// Same as `constrain`, for two points of one array.
private func link(_ pts: inout [CGPoint], _ i: Int, _ j: Int, _ rest: CGFloat, _ wa: CGFloat = 0.5, _ wb: CGFloat = 0.5) {
    var a = pts[i], b = pts[j]
    constrain(&a, &b, rest, wa, wb)
    pts[i] = a
    pts[j] = b
}

private func constrain(_ a: inout CGPoint, _ b: inout CGPoint, _ rest: CGFloat, _ wa: CGFloat = 0.5, _ wb: CGFloat = 0.5) {
    let d = b - a
    let len = max(d.length, 0.0001)
    let diff = (len - rest) / len
    a = a + d * (diff * wa)
    b = b - d * (diff * wb)
}

/// Gravity per 1/60 s frame, in points (≈1500 pt/s²).
private let gravityPerFrame: CGFloat = 0.42

/// One decoration (or the garland). Steps at a fixed 60 Hz whatever the frame rate.
class NYPiece {
    private var lastTime: TimeInterval?
    private var lastOrigin: CGPoint?
    private var kicks = 0
    let still: Bool

    init(still: Bool) { self.still = still }

    func advance(to time: TimeInterval, origin: CGPoint, kicks: Int) {
        // The view moved on screen (scrolling): leave the free points where they are in the world.
        if let lastOrigin, lastOrigin != origin, !still {
            let d = origin - lastOrigin
            if d.length < 300 { shift(CGPoint(x: -d.x, y: -d.y)) }
        }
        lastOrigin = origin
        if kicks != self.kicks { self.kicks = kicks; if !still { kick() } }
        guard !still else { return }
        let elapsed = lastTime.map { time - $0 } ?? 1.0 / 60
        lastTime = time
        let steps = min(4, max(1, Int((elapsed * 60).rounded())))
        let m = NYMotion.shared
        let force = CGPoint(x: (m.gravity.dx + m.jolt.dx * 0.9) * gravityPerFrame,
                            y: (m.gravity.dy + m.jolt.dy * 0.9) * gravityPerFrame)
        for _ in 0..<steps { step(force) }
    }

    /// Lets the piece fall into its resting shape (also the whole story with Reduce Motion).
    func settle() { for _ in 0..<240 { step(CGPoint(x: 0, y: gravityPerFrame)) } }

    func step(_ force: CGPoint) {}
    func shift(_ d: CGPoint) {}
    func kick() {}
    func draw(_ ctx: inout GraphicsContext, time: TimeInterval) {}
}

/// An ornament on a short thread.
final class NYHanger: NYPiece {
    let kind: NYKind
    var anchor: CGPoint
    private var p: [CGPoint]
    private var o: [CGPoint]
    private let seg: CGFloat
    let radius: CGFloat
    private let phase = CGFloat.random(in: -1...1)

    init(kind: NYKind, anchor: CGPoint, length: CGFloat, radius: CGFloat = 10.5, still: Bool) {
        self.kind = kind
        self.anchor = anchor
        self.radius = radius
        seg = length / 3
        p = (1...3).map { CGPoint(x: anchor.x, y: anchor.y + CGFloat($0) * length / 3) }
        o = p
        super.init(still: still)
        // A little initial swing so they don't look glued.
        if !still { o[2].x -= phase * 2.5 }
        settleIfStill()
    }

    private func settleIfStill() { if still { settle() } }

    override func step(_ force: CGPoint) {
        for i in p.indices {
            let v = (p[i] - o[i]) * 0.988
            o[i] = p[i]
            // The ornament weighs more than the thread.
            p[i] = p[i] + v + force * (i == 2 ? 1 : 0.6)
        }
        for _ in 0..<8 {
            var a = anchor, first = p[0]
            constrain(&a, &first, seg, 0, 1)
            p[0] = first
            link(&p, 0, 1, seg)
            link(&p, 1, 2, seg)
        }
    }

    override func shift(_ d: CGPoint) {
        for i in p.indices { p[i] = p[i] + d; o[i] = o[i] + d }
    }

    override func kick() {
        let dir: CGFloat = Bool.random() ? 1 : -1
        o[2].x -= dir * 4.2
        o[2].y += 1.5
        o[1].x -= dir * 2
    }

    override func draw(_ ctx: inout GraphicsContext, time: TimeInterval) {
        var thread = Path()
        thread.move(to: anchor)
        thread.addLine(to: p[0])
        thread.addLine(to: p[1])
        thread.addLine(to: p[2])
        ctx.stroke(thread, with: .color(.white.opacity(0.42)), lineWidth: 0.7)
        let d = p[2] - p[1]
        let angle = atan2(d.y, d.x) - .pi / 2
        drawOrnament(&ctx, kind: kind, at: p[2], angle: angle, r: radius)
    }
}

/// A fir branch: a chain of springy joints that keeps its shape and sways.
final class NYBranch: NYPiece {
    private var p: [CGPoint]
    private var o: [CGPoint]
    private let rest: [CGFloat]
    private let baseAngle: CGFloat
    private let seg: CGFloat = 12.6
    private let hasCone: Bool
    private let right: Bool

    init(base: CGPoint, right: Bool, cone: Bool, still: Bool) {
        self.right = right
        hasCone = cone
        baseAngle = right ? 0 : .pi
        let s: CGFloat = right ? 1 : -1
        var bends: [CGFloat] = [-0.16 * s]
        for i in 1..<7 {
            let bend: CGFloat = 0.035 + CGFloat(i % 3) * 0.01
            bends.append(bend * s)
        }
        rest = bends
        var pts = [base]
        var angle = baseAngle
        for i in 1..<7 {
            angle += rest[i == 1 ? 0 : i]
            pts.append(pts[i - 1] + CGPoint(x: cos(angle), y: sin(angle)) * seg)
        }
        p = pts
        o = pts
        super.init(still: still)
        if still { settle() }
    }

    override func step(_ force: CGPoint) {
        for i in 1..<p.count {
            let v = (p[i] - o[i]) * 0.965
            o[i] = p[i]
            p[i] = p[i] + v + force * 0.16
        }
        for _ in 0..<5 {
            for i in 1..<p.count {
                let prevAngle: CGFloat
                if i == 1 { prevAngle = baseAngle } else {
                    let d = p[i - 1] - p[i - 2]
                    prevAngle = atan2(d.y, d.x)
                }
                let a = prevAngle + rest[i == 1 ? 0 : i]
                let target = p[i - 1] + CGPoint(x: cos(a), y: sin(a)) * seg
                p[i] = p[i] + (target - p[i]) * 0.22
                link(&p, i - 1, i, seg, 0, 1)
            }
        }
    }

    override func shift(_ d: CGPoint) {
        // Branches are stiff: they only feel a fraction of the scroll.
        for i in 1..<p.count { p[i] = p[i] + d * 0.35; o[i] = o[i] + d * 0.35 }
    }

    override func kick() {
        for i in 2..<p.count { o[i].y -= CGFloat(i) * 0.55 }
    }

    override func draw(_ ctx: inout GraphicsContext, time: TimeInterval) {
        drawFir(&ctx, p, scale: 1.0, even: false)
        if hasCone, let tip = p.last {
            let d = tip - p[p.count - 2]
            drawOrnament(&ctx, kind: .cone, at: tip + CGPoint(x: 0, y: 1), angle: atan2(d.y, d.x) * 0.15, r: 6.5)
        }
    }
}

/// The garland on the tab bar: a fir festoon pinned at the bar's ends and between the tabs, draped in
/// three swags, with bows on the pins, ornaments between tabs, lights, and two tails down the sides.
final class NYGarland: NYPiece {
    private var p: [CGPoint] = []
    private var o: [CGPoint] = []
    private var pinned: Set<Int> = []
    private var links: [(Int, Int, CGFloat)] = []
    private var rope: [Int] = []
    private var tails: [[Int]] = []
    private var pins: [CGPoint] = []
    private var hangers: [NYHanger] = []
    private(set) var bar: CGRect = .zero

    override init(still: Bool) { super.init(still: still) }

    private func add(_ pt: CGPoint, pinned isPinned: Bool = false) -> Int {
        p.append(pt)
        o.append(pt)
        if isPinned { pinned.insert(p.count - 1) }
        return p.count - 1
    }

    /// `bar` is the visible tab bar: the floating capsule on iOS 26, the whole bar before that.
    func layout(bar: CGRect) {
        guard bar != self.bar, bar.width > 0 else { return }
        self.bar = bar
        p = []; o = []; pinned = []; links = []; rope = []; tails = []
        let y = bar.minY - 6
        let xs: [CGFloat] = [bar.minX + 2, bar.minX + bar.width / 3, bar.minX + bar.width * 2 / 3, bar.maxX - 2]
        pins = xs.map { CGPoint(x: $0, y: y) }
        rope.append(add(pins[0], pinned: true))
        for k in 0..<3 {
            let span = xs[k + 1] - xs[k]
            let n = max(6, Int((span / 10).rounded()))
            let seg = span * 1.03 / CGFloat(n)
            for j in 1...n {
                let i = add(CGPoint(x: xs[k] + span * CGFloat(j) / CGFloat(n), y: y), pinned: j == n)
                links.append((rope[rope.count - 1], i, seg))
                rope.append(i)
            }
        }
        for (end, dir) in [(rope[0], CGFloat(-1)), (rope[rope.count - 1], CGFloat(1))] {
            var tail = [end]
            for j in 1...4 {
                let i = add(p[end] + CGPoint(x: dir * 2 * CGFloat(j), y: 8 * CGFloat(j)))
                links.append((tail[tail.count - 1], i, 8.5))
                tail.append(i)
            }
            tails.append(tail)
        }
        hangers = [NYHanger(kind: .ball(.cranberry), anchor: pins[1] + CGPoint(x: 0, y: 3), length: 9, radius: 8, still: still),
                   NYHanger(kind: .ball(.champagne), anchor: pins[2] + CGPoint(x: 0, y: 3), length: 9, radius: 8, still: still)]
        settle()
    }

    func pluck(tab: Int) {
        guard !still, !p.isEmpty else { return }
        let x = bar.minX + bar.width * (CGFloat(tab) + 0.5) / 3
        for i in p.indices where !pinned.contains(i) {
            let k = max(0, 1 - abs(p[i].x - x) / (bar.width / 4))
            o[i].y += 5 * k
        }
        for h in hangers where abs(h.anchor.x - x) < bar.width * 0.3 { h.kick() }
    }

    override func advance(to time: TimeInterval, origin: CGPoint, kicks: Int) {
        super.advance(to: time, origin: origin, kicks: kicks)
        for h in hangers { h.advance(to: time, origin: origin, kicks: 0) }
    }

    override func step(_ force: CGPoint) {
        guard !p.isEmpty else { return }
        for i in p.indices where !pinned.contains(i) {
            let v = (p[i] - o[i]) * 0.985
            o[i] = p[i]
            p[i] = p[i] + v + force * 0.5
        }
        for _ in 0..<24 {
            for (a, b, rest) in links {
                let pa = pinned.contains(a), pb = pinned.contains(b)
                link(&p, a, b, rest, pa ? 0 : (pb ? 1 : 0.5), pb ? 0 : (pa ? 1 : 0.5))
            }
        }
    }

    override func draw(_ ctx: inout GraphicsContext, time: TimeInterval) {
        guard !rope.isEmpty else { return }
        for tail in tails { drawFestoon(&ctx, tail.map { p[$0] }, scale: 0.9) }
        drawFestoon(&ctx, rope.map { p[$0] }, scale: 1)
        for (k, i) in rope.enumerated() where k % 2 == 1 && !pinned.contains(i) {
            let flicker = 0.7 + 0.3 * sin(time * 1.6 + Double(k) * 1.9)
            drawBulb(&ctx, at: p[i] + CGPoint(x: 0, y: 4), tone: bulbTones[(k / 2) % bulbTones.count], glow: flicker)
        }
        for h in hangers { h.draw(&ctx, time: time) }
        for pin in pins { drawBow(&ctx, at: pin) }
    }
}

/// A thick fir rope: four layers of needles fanned both ways, with a few flecks of snow on top.
private func drawFestoon(_ ctx: inout GraphicsContext, _ pts: [CGPoint], scale: CGFloat) {
    guard pts.count > 1 else { return }
    var twig = Path()
    twig.addLines(pts)
    ctx.stroke(twig, with: .color(Color(red: 0.24, green: 0.17, blue: 0.11)), style: StrokeStyle(lineWidth: 1.8 * scale, lineCap: .round))
    let tones = [Color(red: 0.078, green: 0.157, blue: 0.122), Color(red: 0.141, green: 0.271, blue: 0.184),
                 Color(red: 0.247, green: 0.420, blue: 0.310), Color(red: 0.435, green: 0.604, blue: 0.478)]
    for (layer, tone) in tones.enumerated() {
        var needles = Path()
        let base = (10.5 - CGFloat(layer) * 1.9) * scale
        for i in 1..<pts.count {
            let a = pts[i - 1], d = pts[i] - pts[i - 1]
            let len = max(d.length, 0.001)
            let u = CGPoint(x: d.x / len, y: d.y / len)
            let count = max(2, Int((len / 2).rounded()))
            for k in 0..<count {
                let q = a + d * (CGFloat(k) / CGFloat(count))
                let size = base * (0.8 + 0.2 * CGFloat((k * 7 + i * 3) % 5) / 4)
                for side in [-1.0, 1.0] as [CGFloat] {
                    for spread in [0.75, 1.25] as [CGFloat] {
                        let ang = side * (spread + CGFloat(layer) * 0.08)
                        let dir = CGPoint(x: u.x * cos(ang) - u.y * sin(ang), y: u.x * sin(ang) + u.y * cos(ang))
                        needles.move(to: q)
                        needles.addLine(to: q + dir * (size * (spread > 1 ? 0.7 : 1)))
                    }
                }
            }
        }
        let width = (1.3 - CGFloat(layer) * 0.18) * scale + 0.25
        ctx.stroke(needles, with: .color(tone), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
    var snow = Path()
    for i in 1..<pts.count where (i * 5) % 7 <= 2 {
        let t = CGFloat((i * 37) % 10) / 10
        let q = pts[i - 1] + (pts[i] - pts[i - 1]) * t
        let w = 2.4 + CGFloat((i * 13) % 3)
        snow.addEllipse(in: CGRect(x: q.x - w / 2, y: q.y - 4 * scale - 0.8, width: w, height: 1.6))
    }
    ctx.fill(snow, with: .color(.white.opacity(0.5)))
}

/// A velvet bow covering a pin.
private func drawBow(_ ctx: inout GraphicsContext, at c: CGPoint) {
    let velvet = NYTone.cranberry
    var g = ctx
    g.translateBy(x: c.x, y: c.y)
    var ribbons = Path()
    ribbons.move(to: CGPoint(x: -1.5, y: 0))
    ribbons.addLine(to: CGPoint(x: -5, y: 10))
    ribbons.addLine(to: CGPoint(x: -2, y: 9))
    ribbons.addLine(to: CGPoint(x: 0, y: 2))
    ribbons.addLine(to: CGPoint(x: 2, y: 9))
    ribbons.addLine(to: CGPoint(x: 5, y: 10))
    ribbons.addLine(to: CGPoint(x: 1.5, y: 0))
    ribbons.closeSubpath()
    g.fill(ribbons, with: .color(velvet.dark(0.15)))
    for side in [-1.0, 1.0] as [CGFloat] {
        var loop = g
        loop.translateBy(x: side * 6, y: -1)
        loop.rotate(by: .radians(Double(side) * 0.3))
        let rect = CGRect(x: -6, y: -3.6, width: 12, height: 7.2)
        loop.fill(Path(ellipseIn: rect), with: .linearGradient(Gradient(colors: [velvet.light(0.25), velvet.color, velvet.dark(0.35)]),
                                                               startPoint: CGPoint(x: 0, y: -3.6), endPoint: CGPoint(x: 0, y: 3.6)))
    }
    g.fill(Path(ellipseIn: CGRect(x: -2.6, y: -3.6, width: 5.2, height: 5.2)), with: .color(velvet.light(0.15)))
}

private extension NYKind {
    var isIcicle: Bool { if case .icicle = self { return true }; return false }
}

// MARK: - Drawing

private func drawFir(_ ctx: inout GraphicsContext, _ pts: [CGPoint], scale: CGFloat, even: Bool) {
    var twig = Path()
    twig.addLines(pts)
    ctx.stroke(twig, with: .color(Color(red: 0.24, green: 0.17, blue: 0.11)), style: StrokeStyle(lineWidth: 1.6 * scale, lineCap: .round))
    let total = CGFloat(pts.count - 1)
    for (layer, tone) in needleTones.enumerated() {
        var needles = Path()
        let base = (11 - CGFloat(layer) * 2.3) * scale
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let d = b - a
            let len = max(d.length, 0.001)
            let u = CGPoint(x: d.x / len, y: d.y / len)
            let count = max(2, Int(len / 2.4))
            for k in 0..<count {
                let t = CGFloat(k) / CGFloat(count)
                let along = (CGFloat(i - 1) + t) / total
                let q = a + d * t
                let size = base * (1 - 0.5 * along) * (0.85 + 0.15 * CGFloat((k * 7 + i * 3) % 5) / 4)
                for side in [-1.0, 1.0] as [CGFloat] {
                    // Needles point forward and out; the ones underneath are shorter so labels stay readable.
                    let ang: CGFloat = side * (0.95 + CGFloat(layer) * 0.1)
                    let dir = CGPoint(x: u.x * cos(ang) - u.y * sin(ang), y: u.x * sin(ang) + u.y * cos(ang))
                    let down = dir.y > 0.2
                    let s = size * (down && !even ? 0.5 : 1)
                    needles.move(to: q)
                    needles.addLine(to: q + dir * s)
                }
            }
        }
        ctx.stroke(needles, with: .color(tone), style: StrokeStyle(lineWidth: (1.35 - CGFloat(layer) * 0.2) * scale + 0.3, lineCap: .round))
    }
    // A dusting of frost at the tips.
    var frost = Path()
    for i in stride(from: 1, to: pts.count, by: 2) {
        frost.addEllipse(in: CGRect(x: pts[i].x - 1, y: pts[i].y - 3.2 * scale, width: 2, height: 2))
    }
    ctx.fill(frost, with: .color(.white.opacity(0.35)))
}

private func drawBulb(_ ctx: inout GraphicsContext, at c: CGPoint, tone: Color, glow: Double) {
    let halo = CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)
    ctx.fill(Path(ellipseIn: halo), with: .radialGradient(Gradient(colors: [tone.opacity(0.55 * glow), tone.opacity(0)]),
                                                         center: c, startRadius: 0, endRadius: 8))
    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.3, y: c.y - 2.3, width: 4.6, height: 4.6)), with: .color(tone.opacity(0.6 + 0.4 * glow)))
    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1, y: c.y - 1.6, width: 1.4, height: 1.4)), with: .color(.white.opacity(0.9)))
}

/// Draws an ornament hanging from `top`, tilted by `angle` (0 = straight down).
private func drawOrnament(_ ctx: inout GraphicsContext, kind: NYKind, at top: CGPoint, angle: CGFloat, r: CGFloat) {
    var g = ctx
    g.translateBy(x: top.x, y: top.y)
    g.rotate(by: .radians(angle))
    let metal = Gradient(colors: [Color(white: 0.85), NYTone.champagne.color, NYTone.champagne.dark(0.4)])
    switch kind {
    case .ball(let tone):
        let cap = CGRect(x: -r * 0.3, y: 0, width: r * 0.6, height: 3.6)
        let c = CGPoint(x: 0, y: 3 + r)
        let body = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        g.fill(body, with: .radialGradient(Gradient(colors: [tone.light(0.55), tone.color, tone.dark(0.55)]),
                                           center: CGPoint(x: c.x - r * 0.35, y: c.y - r * 0.4), startRadius: 0, endRadius: r * 1.7))
        g.stroke(body, with: .color(.white.opacity(0.16)), lineWidth: 0.6)
        // Window reflection and a soft rim light: that's what makes it read as glass.
        var shine = g
        shine.translateBy(x: c.x - r * 0.38, y: c.y - r * 0.45)
        shine.rotate(by: .radians(-0.6))
        shine.fill(Path(ellipseIn: CGRect(x: -r * 0.32, y: -r * 0.17, width: r * 0.64, height: r * 0.34)), with: .color(.white.opacity(0.62)))
        var rim = Path()
        rim.addArc(center: c, radius: r * 0.82, startAngle: .degrees(20), endAngle: .degrees(110), clockwise: false)
        g.stroke(rim, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        g.fill(Path(roundedRect: cap, cornerRadius: 1), with: .linearGradient(metal, startPoint: CGPoint(x: cap.minX, y: 0), endPoint: CGPoint(x: cap.maxX, y: 0)))
    case .icicle:
        let w = r * 0.95, h = r * 3.8
        var body = Path()
        body.move(to: CGPoint(x: -w / 2, y: 2.5))
        body.addQuadCurve(to: CGPoint(x: 0, y: h), control: CGPoint(x: -w * 0.35, y: h * 0.55))
        body.addQuadCurve(to: CGPoint(x: w / 2, y: 2.5), control: CGPoint(x: w * 0.35, y: h * 0.55))
        body.closeSubpath()
        g.fill(body, with: .linearGradient(Gradient(colors: [NYTone.silver.dark(0.3), Color(white: 0.92), NYTone.silver.color, NYTone.silver.dark(0.45)]),
                                           startPoint: CGPoint(x: -w / 2, y: 0), endPoint: CGPoint(x: w / 2, y: 0)))
        var hi = Path()
        hi.move(to: CGPoint(x: -w * 0.18, y: 5))
        hi.addQuadCurve(to: CGPoint(x: -w * 0.02, y: h * 0.7), control: CGPoint(x: -w * 0.2, y: h * 0.4))
        g.stroke(hi, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        g.fill(Path(roundedRect: CGRect(x: -w * 0.33, y: 0, width: w * 0.66, height: 3), cornerRadius: 1), with: .color(Color(white: 0.8)))
    case .star:
        let c = CGPoint(x: 0, y: r * 1.15)
        var star = Path()
        for k in 0..<10 {
            let rr = k % 2 == 0 ? r * 1.15 : r * 0.48
            let a = -CGFloat.pi / 2 + CGFloat(k) * .pi / 5
            let pt = CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
            if k == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
        }
        star.closeSubpath()
        g.fill(star, with: .linearGradient(Gradient(colors: [NYTone.champagne.light(0.5), NYTone.champagne.color, NYTone.champagne.dark(0.35)]),
                                           startPoint: CGPoint(x: -r, y: 0), endPoint: CGPoint(x: r, y: c.y * 2)))
        g.stroke(star, with: .color(NYTone.champagne.dark(0.5).opacity(0.8)), lineWidth: 0.6)
        g.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.38, y: c.y - r * 0.42, width: r * 0.3, height: r * 0.22)), with: .color(.white.opacity(0.7)))
    case .cone:
        let w = r * 1.15, h = r * 2.0
        let body = Path(ellipseIn: CGRect(x: -w / 2, y: 0, width: w, height: h))
        g.fill(body, with: .linearGradient(Gradient(colors: [Color(red: 0.48, green: 0.33, blue: 0.2), Color(red: 0.26, green: 0.17, blue: 0.1)]),
                                           startPoint: CGPoint(x: -w / 2, y: 0), endPoint: CGPoint(x: w / 2, y: h)))
        var scales = Path()
        for row in 1..<5 {
            let y = h * CGFloat(row) / 5
            let half = w / 2 * sin(.pi * CGFloat(row) / 5)
            for k in stride(from: -half, to: half, by: max(2.4, half * 0.7)) {
                scales.move(to: CGPoint(x: k, y: y))
                scales.addQuadCurve(to: CGPoint(x: k + 2.4, y: y), control: CGPoint(x: k + 1.2, y: y + 2.2))
            }
        }
        g.stroke(scales, with: .color(Color(red: 0.72, green: 0.56, blue: 0.38).opacity(0.75)), lineWidth: 0.7)
        g.fill(Path(ellipseIn: CGRect(x: -w * 0.28, y: h * 0.15, width: w * 0.18, height: h * 0.12)), with: .color(.white.opacity(0.4)))
    case .branch:
        break
    }
}

// MARK: - Views

/// Where on the edge a decoration hangs.
enum NYSpot { case leading(CGFloat), center, trailing(CGFloat) }

private struct NYDecorationView: View {
    let piece: NYPiece
    let kicks: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
                Canvas { ctx, _ in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    piece.advance(to: t, origin: origin, kicks: kicks)
                    piece.draw(&ctx, time: t)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { NYMotion.shared.start() }
        .onDisappear { NYMotion.shared.stop() }
    }
}

private struct NYDecorate: ViewModifier {
    let kind: NYKind
    let spot: NYSpot
    @AppStorage(NewYear.key) private var on = NewYear.inSeason
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kicks = 0
    @State private var piece: NYPiece?

    // Canvas sizes and where the decoration is attached inside them.
    private static let hangSize = CGSize(width: 64, height: 90)
    private static let branchSize = CGSize(width: 128, height: 96)
    private static let branchBase: CGFloat = 40   // distance from canvas top to the button's top edge

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(TapGesture().onEnded { kicks += 1 })
            .overlay(alignment: alignment) {
                if on {
                    decoration
                }
            }
            .zIndex(on ? 1 : 0)
    }

    private var isBranch: Bool { if case .branch = kind { return true }; return false }

    private var alignment: Alignment {
        switch (spot, isBranch) {
        case (.leading, false): return .bottomLeading
        case (.center, false): return .bottom
        case (.trailing, false): return .bottomTrailing
        case (.leading, true): return .topLeading
        case (.center, true): return .top
        case (.trailing, true): return .topTrailing
        }
    }

    @ViewBuilder
    private var decoration: some View {
        let size = isBranch ? Self.branchSize : Self.hangSize
        let current = piece ?? makePiece(size: size)
        NYDecorationView(piece: current, kicks: kicks)
            .frame(width: size.width, height: size.height)
            .offset(offset(size))
            .onAppear { if piece == nil { piece = current } }
    }

    /// Moves the canvas from its overlay alignment so the attachment point lands on the view's edge.
    private func offset(_ size: CGSize) -> CGSize {
        let ax = anchorX(size)
        let dx: CGFloat
        switch spot {
        case .leading(let inset): dx = inset - ax
        case .center: dx = size.width / 2 - ax
        case .trailing(let inset): dx = (size.width - ax) - inset
        }
        // Hangers start just above the bottom edge; branches lie on the top edge.
        let dy = isBranch ? -Self.branchBase : size.height - 1
        return CGSize(width: dx, height: dy)
    }

    /// x of the attachment point inside the canvas.
    private func anchorX(_ size: CGSize) -> CGFloat {
        guard case .branch(let right, _) = kind else { return size.width / 2 }
        return right ? 6 : size.width - 6
    }

    private func makePiece(size: CGSize) -> NYPiece {
        switch kind {
        case .branch(let right, let cone):
            return NYBranch(base: CGPoint(x: anchorX(size), y: Self.branchBase - 1), right: right, cone: cone, still: reduceMotion)
        case .icicle:
            return NYHanger(kind: kind, anchor: CGPoint(x: size.width / 2, y: 0), length: 12, radius: 7, still: reduceMotion)
        default:
            let length: CGFloat = { if case .star = kind { return 10 }; return 16 }()
            return NYHanger(kind: kind, anchor: CGPoint(x: size.width / 2, y: 0), length: length, still: reduceMotion)
        }
    }
}

extension View {
    /// Hangs a New Year ornament under this view, or lays a fir branch on its top edge.
    func newYear(_ kind: NYKind, _ spot: NYSpot = .center) -> some View {
        modifier(NYDecorate(kind: kind, spot: spot))
    }
}

/// The garland across all three tabs. Lives in an overlay over the whole TabView.
struct NYGarlandOverlay: View {
    let tab: Int
    @AppStorage(NewYear.key) private var on = NewYear.inSeason
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bar: CGRect = .zero
    @State private var garland: NYGarland?

    var body: some View {
        ZStack {
            NYTabBarProbe(frame: $bar).frame(width: 0, height: 0)
            if on, bar.width > 0, let garland {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { timeline in
                    Canvas { ctx, _ in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        garland.layout(bar: bar)
                        garland.advance(to: t, origin: .zero, kicks: 0)
                        garland.draw(&ctx, time: t)
                    }
                }
                .onAppear { NYMotion.shared.start() }
                .onDisappear { NYMotion.shared.stop() }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { if garland == nil { garland = NYGarland(still: reduceMotion) } }
        .onChange(of: tab) { _, newTab in
            garland?.pluck(tab: newTab)
        }
    }
}

/// Finds the system tab bar and reports its frame in window coordinates.
private struct NYTabBarProbe: UIViewRepresentable {
    @Binding var frame: CGRect

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        let binding = $frame
        view.onFrame = { f in if binding.wrappedValue != f { binding.wrappedValue = f } }
    }

    final class ProbeView: UIView {
        var onFrame: ((CGRect) -> Void)?
        private var timer: Timer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            timer?.invalidate()
            guard window != nil else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.probe() }
            }
            DispatchQueue.main.async { [weak self] in self?.probe() }
        }

        private func probe() {
            guard let window, let bar = Self.tabBar(in: window), !bar.isHidden, bar.alpha > 0.01 else { return }
            let f = bar.convert(bar.bounds, to: window)
            guard f.width > 0, f.minY < window.bounds.height else { return }
            onFrame?(Self.capsule(in: bar, window: window) ?? f.insetBy(dx: 16, dy: 0))
        }

        /// iOS 26 draws the tabs in a floating glass capsule inside the bar: the widest bar-high view narrower than the bar.
        private static func capsule(in bar: UITabBar, window: UIWindow) -> CGRect? {
            var best: CGRect?
            func walk(_ view: UIView, depth: Int) {
                guard depth < 6 else { return }
                for sub in view.subviews where !sub.isHidden {
                    let f = sub.convert(sub.bounds, to: window)
                    if f.height >= 44, f.height <= 90, f.width >= 150, f.width < bar.bounds.width - 24,
                       f.width > (best?.width ?? 0) { best = f }
                    walk(sub, depth: depth + 1)
                }
            }
            walk(bar, depth: 0)
            return best
        }

        private static func tabBar(in view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for sub in view.subviews { if let bar = tabBar(in: sub) { return bar } }
            return nil
        }
    }
}
