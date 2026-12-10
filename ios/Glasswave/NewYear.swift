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

/// The garland on the tab bar: three fir swags draped between velvet bows, with a gold bead string,
/// warm lights that glow in a slow wave, snow on the needles, and glass balls under the bows.
/// `bar` is the visible tab bar (the floating capsule on iOS 26).
final class NYGarland: NYPiece {
    private struct Rope {
        var p: [CGPoint]
        var o: [CGPoint]
        let rest: CGFloat
        let a: CGPoint
        let b: CGPoint
    }

    private var firs: [Rope] = []
    private var beads: [Rope] = []
    private var pins: [CGPoint] = []
    private var balls: [NYHanger] = []
    private(set) var bar: CGRect = .zero

    override init(still: Bool) { super.init(still: still) }

    func layout(bar: CGRect) {
        guard bar != self.bar, bar.width > 0 else { return }
        self.bar = bar
        // The ends sit on the capsule's rounded shoulders; the bows stand a little above its top edge,
        // so each swag dips to the edge and never covers the tab icons.
        let edgeY = bar.minY + 3, bowY = bar.minY - 8
        pins = [CGPoint(x: bar.minX + 15, y: edgeY),
                CGPoint(x: bar.minX + bar.width / 3, y: bowY),
                CGPoint(x: bar.minX + bar.width * 2 / 3, y: bowY),
                CGPoint(x: bar.maxX - 15, y: edgeY)]
        firs = (0..<3).map { Self.rope(from: pins[$0], to: pins[$0 + 1], slack: 1.06, segment: 6) }
        beads = (0..<3).map {
            Self.rope(from: pins[$0] + CGPoint(x: 0, y: 2), to: pins[$0 + 1] + CGPoint(x: 0, y: 2), slack: 1.09, segment: 5)
        }
        balls = [NYHanger(kind: .ball(.champagne), anchor: pins[1] + CGPoint(x: 0, y: 3), length: 9, radius: 7.5, still: still),
                 NYHanger(kind: .ball(.cranberry), anchor: pins[2] + CGPoint(x: 0, y: 3), length: 9, radius: 7.5, still: still)]
        if still { settle() }
    }

    private static func rope(from a: CGPoint, to b: CGPoint, slack: CGFloat, segment: CGFloat) -> Rope {
        let span = (b - a).length
        let n = max(4, Int((span * slack / segment).rounded()))
        var pts: [CGPoint] = []
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let sag = sin(.pi * t) * 6
            pts.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sag))
        }
        return Rope(p: pts, o: pts, rest: span * slack / CGFloat(n), a: a, b: b)
    }

    private static func step(_ rope: inout Rope, _ force: CGPoint) {
        var p = rope.p, o = rope.o
        let n = p.count - 1
        for i in 1..<n {
            let v = (p[i] - o[i]) * 0.982
            o[i] = p[i]
            p[i] = p[i] + v + force
        }
        for _ in 0..<20 {
            p[0] = rope.a
            p[n] = rope.b
            for i in 1...n {
                let wa: CGFloat = i - 1 == 0 ? 0 : (i == n ? 1 : 0.5)
                let wb: CGFloat = i == n ? 0 : (i - 1 == 0 ? 1 : 0.5)
                link(&p, i - 1, i, rope.rest, wa, wb)
            }
        }
        rope.p = p
        rope.o = o
    }

    func pluck(x: CGFloat) {
        guard !still, !firs.isEmpty else { return }
        for k in firs.indices {
            var r = firs[k]
            for i in r.p.indices { r.o[i].y += 5 * max(0, 1 - abs(r.p[i].x - x) / 60) }
            firs[k] = r
            var b = beads[k]
            for i in b.p.indices { b.o[i].y += 4 * max(0, 1 - abs(b.p[i].x - x) / 60) }
            beads[k] = b
        }
        for ball in balls where abs(ball.anchor.x - x) < bar.width * 0.3 { ball.kick() }
    }

    override func advance(to time: TimeInterval, origin: CGPoint, kicks: Int) {
        super.advance(to: time, origin: origin, kicks: kicks)
        for ball in balls { ball.advance(to: time, origin: origin, kicks: 0) }
    }

    override func step(_ force: CGPoint) {
        let f = force * 0.5
        for k in firs.indices {
            var r = firs[k]
            Self.step(&r, f)
            firs[k] = r
        }
        for k in beads.indices {
            var r = beads[k]
            Self.step(&r, f)
            beads[k] = r
        }
    }

    override func draw(_ ctx: inout GraphicsContext, time: TimeInterval) {
        guard pins.count == 4 else { return }
        for r in beads { drawBeads(&ctx, r.p) }
        for (k, r) in firs.enumerated() { drawFestoon(&ctx, r.p, seed: CGFloat(k) * 31) }
        for (k, r) in firs.enumerated() { drawLights(&ctx, r.p, seed: k, time: time) }
        // Pine cones on the shoulders.
        for (pin, s) in [(pins[0], CGFloat(1)), (pins[3], CGFloat(-1))] {
            drawOrnament(&ctx, kind: .cone, at: pin + CGPoint(x: -4 * s, y: -2), angle: 0.25 * s, r: 5.2)
            drawOrnament(&ctx, kind: .cone, at: pin + CGPoint(x: 3 * s, y: 0), angle: -0.15 * s, r: 5.2)
        }
        for ball in balls { ball.draw(&ctx, time: time) }
        drawBow(&ctx, at: pins[1])
        drawBow(&ctx, at: pins[2])
    }
}

private extension NYKind {
    var isIcicle: Bool { if case .icicle = self { return true }; return false }
}

// MARK: - Garland drawing

private func hash01(_ i: CGFloat) -> CGFloat {
    let s = sin(i * 127.1 + 311.7) * 43758.5453
    return s - floor(s)
}

private struct RopeSample { let q: CGPoint; let u: CGPoint }

/// Points every `step` along a polyline, with the local direction.
private func resample(_ pts: [CGPoint], step: CGFloat) -> [RopeSample] {
    var out: [RopeSample] = []
    var carry: CGFloat = 0
    for i in 1..<pts.count {
        let a = pts[i - 1], d = pts[i] - pts[i - 1]
        let len = max(d.length, 0.0001)
        let u = CGPoint(x: d.x / len, y: d.y / len)
        var s = carry
        while s < len {
            out.append(RopeSample(q: a + u * s, u: u))
            s += step
        }
        carry = s - len
    }
    return out
}

private struct NeedleLayer { let tone: Color; let length: CGFloat; let width: CGFloat }

private let festoonLayers = [
    NeedleLayer(tone: Color(red: 0.063, green: 0.141, blue: 0.102), length: 11, width: 1.6),
    NeedleLayer(tone: Color(red: 0.122, green: 0.239, blue: 0.165), length: 9.6, width: 1.4),
    NeedleLayer(tone: Color(red: 0.200, green: 0.373, blue: 0.259), length: 7.8, width: 1.2),
    NeedleLayer(tone: Color(red: 0.357, green: 0.541, blue: 0.400), length: 5.8, width: 1.0),
    NeedleLayer(tone: Color(red: 0.561, green: 0.710, blue: 0.588), length: 3.6, width: 0.8),
]

/// A round fir rope seen from the side: needles all around it, dark at the back, light at the front.
private func drawFestoon(_ ctx: inout GraphicsContext, _ pts: [CGPoint], seed: CGFloat) {
    let samples = resample(pts, step: 1.25)
    for (layer, style) in festoonLayers.enumerated() {
        var needles = Path()
        let l = CGFloat(layer)
        for (i, s) in samples.enumerated() {
            let fi = CGFloat(i)
            let around = (hash01(fi * 3.1 + l * 17 + seed) * 2 - 1) * .pi
            let side = sin(around)                  // -1 up … +1 down
            let sweep = 0.55 + 0.3 * hash01(fi + seed * 7)
            var len = style.length * (0.7 + 0.3 * hash01(fi * 1.7 + l))
            if side > 0 { len *= 0.8 }              // a little shorter underneath, over the icons
            let normal = CGPoint(x: -s.u.y, y: s.u.x)
            let raw = s.u * sweep + normal * side
            let dir = raw * (1 / max(raw.length, 0.0001))
            needles.move(to: s.q)
            needles.addLine(to: s.q + dir * len)
        }
        ctx.stroke(needles, with: .color(style.tone), style: StrokeStyle(lineWidth: style.width, lineCap: .round))
    }
    var snow = Path()
    for (i, s) in samples.enumerated() {
        let fi = CGFloat(i)
        guard hash01(fi * 5.3 + seed) > 0.78 else { continue }
        let r = 0.6 + hash01(fi) * 0.9
        let c = CGPoint(x: s.q.x + (hash01(fi + 2) - 0.5) * 6, y: s.q.y - 3 - hash01(fi + 9) * 4)
        snow.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }
    ctx.fill(snow, with: .color(.white.opacity(0.55)))
}

private func drawBeads(_ ctx: inout GraphicsContext, _ pts: [CGPoint]) {
    var beads = Path(), shine = Path()
    for s in resample(pts, step: 3.2) {
        beads.addEllipse(in: CGRect(x: s.q.x - 1.4, y: s.q.y - 1.4, width: 2.8, height: 2.8))
        shine.addEllipse(in: CGRect(x: s.q.x - 0.9, y: s.q.y - 1.0, width: 0.9, height: 0.9))
    }
    ctx.fill(beads, with: .color(NYTone.champagne.color))
    ctx.fill(shine, with: .color(Color(red: 1, green: 0.95, blue: 0.81)))
}

private let festoonBulbs = [Color(red: 1.0, green: 0.83, blue: 0.54), Color(red: 1.0, green: 0.60, blue: 0.42),
                            Color(red: 1.0, green: 0.95, blue: 0.79), Color(red: 1.0, green: 0.70, blue: 0.36)]

/// Warm bulbs every 15 pt; their glow runs along the garland in a slow wave.
private func drawLights(_ ctx: inout GraphicsContext, _ pts: [CGPoint], seed: Int, time: TimeInterval) {
    for (i, s) in resample(pts, step: 15).enumerated() where i > 0 {
        let k = i + seed * 5
        let wave = 0.5 + 0.5 * sin(time * 2 - Double(k) * 0.8)
        let glow = 0.55 + 0.45 * wave
        let tone = festoonBulbs[k % festoonBulbs.count]
        let c = CGPoint(x: s.q.x + (hash01(CGFloat(k)) - 0.5) * 3, y: s.q.y + 3)
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)),
                 with: .radialGradient(Gradient(colors: [tone.opacity(0.6 * glow), tone.opacity(0)]), center: c, startRadius: 0, endRadius: 11))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.2, y: c.y - 2.8, width: 4.4, height: 5.6)), with: .color(tone.opacity(0.6 + 0.4 * glow)))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.3, y: c.y - 1.6, width: 1.4, height: 1.4)), with: .color(.white.opacity(0.9)))
    }
}

/// A cranberry velvet bow with two tails.
private func drawBow(_ ctx: inout GraphicsContext, at c: CGPoint) {
    let red = NYTone.cranberry
    var tails = Path()
    for s in [CGFloat(-1), 1] {
        tails.move(to: CGPoint(x: c.x - s, y: c.y + 1))
        tails.addQuadCurve(to: CGPoint(x: c.x + s * 5.5, y: c.y + 12.5), control: CGPoint(x: c.x + s * 6, y: c.y + 8))
        tails.addLine(to: CGPoint(x: c.x + s * 2.3, y: c.y + 11))
        tails.addQuadCurve(to: CGPoint(x: c.x - s * 0.5, y: c.y + 1), control: CGPoint(x: c.x + s * 2, y: c.y + 6))
        tails.closeSubpath()
    }
    ctx.fill(tails, with: .color(red.dark(0.4)))
    for s in [CGFloat(-1), 1] {
        var loop = Path()
        loop.move(to: c)
        loop.addCurve(to: CGPoint(x: c.x + s * 9, y: c.y + 1),
                      control1: CGPoint(x: c.x + s * 4, y: c.y - 8), control2: CGPoint(x: c.x + s * 11, y: c.y - 5))
        loop.addCurve(to: c, control1: CGPoint(x: c.x + s * 7, y: c.y + 4), control2: CGPoint(x: c.x + s * 3, y: c.y + 2))
        ctx.fill(loop, with: .linearGradient(Gradient(colors: [red.light(0.25), red.color, red.dark(0.4)]),
                                             startPoint: CGPoint(x: c.x, y: c.y - 5), endPoint: CGPoint(x: c.x + s * 9, y: c.y + 4)))
    }
    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.4, y: c.y - 2.1, width: 4.8, height: 4.2)), with: .color(red.color))
    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.6, y: c.y - 1.4, width: 2, height: 1.2)), with: .color(.white.opacity(0.35)))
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
            guard bar.width > 0 else { return }
            garland?.pluck(x: bar.minX + bar.width * (CGFloat(newTab) + 0.5) / 3)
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
        view.onFrame = { f in
            guard binding.wrappedValue != f else { return }
            appLog.notice("garland bar \(NSCoder.string(for: f), privacy: .public)")
            binding.wrappedValue = f
        }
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
            onFrame?(Self.visibleBar(bar, frame: f, in: window))
        }

        /// The part of the tab bar you can see: the floating capsule on iOS 26, the whole bar before.
        private static func visibleBar(_ bar: UITabBar, frame f: CGRect, in window: UIWindow) -> CGRect {
            var items = CGRect.null
            func walk(_ view: UIView) {
                for sub in view.subviews where !sub.isHidden && sub.alpha > 0.01 {
                    let name = NSStringFromClass(type(of: sub))
                    if name.contains("Platter") {
                        let r = sub.convert(sub.bounds, to: window)
                        if r.width > 120, r.width < f.width - 8 { items = items.union(r); continue }
                    }
                    if sub is UIControl, sub.bounds.width > 20, sub.bounds.width < f.width / 2 {
                        items = items.union(sub.convert(sub.bounds, to: window))
                    }
                    walk(sub)
                }
            }
            walk(bar)
            if #available(iOS 26.0, *) {
                if !items.isNull, items.width > 120 {
                    // Buttons sit inside the capsule with a little padding.
                    let r = items.insetBy(dx: items.width >= f.width - 8 ? 0 : -6, dy: -4)
                    return CGRect(x: r.minX, y: max(f.minY, r.minY), width: r.width, height: r.height)
                }
                // Fallback: a centred capsule like the system's three-tab bar.
                let w = min(f.width - 40, 290)
                return CGRect(x: f.midX - w / 2, y: f.minY + 6, width: w, height: 60)
            }
            return f
        }

        private static func tabBar(in view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for sub in view.subviews { if let bar = tabBar(in: sub) { return bar } }
            return nil
        }
    }
}
