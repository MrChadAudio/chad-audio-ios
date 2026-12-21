import SwiftUI
import UIKit
import QuartzCore

// AI Enhance level – port of the desktop's EnhLevel (src/components/Enhance.tsx) and MaxSparks.tsx:
// one slider with six stops, Lite 50 / 100, Ultra 50 / 100, Max 50 / 100. Only the tier's name shows above it,
// the last stop reads "Max 2x". On Max the fill turns dark, glows and pulses, and sparks drift through it right → left.

/** Lite / Ultra / Max in one slider (replaces the mode switch and the strength slider) */
struct EnhLevel: View {
    @EnvironmentObject var store: AppStore
    private static let names = ["Lite", "Ultra", "Max"]

    /** 0…5 from the settings, exactly like the desktop: tier · 2 + (strength ≥ 75) */
    private var value: Int {
        let st = store.settings
        let tier = st.enhMode == "realtime" ? 0 : (st.ultraMax ? 2 : 1)
        return tier * 2 + (st.enhStrength >= 75 ? 1 : 0)
    }

    var body: some View {
        let v = value
        let tier = v / 2
        let isMax = store.settings.enhance && tier == 2
        let ac = store.accentInk
        VStack(spacing: 8) {
            Text(v == 5 ? "Max 2x" : EnhLevel.names[tier])
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(isMax ? ac : Color.white)
                .shadow(color: isMax ? ac.opacity(0.8) : .clear, radius: 6)
            GeometryReader { geo in
                let W: Double = geo.size.width
                let run: Double = max(1, W - 34)
                let p: Double = Double(v) / 5
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    ForEach(1..<5, id: \.self) { i in
                        Circle().fill(Color.white.opacity(0.3)).frame(width: 5, height: 5)
                            .position(x: 17 + run * Double(i) / 5, y: 17)
                    }
                    Group {
                        if isMax { MaxSparks(color: ac) } else { Capsule().fill(ac) }
                    }
                    .frame(width: 34 + run * p, height: 34)
                    Circle().fill(Color.white).frame(width: 28, height: 28)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.28), lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .offset(x: 3 + run * p)
                }
                .animation(.easeOut(duration: 0.3), value: v)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let n = Int(((g.location.x - 17) / run * 5).rounded())
                    pick(max(0, min(5, n)))
                })
            }
            .frame(height: 34)
        }
        .accessibilityElement()
        .accessibilityLabel("AI Enhance")
        .accessibilityValue("\(EnhLevel.names[tier]) \(v % 2 == 1 ? 100 : 50) %")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: pick(min(5, value + 1))
            case .decrement: pick(max(0, value - 1))
            @unknown default: break
            }
        }
    }

    /** one stop: switches Enhance on and sets mode, Max and strength in one go (desktop set(n)) */
    private func pick(_ n: Int) {
        if n == value && store.settings.enhance { return }
        Haptics.select()
        let t = n / 2
        var s = store.settings
        s.enhance = true
        s.enhMode = t == 0 ? "realtime" : "ultra"
        s.ultraMax = t == 2
        s.enhStrength = n % 2 == 1 ? 100 : 50
        store.settings = s
    }
}

/** Ultra Max is on: the fill glows and pulses, sparks drift through it from right to left (desktop .max-sparks) */
struct MaxSparks: View {
    var color: Color
    @State private var sim = MaxSparkSim()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            let t: Double = tl.date.timeIntervalSinceReferenceDate
            let pulse: Double = still ? 0 : 0.5 - 0.5 * cos(2 * Double.pi * t / 1.6) // max-glow, 1.6 s
            let age: Double = CACurrentMediaTime() - sim.born
            // max-in: 0.6 → 1.08 → 1, fades in, starts 3× bright
            let u: Double = min(1, age / 0.9)
            let grow: Double = u < 0.35 ? 0.6 + 0.48 * (u / 0.35) : 1.08 - 0.08 * ((u - 0.35) / 0.65)
            let scale: Double = still ? 1 : grow
            let fadeIn: Double = still ? 1 : min(1, u / 0.35)
            Canvas { ctx, size in
                _ = t // the canvas must read the timeline's date, or SwiftUI never redraws it
                sim.frame(&ctx, size, now: CACurrentMediaTime(), still: still, accent: color)
            }
            .background(
                ZStack {
                    Capsule().fill(Color(red: 8 / 255, green: 10 / 255, blue: 8 / 255).opacity(0.88))
                    Capsule().fill(LinearGradient(colors: [color.opacity(0.18), color.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
                }
            )
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.7 * (1 - pulse)), lineWidth: 1))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.5 * pulse), lineWidth: 1))
            .shadow(color: color.opacity(0.8 + 0.2 * pulse), radius: 7 + 4 * pulse)
            .shadow(color: color.opacity(0.45 + 0.15 * pulse), radius: 15 + 8 * pulse)
            .brightness(0.5 * max(0, 1 - u))
            .scaleEffect(scale)
            .opacity(fadeIn)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/** the spark field (desktop MaxSparks.tsx, in points instead of device pixels) */
final class MaxSparkSim {
    struct P { var x, y, v, r, a, ph: Double }
    private var ps: [P] = []
    let born = CACurrentMediaTime()
    private var last = 0.0
    private var w = 0.0, h = 0.0
    /** soft white glow (a sprite, no blur per frame: ~100 are drawn per frame) */
    private static let sprite: Image = {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { c in
            let cols = [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0.55).cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray
            let locs: [CGFloat] = [0, 0.25, 1]
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols, locations: locs) {
                c.cgContext.drawRadialGradient(g, startCenter: CGPoint(x: 16, y: 16), startRadius: 0,
                                               endCenter: CGPoint(x: 16, y: 16), endRadius: 16, options: [])
            }
        }
        return Image(uiImage: img)
    }()

    private func spawn(_ anyX: Bool, _ fast: Double) -> P {
        let x: Double = anyX ? Double.random(in: 0..<1) * w : w + Double.random(in: 0..<1) * 6
        let y: Double = h * (0.12 + 0.76 * Double.random(in: 0..<1))
        let v: Double = (18 + 46 * Double.random(in: 0..<1)) * fast
        let r: Double = 0.5 + Double.random(in: 0..<1) * 1.1
        let a: Double = 0.35 + 0.65 * Double.random(in: 0..<1)
        return P(x: x, y: y, v: v, r: r, a: a, ph: Double.random(in: 0..<6.28))
    }

    func frame(_ ctx: inout GraphicsContext, _ size: CGSize, now: Double, still: Bool, accent: Color) {
        w = size.width; h = size.height
        guard w > 1, h > 1 else { return }
        if ps.isEmpty { for _ in 0..<26 { ps.append(spawn(true, 1)) } }
        let dt: Double = last == 0 ? 0.016 : min(0.05, max(0, now - last))
        last = now
        let age: Double = max(0, now - born)
        let burst: Double = max(0, 1 - age / 1.1) // 1 → 0 over the first 1.1 s
        let want: Int = 26 + Int((60 * burst).rounded())
        while ps.count < want { ps.append(spawn(burst > 0.3, 1 + 2.5 * burst)) }
        let all = Path(CGRect(origin: .zero, size: size))
        // moving sheen, right → left like the sparks
        let sx: Double = w * (1.3 - (now / 1.7).truncatingRemainder(dividingBy: 1) * 1.6)
        let sheen = Gradient(stops: [.init(color: .white.opacity(0), location: 0),
                                     .init(color: .white.opacity(0.16 + 0.3 * burst), location: 0.5),
                                     .init(color: .white.opacity(0), location: 1)])
        ctx.fill(all, with: .linearGradient(sheen, startPoint: CGPoint(x: sx - w * 0.35, y: 0), endPoint: CGPoint(x: sx + w * 0.35, y: 0)))
        if burst > 0 { ctx.fill(all, with: .color(accent.opacity(0.55 * burst * burst))) }
        ctx.blendMode = .plusLighter
        let sprite = ctx.resolve(MaxSparkSim.sprite)
        var i = ps.count - 1
        while i >= 0 {
            var p = ps[i]
            if !still { p.x -= p.v * dt; p.y += sin(now / 0.26 + p.ph) * 0.12 }
            if p.x < -4 {
                if ps.count > want { ps.remove(at: i) } else { ps[i] = spawn(false, 1 + 2.5 * burst) }
                i -= 1
                continue
            }
            ps[i] = p
            let fl: Double = 0.6 + 0.4 * sin(now / 0.09 + p.ph * 3)
            let e1: Double = p.x / (w * 0.18), e2: Double = (w - p.x) / (w * 0.08) + 0.2
            let edge: Double = min(1, min(e1, e2))
            let a: Double = max(0, p.a * fl * edge)
            let s: Double = p.r * 5
            ctx.opacity = a * 0.6
            ctx.draw(sprite, in: CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s))
            ctx.opacity = a
            ctx.fill(Path(CGRect(x: p.x - p.r * 0.5, y: p.y - p.r * 0.5, width: p.r, height: p.r)), with: .color(.white))
            i -= 1
        }
    }
}
