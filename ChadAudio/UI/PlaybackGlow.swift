import SwiftUI

/** Light in the background that reacts to the music and fades out on pause.
 *  Downloaded songs play through the app's own engine: the glow follows the real music – a self-normalising
 *  level, the bass, every kick and a big flash + shock ring on a drop.
 *  While a song still streams from YouTube there is no access to its sound (WebKit bug 180696) – then it
 *  pulses softly with the play state.
 *  Drawn in one Canvas at 30 fps and paused while off screen. */
struct PlaybackGlow: View {
    @EnvironmentObject var store: AppStore
    var strength: Double = 1
    @State private var visible = false

    var body: some View {
        let ink = store.accentInk
        let ink2 = store.colorful ? store.accent2Color : ink
        let k = strength * max(0, min(100, store.settings.bgReact)) / 50
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !store.playing || !visible)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let w = Double(size.width), h = Double(size.height)
                let meter = AudioMeter.shared
                let live = meter.live
                let bass = live ? Double(meter.bass) : pow(max(0, sin(t * .pi * 2 / 0.95)), 6) * 0.6
                let level = live ? Double(meter.level) : 0.4 + 0.2 * sin(t * 0.7)
                let kick = live ? Double(meter.kick) : 0
                let drop = live ? Double(meter.drop) : 0
                let b = pow(bass, 1.6)
                func op(_ x: Double) -> Double { max(0, min(0.9, x)) }
                let glows: [(d: Double, op: Double, x: Double, y: Double, c: Color)] = [
                    (w * (1.1 + 0.35 * level * k + 0.4 * drop), op(0.08 + 0.26 * level * k + 0.3 * drop * k), w * (0.5 + 0.08 * sin(t * 0.23)), h * 0.18, ink),
                    (w * (0.9 + 0.45 * b * k + 0.15 * kick * k), op(0.05 + 0.38 * b * k + 0.18 * kick * k), w * (0.25 + 0.06 * cos(t * 0.31)), h * 0.6, ink2),
                    (w * (0.8 + 0.3 * level * k), op(0.04 + 0.22 * level * k + 0.12 * kick * k), w * (0.82 + 0.05 * sin(t * 0.41)), h * 0.84, ink),
                ]
                ctx.blendMode = .plusLighter
                for g in glows {
                    let rect = CGRect(x: g.x - g.d / 2, y: g.y - g.d / 2, width: g.d, height: g.d)
                    ctx.fill(Path(ellipseIn: rect),
                             with: .radialGradient(Gradient(colors: [g.c.opacity(g.op), g.c.opacity(0)]),
                                                   center: CGPoint(x: g.x, y: g.y), startRadius: 0, endRadius: CGFloat(g.d / 2)))
                }
                // every kick: a soft bloom from the bottom
                if kick > 0.05 {
                    let r = h * 0.75
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)),
                             with: .radialGradient(Gradient(colors: [ink2.opacity(op(0.16 * kick * k)), .clear]),
                                                   center: CGPoint(x: w * 0.5, y: h * 1.02), startRadius: 0, endRadius: r))
                }
                // the drop: the whole screen lights up, a shock ring runs out from the middle
                if drop > 0.01 {
                    let e = 1 - drop  // 0 → 1 over the flash
                    let f = pow(drop, 1.6)
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)),
                             with: .radialGradient(Gradient(colors: [Color.white.opacity(op(0.32 * f * k)), ink.opacity(op(0.3 * f * k)), ink2.opacity(op(0.14 * f * k)), .clear]),
                                                   center: CGPoint(x: w * 0.5, y: h * 0.38), startRadius: 0, endRadius: max(w, h) * 0.9))
                    let rr = max(w, h) * (0.08 + 1.1 * (1 - pow(1 - e, 3)))
                    let ring = Path(ellipseIn: CGRect(x: w * 0.5 - rr, y: h * 0.38 - rr, width: rr * 2, height: rr * 2))
                    ctx.stroke(ring, with: .color(ink.opacity(op(0.55 * drop * k))), lineWidth: 2 + 26 * drop)
                    ctx.stroke(ring, with: .color(Color.white.opacity(op(0.5 * drop * k))), lineWidth: 1.2)
                }
            }
        }
        .blendMode(.plusLighter)
        .opacity(store.playing ? 1 : 0)
        .animation(.easeInOut(duration: 1.2), value: store.playing)
        .allowsHitTesting(false)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}
