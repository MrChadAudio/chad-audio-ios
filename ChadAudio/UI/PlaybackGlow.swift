import SwiftUI

/** Light in the background that reacts to the music and fades out on pause.
 *  The light is in the design's colour (or the cover's) – never plain white – and very soft: wide
 *  gradients with a long falloff, so it reads as a blurred glow, not as shapes.
 *  Downloaded songs play through the app's own engine: the glow follows the real music – a self-normalising
 *  level, the bass, every kick and a soft colour bloom on a drop.
 *  While a song still streams from YouTube there is no access to its sound (WebKit bug 180696) – then it
 *  pulses softly with the play state.
 *  Drawn in one Canvas at 30 fps, paused while off screen or covered by the full player. */
struct PlaybackGlow: View {
    @ObservedObject private var fps = FrameRate.shared
    @EnvironmentObject var store: AppStore
    var strength: Double = 1
    /** false while something opaque lies on top (the full player over the tabs) */
    var active = true
    @State private var visible = false
    @ObservedObject private var scroll = ScrollActivity.shared

    /** a soft round glow: the colour falls off smoothly over the whole radius (looks blurred) */
    private static func soft(_ c: Color, _ o: Double) -> Gradient {
        Gradient(stops: [
            .init(color: c.opacity(o), location: 0),
            .init(color: c.opacity(o * 0.72), location: 0.22),
            .init(color: c.opacity(o * 0.4), location: 0.46),
            .init(color: c.opacity(o * 0.15), location: 0.7),
            .init(color: c.opacity(0), location: 1),
        ])
    }

    var body: some View {
        let ca = store.glowA
        let cb = store.glowB
        let cc = store.multiColor ? store.glowC : store.glowA
        let k = strength * max(0, min(100, store.settings.bgReact)) / 50
        TimelineView(.animation(minimumInterval: fps.bg, paused: !store.playing || !visible || !active || scroll.scrolling)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: true) { ctx, size in
                let w = Double(size.width), h = Double(size.height)
                let meter = AudioMeter.shared
                let live = meter.live
                let bass = live ? Double(meter.bass) : pow(max(0, sin(t * .pi * 2 / 0.95)), 6) * 0.6
                let level = live ? Double(meter.level) : 0.4 + 0.2 * sin(t * 0.7)
                let kick = live ? Double(meter.kick) : 0
                let drop = live ? Double(meter.drop) : 0
                let b = pow(bass, 1.6)
                func op(_ x: Double) -> Double { max(0, min(0.7, x)) }
                let glows: [(d: Double, op: Double, x: Double, y: Double, c: Color)] = [
                    (w * (1.5 + 0.3 * level * k + 0.35 * drop), op(0.07 + 0.2 * level * k + 0.22 * drop * k), w * (0.5 + 0.08 * sin(t * 0.23)), h * 0.2, ca),
                    (w * (1.3 + 0.4 * b * k + 0.12 * kick * k), op(0.05 + 0.28 * b * k + 0.12 * kick * k), w * (0.22 + 0.06 * cos(t * 0.31)), h * 0.62, cb),
                    (w * (1.2 + 0.28 * level * k), op(0.04 + 0.17 * level * k + 0.08 * kick * k), w * (0.84 + 0.05 * sin(t * 0.41)), h * 0.86, cc),
                ]
                for g in glows {
                    let rect = CGRect(x: g.x - g.d / 2, y: g.y - g.d / 2, width: g.d, height: g.d)
                    ctx.fill(Path(ellipseIn: rect),
                             with: .radialGradient(PlaybackGlow.soft(g.c, g.op), center: CGPoint(x: g.x, y: g.y), startRadius: 0, endRadius: CGFloat(g.d / 2)))
                }
                // every kick: a soft bloom from the bottom
                if kick > 0.05 {
                    let r = h * 0.9
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)),
                             with: .radialGradient(PlaybackGlow.soft(cb, op(0.12 * kick * k)), center: CGPoint(x: w * 0.5, y: h * 1.05), startRadius: 0, endRadius: r))
                }
                // the drop: the screen fills with a soft wash of the colour
                if drop > 0.01 {
                    let f = pow(drop, 1.4)
                    ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)),
                             with: .radialGradient(PlaybackGlow.soft(ca, op(0.3 * f * k)), center: CGPoint(x: w * 0.5, y: h * 0.38),
                                                   startRadius: 0, endRadius: max(w, h) * (0.7 + 0.4 * (1 - drop))))
                }
            }
        }
        .opacity(store.playing ? 1 : 0)
        .animation(.easeInOut(duration: 1.2), value: store.playing)
        .allowsHitTesting(false)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}
