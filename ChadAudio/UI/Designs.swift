import SwiftUI
import UIKit

// Designs (like the desktop): curated two-colour palettes. Each one sets both accent channels – a strong key
// colour (a) and a light counter colour (b) – plus a deep base tone for the background.
// "Stars" is pure black with a clean night sky: a slowly turning spiral galaxy, crisp star layers and
// bright four-point stars that twinkle; the galaxy core breathes with the music.

struct Design: Identifiable, Hashable {
    let id: String
    let name: String
    let a: [Double]
    let b: [Double]
    let deep: [Double]
}

let DESIGNS: [Design] = [
    Design(id: "polar", name: "Polar", a: [64, 176, 255], b: [236, 248, 255], deep: [4, 20, 40]),
    Design(id: "flamingo", name: "Flamingo", a: [255, 46, 140], b: [255, 208, 228], deep: [34, 4, 20]),
    Design(id: "crimson", name: "Crimson", a: [232, 14, 50], b: [255, 214, 210], deep: [28, 2, 8]),
    Design(id: "forest", name: "Forest", a: [30, 210, 118], b: [214, 255, 228], deep: [2, 20, 11]),
    Design(id: "stars", name: "Stars", a: [240, 243, 255], b: [120, 150, 255], deep: [0, 0, 0]),
]

func designById(_ id: String?) -> Design? { DESIGNS.first { $0.id == id } }

/** background of a design: deep base tone with the key colour glowing in from the corners */
struct DesignBackdrop: View {
    let d: Design
    var body: some View {
        if d.id == "stars" {
            Color.black
        } else {
            ZStack {
                Color(rgb: d.deep)
                RadialGradient(colors: [Color(rgb: d.a, opacity: 0.5), .clear], center: UnitPoint(x: 0.1, y: -0.08), startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Color(rgb: d.b, opacity: 0.16), .clear], center: UnitPoint(x: 1.05, y: 0.18), startRadius: 0, endRadius: 380)
                RadialGradient(colors: [Color(rgb: d.a, opacity: 0.32), .clear], center: UnitPoint(x: 0.75, y: 1.18), startRadius: 0, endRadius: 460)
                RadialGradient(colors: [.clear, Color.black.opacity(0.6)], center: UnitPoint(x: 0.45, y: 0.35), startRadius: 220, endRadius: 760)
            }
        }
    }
}

/** the swatch in the settings */
struct DesignSwatch: View {
    let d: Design
    let active: Bool
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if d.id == "stars" {
                    Color.black
                    Canvas { ctx, size in
                        let pts: [(Double, Double, Double)] = [(0.2, 0.25, 1.2), (0.7, 0.2, 0.8), (0.45, 0.55, 1.6), (0.8, 0.7, 1), (0.15, 0.8, 0.7), (0.6, 0.85, 0.9), (0.35, 0.35, 0.6), (0.9, 0.4, 0.7)]
                        for p in pts {
                            let r = p.2
                            ctx.fill(Path(ellipseIn: CGRect(x: p.0 * size.width - r, y: p.1 * size.height - r, width: r * 2, height: r * 2)), with: .color(.white))
                        }
                        ctx.fill(Path(ellipseIn: CGRect(x: size.width * 0.5 - 16, y: size.height * 0.55 - 5, width: 32, height: 10)),
                                 with: .radialGradient(Gradient(colors: [Color(rgb: [200, 210, 255], opacity: 0.8), .clear]), center: CGPoint(x: size.width * 0.5, y: size.height * 0.55), startRadius: 0, endRadius: 16))
                    }
                } else {
                    LinearGradient(colors: [Color(rgb: d.a), Color(rgb: d.deep)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(colors: [Color(rgb: d.b, opacity: 0.55), .clear], center: .topTrailing, startRadius: 0, endRadius: 50)
                }
            }
            .frame(height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(active ? Color.white : Color.white.opacity(0.12), lineWidth: active ? 2 : 1))
            Text(d.name)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.55))
        }
    }
}

// MARK: Stars sky

/** pre-rendered pieces of the night sky (built once, off the main thread) */
private final class SkyArt {
    static let shared = SkyArt()
    private(set) var galaxy: CGImage?
    private(set) var layers: [CGImage] = []
    private var building = false
    private let lock = NSLock()

    var ready: Bool { lock.withLock { galaxy != nil && layers.count == 2 } }

    func build(_ done: @escaping () -> Void) {
        let go: Bool = lock.withLock { if building || galaxy != nil { return false }; building = true; return true }
        guard go else { if ready { done() }; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let g = SkyArt.renderGalaxy(900)
            let l1 = SkyArt.renderStars(w: 900, h: 1900, count: 900, rMin: 0.35, rMax: 0.9, aMin: 0.15, aMax: 0.55)
            let l2 = SkyArt.renderStars(w: 900, h: 1900, count: 220, rMin: 0.7, rMax: 1.5, aMin: 0.35, aMax: 0.85)
            self.lock.withLock {
                self.galaxy = g
                self.layers = [l1, l2].compactMap { $0 }
                self.building = false
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    private static func gauss() -> Double {
        var u = 0.0, v = 0.0
        while u == 0 { u = Double.random(in: 0..<1) }
        while v == 0 { v = Double.random(in: 0..<1) }
        return sqrt(-2 * log(u)) * cos(2 * .pi * v)
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func blob(_ g: CGContext, _ x: Double, _ y: Double, _ r: Double, _ c: (Double, Double, Double), _ a: Double) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let cols = [CGColor(colorSpace: cs, components: [c.0, c.1, c.2, a])!, CGColor(colorSpace: cs, components: [c.0, c.1, c.2, a * 0.4])!,
                    CGColor(colorSpace: cs, components: [c.0, c.1, c.2, 0])!] as CFArray
        guard let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.45, 1]) else { return }
        g.drawRadialGradient(grad, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }

    /** face-on two-arm spiral galaxy, S×S, transparent outside */
    static func renderGalaxy(_ S: Int) -> CGImage? {
        guard let g = context(S, S) else { return nil }
        let R = Double(S) / 2
        g.translateBy(x: R, y: R)
        let unit = Double(S) / 1600
        let ARMS = 2.0, PITCH = 0.23
        func armAt(_ r: Double, _ arm: Double) -> Double { arm * (.pi * 2 / ARMS) + log(max(r, 0.02) / 0.06) / PITCH }
        func polar(_ r: Double, _ a: Double) -> (Double, Double) { (cos(a) * r * R, sin(a) * r * R) }
        // disk light
        blob(g, 0, 0, R * 0.98, (0.98, 0.9, 0.84), 0.3)
        blob(g, 0, 0, R * 0.5, (0.6, 0.67, 0.94), 0.06)
        g.setBlendMode(.plusLighter)
        // gas: blue clouds along the arms, rarer pink emission knots
        for i in 0..<300 {
            let r = 0.14 + pow(Double.random(in: 0..<1), 0.9) * 0.74
            let (x, y) = polar(r + gauss() * 0.01, armAt(r, Double(i % 2)) + gauss() * 0.12)
            let pink = Double.random(in: 0..<1) < 0.22
            let col = pink ? (1.0, 0.38, 0.67) : (Double.random(in: 0..<1) < 0.5 ? (0.38, 0.55, 1.0) : (0.55, 0.67, 1.0))
            blob(g, x, y, Double.random(in: 14...52) * unit * (1.2 - r * 0.4) * 2, col, pink ? Double.random(in: 0.06...0.12) : Double.random(in: 0.05...0.1))
        }
        // star dust along the arms and in the disk
        for i in 0..<14000 {
            let onArm = i % 5 != 0
            let r = onArm ? 0.08 + pow(Double.random(in: 0..<1), 0.75) * 0.85 : pow(Double.random(in: 0..<1), 1.6) * 0.95
            let a = onArm ? armAt(r, Double(i % 2)) + gauss() * (0.1 + r * 0.12) : Double.random(in: 0..<(2 * .pi))
            let (x, y) = polar(r, a)
            let warm = r < 0.25 ? 0.7 : 0.15
            let c: (Double, Double, Double) = Double.random(in: 0..<1) < warm ? (1, 0.9, 0.78) : (0.78, 0.85, 1)
            let s = Double.random(in: 0.5...1.4) * unit * 2
            g.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: Double.random(in: 0.25...0.8) * (1 - r * 0.5))
            g.fillEllipse(in: CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s))
        }
        // dust lanes: darker streaks on the inner edge of the arms
        g.setBlendMode(.normal)
        for i in 0..<160 {
            let r = 0.18 + Double.random(in: 0..<1) * 0.6
            let (x, y) = polar(r, armAt(r, Double(i % 2)) - 0.16 + gauss() * 0.04)
            blob(g, x, y, Double.random(in: 10...26) * unit * 2, (0, 0, 0), 0.18)
        }
        g.setBlendMode(.plusLighter)
        // bright core + bloom
        blob(g, 0, 0, R * 0.22, (1, 0.93, 0.82), 0.75)
        blob(g, 0, 0, R * 0.08, (1, 0.98, 0.94), 0.95)
        blob(g, 0, 0, R * 0.5, (0.7, 0.75, 1), 0.08)
        // young star clusters along the arms
        for i in 0..<70 {
            let r = 0.2 + Double.random(in: 0..<1) * 0.65
            let (x, y) = polar(r, armAt(r, Double(i % 2)) + gauss() * 0.05)
            blob(g, x, y, Double.random(in: 4...9) * unit * 2, (0.8, 0.86, 1), 0.5)
        }
        return g.makeImage()
    }

    /** a layer of fine stars on transparent */
    static func renderStars(w: Int, h: Int, count: Int, rMin: Double, rMax: Double, aMin: Double, aMax: Double) -> CGImage? {
        guard let g = context(w, h) else { return nil }
        for _ in 0..<count {
            let x = Double.random(in: 0..<Double(w)), y = Double.random(in: 0..<Double(h))
            let r = Double.random(in: rMin...rMax)
            let tint = Double.random(in: 0..<1)
            let c: (Double, Double, Double) = tint < 0.15 ? (1, 0.88, 0.8) : tint < 0.4 ? (0.8, 0.86, 1) : (1, 1, 1)
            g.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: Double.random(in: aMin...aMax))
            g.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        return g.makeImage()
    }
}

/** the "Stars" design's sky: star layers that drift very slowly, the turning galaxy, twinkling cross stars */
struct StarsSky: View {
    var react: Double = 0.5
    @State private var visible = false
    @State private var ready = SkyArt.shared.ready

    private struct Bright { var x, y, s, tw, sp: Double; var tint: Int }
    private static let bright: [Bright] = (0..<26).map { _ in
        Bright(x: .random(in: 0.03...0.97), y: .random(in: 0.03...0.97), s: .random(in: 0.6...1.4), tw: .random(in: 0...(2 * .pi)),
               sp: .random(in: 0.25...0.8), tint: Int.random(in: 0...2))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !visible || !ready)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                let art = SkyArt.shared
                // star layers with a slow parallax drift
                for (i, img) in art.layers.enumerated() {
                    let speed = i == 0 ? 0.6 : 1.4
                    let h = size.width * Double(img.height) / Double(img.width)
                    let off = (t * speed).truncatingRemainder(dividingBy: h)
                    let image = Image(decorative: img, scale: 1)
                    for k in 0..<3 {
                        let y = -off + Double(k) * h
                        if y > size.height || y + h < 0 { continue }
                        ctx.draw(image, in: CGRect(x: 0, y: y, width: size.width, height: h))
                    }
                }
                // the galaxy: tilted disk turning slowly, core breathing with the bass
                let meter = AudioMeter.shared
                let bass = Double(meter.bass)
                let level = Double(meter.level)
                let kick = Double(meter.kick)
                let drop = Double(meter.drop)
                let R = react * 2
                let cx = size.width * 0.52, cy = size.height * 0.4
                if let gal = art.galaxy {
                    // the disk swells with the bass, jumps on every kick and blooms on a drop
                    let pump = 1 + (0.05 * pow(bass, 1.5) + 0.035 * kick) * R + 0.14 * pow(drop, 1.4) * R
                    let w = size.width * 1.25 * pump
                    var g = ctx
                    g.translateBy(x: cx, y: cy)
                    g.rotate(by: .degrees(-24))
                    g.scaleBy(x: 1, y: 0.42)
                    g.rotate(by: .radians(t * 0.012 + 0.08 * drop))
                    g.opacity = min(1, 0.72 + 0.28 * level * R + 0.3 * drop)
                    g.draw(Image(decorative: gal, scale: 1), in: CGRect(x: -w / 2, y: -w / 2, width: w, height: w))
                    // the core glows with the bass and flares on a drop
                    var c = ctx
                    c.blendMode = .plusLighter
                    let cr = size.width * (0.18 + 0.12 * bass * R + 0.45 * drop * R)
                    c.fill(Path(ellipseIn: CGRect(x: cx - cr, y: cy - cr, width: cr * 2, height: cr * 2)),
                           with: .radialGradient(Gradient(colors: [Color(rgb: [235, 225, 255], opacity: min(0.85, 0.12 + 0.3 * pow(bass, 1.5) * R + 0.2 * kick * R + 0.6 * drop)),
                                                                   Color(rgb: [150, 140, 255], opacity: min(0.5, 0.06 + 0.15 * bass * R + 0.35 * drop)), .clear]),
                                                 center: CGPoint(x: cx, y: cy), startRadius: 0, endRadius: cr))
                    // drop: a shock ring runs through the galaxy's plane
                    if drop > 0.01 {
                        var r = ctx
                        r.blendMode = .plusLighter
                        r.translateBy(x: cx, y: cy)
                        r.rotate(by: .degrees(-24))
                        r.scaleBy(x: 1, y: 0.42)
                        let e = 1 - pow(drop, 2)
                        let rr = size.width * (0.1 + 1.2 * e)
                        r.stroke(Path(ellipseIn: CGRect(x: -rr, y: -rr, width: rr * 2, height: rr * 2)),
                                 with: .color(Color(rgb: [200, 210, 255], opacity: min(0.9, 0.8 * drop * R))), lineWidth: 3 + 30 * drop)
                    }
                    // anamorphic light streak through the core that breathes with the bass
                    var s = ctx
                    s.translateBy(x: size.width * 0.52, y: size.height * 0.4)
                    s.rotate(by: .degrees(-24))
                    let sw = size.width * (0.7 + 0.6 * bass * R + 0.9 * drop * R)
                    s.fill(Path(ellipseIn: CGRect(x: -sw / 2, y: -1.2, width: sw, height: 2.4)),
                           with: .linearGradient(Gradient(colors: [.clear, Color(rgb: [190, 205, 255], opacity: min(1, 0.35 + 0.45 * bass * R + 0.5 * drop)), .clear]),
                                                 startPoint: CGPoint(x: -sw / 2, y: 0), endPoint: CGPoint(x: sw / 2, y: 0)))
                }
                // bright stars with a clean four-point cross, twinkling slowly
                for b in StarsSky.bright {
                    let tw = min(1.3, 0.55 + 0.45 * sin(t * b.sp + b.tw) + 0.35 * kick * R + 0.6 * drop)
                    let x = b.x * size.width, y = b.y * size.height
                    let col: Color = b.tint == 0 ? Color(rgb: [255, 236, 220]) : b.tint == 1 ? Color(rgb: [200, 215, 255]) : .white
                    let L = (4 + 7 * tw) * b.s
                    let core = 1.1 * b.s
                    ctx.fill(Path(ellipseIn: CGRect(x: x - core * 3, y: y - core * 3, width: core * 6, height: core * 6)),
                             with: .radialGradient(Gradient(colors: [col.opacity(0.35 * tw), .clear]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: core * 3))
                    var p = Path()
                    p.move(to: CGPoint(x: x - L, y: y)); p.addLine(to: CGPoint(x: x + L, y: y))
                    p.move(to: CGPoint(x: x, y: y - L)); p.addLine(to: CGPoint(x: x, y: y + L))
                    ctx.stroke(p, with: .linearGradient(Gradient(colors: [.clear, col.opacity(0.85 * tw), .clear]), startPoint: CGPoint(x: x - L, y: y - L), endPoint: CGPoint(x: x + L, y: y + L)), lineWidth: 0.7)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - core, y: y - core, width: core * 2, height: core * 2)), with: .color(col.opacity(0.95)))
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            visible = true
            if !ready { SkyArt.shared.build { ready = true } }
        }
        .onDisappear { visible = false }
    }
}
