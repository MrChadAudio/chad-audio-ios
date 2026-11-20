import SwiftUI

/** Clean light glow in the background that pulses while music plays and fades out on pause.
 *  Note: it follows the play state, not the actual audio – iOS gives the app no access to the
 *  YouTube player's sound (WebKit bug 180696), so a real audio-reactive equalizer isn't possible. */
struct PlaybackGlow: View {
    @EnvironmentObject var store: AppStore
    var strength: Double = 1

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !store.playing)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            // soft "beat": a quick swell every ~0.95 s on top of a slow breath
            let beat = pow(max(0, sin(t * .pi * 2 / 0.95)), 6)
            let breath = 0.5 + 0.5 * sin(t * 0.7)
            let level = (0.55 * breath + 0.45 * beat) * strength
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                ZStack {
                    glow(size: w * (1.05 + 0.10 * level), opacity: 0.05 + 0.07 * level)
                        .position(x: w * (0.5 + 0.08 * sin(t * 0.23)), y: h * 0.18)
                    glow(size: w * (0.85 + 0.12 * beat * strength), opacity: 0.03 + 0.06 * beat * strength)
                        .position(x: w * (0.25 + 0.06 * cos(t * 0.31)), y: h * 0.62)
                    glow(size: w * (0.75 + 0.08 * breath), opacity: 0.025 + 0.05 * breath * strength)
                        .position(x: w * (0.82 + 0.05 * sin(t * 0.41)), y: h * 0.82)
                }
            }
        }
        .opacity(store.playing ? 1 : 0)
        .animation(.easeInOut(duration: 1.2), value: store.playing)
        .allowsHitTesting(false)
    }

    private func glow(size: CGFloat, opacity: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [store.accentInk.opacity(opacity), .clear], center: .center, startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
            .blendMode(.plusLighter)
    }
}
