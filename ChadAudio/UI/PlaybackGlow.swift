import SwiftUI

/** Clean light glow in the background that pulses while music plays and fades out on pause.
 *  Downloaded songs play through the app's own engine, so the glow follows the real music (level + bass).
 *  While a song still streams from YouTube there is no access to its sound (WebKit bug 180696) – then it
 *  pulses softly with the play state.
 *  Drawn in one Canvas at 24 fps and paused while off screen (it used to be three full-screen
 *  blended views redrawn at 30 fps on every page at once). */
struct PlaybackGlow: View {
    @EnvironmentObject var store: AppStore
    var strength: Double = 1
    @State private var visible = false

    var body: some View {
        let ink = store.accentInk
        let k = strength * max(0, min(100, store.settings.bgReact)) / 50
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !store.playing || !visible)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let w = Double(size.width), h = Double(size.height)
                // downloaded song: the real music drives it (level + bass from the audio engine);
                // YouTube stream: a soft "beat" every ~0.95 s on top of a slow breath
                let meter = AudioMeter.shared
                let live = meter.live
                let beat = live ? pow(Double(meter.bass), 2.2) * 1.5 : pow(max(0, sin(t * .pi * 2 / 0.95)), 6)
                let breath = live ? Double(meter.level) : 0.5 + 0.5 * sin(t * 0.7)
                let level = (0.55 * breath + 0.45 * beat) * k
                let glows: [(d: Double, op: Double, x: Double, y: Double)] = [
                    (w * (1.05 + 0.10 * level), 0.05 + 0.07 * level, w * (0.5 + 0.08 * sin(t * 0.23)), h * 0.18),
                    (w * (0.85 + 0.12 * beat * k), 0.03 + 0.06 * beat * k, w * (0.25 + 0.06 * cos(t * 0.31)), h * 0.62),
                    (w * (0.75 + 0.08 * breath), 0.025 + 0.05 * breath * k, w * (0.82 + 0.05 * sin(t * 0.41)), h * 0.82),
                ]
                ctx.blendMode = .plusLighter
                for g in glows {
                    let rect = CGRect(x: g.x - g.d / 2, y: g.y - g.d / 2, width: g.d, height: g.d)
                    ctx.fill(Path(ellipseIn: rect),
                             with: .radialGradient(Gradient(colors: [ink.opacity(g.op), ink.opacity(0)]),
                                                   center: CGPoint(x: g.x, y: g.y), startRadius: 0, endRadius: CGFloat(g.d / 2)))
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
