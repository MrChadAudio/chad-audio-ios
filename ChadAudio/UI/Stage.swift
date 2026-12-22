import SwiftUI
import QuartzCore

// The desktop's stage design on the phone (src/stage.css, Home.tsx, EnhanceEq.tsx): black stage, the cover is the light,
// one display face (Archivo, expanded), the equalizer as one fine line, dot clouds for AI Enhance.

extension Font {
    /** the desktop's --display face */
    static func stage(_ size: CGFloat) -> Font { .custom("ArchivoStage", size: size) }
}

// MARK: - the equalizer: one fine line

final class WaveState {
    static let n = 40
    private var lvl = [Double](repeating: 0, count: n), slow = [Double](repeating: 0.3, count: n)
    private var amp = 0.0, last = 0.0

    /** one frame; returns the line's heights 0…1 and how awake it is */
    func step(still: Bool) -> ([Double], Double) {
        let now = CACurrentMediaTime(), dt = max(0, min(0.05, now - last)), N = WaveState.n
        last = now
        let live = EnhanceLive.shared
        let playing = now - live.specAt < 0.3 && live.specEnergy
        amp += ((playing ? 1 : 0) - amp) * min(1, dt * 3)
        var raw = [Double](repeating: 0, count: N)
        if playing, let s = live.spec?.post, s.count > 1 {
            for k in 0..<N {
                let p = Double(k) / Double(N - 1) * Double(s.count - 1) * 0.92, i = min(s.count - 2, Int(p)), f = p - Double(i)
                let v = max(0, min(1, (s[i] * (1 - f) + s[i + 1] * f + 95) / 70))
                slow[k] += (v - slow[k]) * min(1, dt * 0.8)
                // what moves right now counts most, how loud the band is only a little: never a full block
                raw[k] = max(0, min(1, 0.3 * v + 2.4 * (v - slow[k])))
            }
        }
        var out = [Double](repeating: 0, count: N)
        for k in 0..<N {
            let v = 0.25 * raw[max(0, k - 1)] + 0.5 * raw[k] + 0.25 * raw[min(N - 1, k + 1)]
            lvl[k] += (v - lvl[k]) * min(1, dt * (v > lvl[k] ? 12 : 4.5))
            out[k] = (still ? 0.3 : 1) * lvl[k] * pow(sin(Double.pi * (Double(k) + 0.5) / Double(N)), 0.7)
        }
        return (out, amp)
    }
}

/** the equalizer: one fine line that rises with the music and runs out into nothing at both ends */
struct WaveLine: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var fps = FrameRate.shared
    @ObservedObject private var scroll = ScrollActivity.shared
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var phase
    /** false while something lies on top of it */
    var active = true
    @State private var st = WaveState()
    @State private var wants = false
    @State private var shown = false
    /** keeps drawing a moment after a pause, so the line settles */
    @State private var settling = false

    var body: some View {
        let a = store.glowA, b = store.glowB
        TimelineView(.animation(minimumInterval: fps.bg, paused: !shown || !active || scroll.scrolling || !(store.playing || settling))) { tl in
            Canvas { ctx, size in
                _ = tl.date
                let (v, amp) = st.step(still: still)
                let w = Double(size.width), h = Double(size.height), N = v.count
                func y(_ k: Int) -> Double { h * 0.72 - h * 0.62 * v[k] }
                func x(_ k: Int) -> Double { Double(k) / Double(N - 1) * w }
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y(0)))
                for k in 0..<(N - 1) {
                    p.addQuadCurve(to: CGPoint(x: (x(k) + x(k + 1)) / 2, y: (y(k) + y(k + 1)) / 2), control: CGPoint(x: x(k), y: y(k)))
                }
                p.addLine(to: CGPoint(x: w, y: y(N - 1)))
                func ink(_ o: Double) -> GraphicsContext.Shading {
                    .linearGradient(Gradient(stops: [.init(color: a.opacity(0), location: 0), .init(color: a.opacity(o), location: 0.18),
                                                     .init(color: b.opacity(o), location: 0.75), .init(color: b.opacity(0), location: 1)]),
                                    startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
                }
                ctx.stroke(p, with: ink(0.12), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                ctx.stroke(p, with: ink(0.5 + 0.45 * amp), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { shown = true; want() }
        .onDisappear { shown = false; want() }
        .onChange(of: phase) { _, _ in want() }
        .onChange(of: active) { _, _ in want() }
        .onChange(of: store.playing) { _, on in
            settling = !on
            if !on { DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { settling = false } }
        }
    }

    /** the engine only measures the live spectrum while a line is really on screen */
    private func want() {
        let w = shown && active && phase != .background
        if w != wants { wants = w; EnhanceLive.shared.wantLive(w) }
    }
}

// MARK: - AI transition: two songs become one

/** port of the desktop's Braid (EnhanceEq.tsx): behind the front the two lines are twisted into each other, in front of
 *  it they still run side by side; at the end both lie down on one line */
final class BraidState {
    private struct Dot { var x = 0.0, y = 0.0, vx = 0.0, vy = 0.0, life = 0.0, max = 1.0 }
    private var front = -1.0, clock = 0.0, beat = 0.0, last = 0.0
    private var dots = [Dot](repeating: Dot(), count: 24)

    private static func ease(_ v: Double) -> Double { let x = max(0, min(1, v)); return x * x * (3 - 2 * x) }

    func draw(_ ctx: inout GraphicsContext, _ size: CGSize, fx: MixFxState, still: Bool, a: Color, b: Color) {
        let now = CACurrentMediaTime(), dt = max(0, min(0.05, now - last)), date = Date()
        last = now
        let p = min(1, max(0, date.timeIntervalSince(fx.start) / fx.len))
        // the player opened in the middle of a mix starts where the mix is
        front = front < 0 ? p : front + (p - front) * min(1, dt * 2.5)
        if !still { clock += dt }
        let per = 60 / max(60, min(200, fx.bpm))
        let hit = exp(-5 * clock.truncatingRemainder(dividingBy: per) / per)
        beat += (hit - beat) * min(1, dt * (hit > beat ? 14 : 5))
        let w = Double(size.width), h = Double(size.height)
        guard w > 0, h > 0 else { return }
        let k = min(1, h / 44) // the mini player's line is flatter
        let cy = h / 2, x0 = front * w
        let turn = fx.swapAt.map { exp(-max(0, date.timeIntervalSince($0)) * 1.7) } ?? 0
        let open = BraidState.ease(front * 8) * (1 - BraidState.ease((front - 0.93) / 0.07))
        func y(_ x: Double, _ side: Double) -> Double {
            let m = BraidState.ease((x0 - x) / 46 + 0.5) // 1 = twisted, 0 = still side by side
            let twist = sin(x * 0.045 - clock * 2.1 + (side > 0 ? 0 : Double.pi)) * (9 + 3 * beat + 5 * turn)
            let apart = side * (7 + 2.2 * sin(x * 0.013 + clock * 0.9 + side))
            return cy + k * open * (m * twist + (1 - m) * apart)
        }
        let F = max(0.02, min(0.96, front)), edge = min(F * 0.5, 0.05)
        func ink(_ c: Color, _ o: Double) -> GraphicsContext.Shading {
            .linearGradient(Gradient(stops: [.init(color: c.opacity(0), location: 0), .init(color: c.opacity(min(1, 0.55 * o)), location: edge),
                                             .init(color: c.opacity(min(1, o)), location: F), .init(color: c.opacity(min(1, 0.3 * o)), location: F + 0.02),
                                             .init(color: c.opacity(min(1, 0.24 * o)), location: 0.985), .init(color: c.opacity(0), location: 1)]),
                            startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
        }
        let n = max(60, Int(w / 5))
        for (side, c) in [(-1.0, Color.white), (1.0, a)] {
            var path = Path()
            for i in 0...n {
                let x = Double(i) / Double(n) * w, pt = CGPoint(x: x, y: y(x, side))
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: ink(a, 0.1 + 0.08 * beat + 0.2 * turn), style: StrokeStyle(lineWidth: 8 * k, lineCap: .round, lineJoin: .round))
            ctx.stroke(path, with: ink(c, 0.8 + 0.2 * beat), style: StrokeStyle(lineWidth: 1.6 + 0.8 * turn, lineCap: .round, lineJoin: .round))
        }
        // small dots hold the two lines together where they are twisted
        for x in stride(from: 12.0, to: max(12, x0 - 16), by: 12) {
            let u = y(x, 1), v = y(x, -1), gap = abs(u - v)
            if gap < 7 { continue }
            ctx.opacity = min(1, x / 60) * (0.25 + 0.5 * pow(min(1, x / x0), 2)) * min(1, (gap - 7) / 8)
            for q in [0.33, 0.67] {
                ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: u + (v - u) * q - 1, width: 2, height: 2)), with: .color(b))
            }
        }
        // the front: a soft light the lines meet in, dots drift off it
        ctx.opacity = 1
        let r = min(h / 2, (30 + 10 * beat + 40 * turn) * k), lit = min(1, open * (0.4 + 0.25 * beat + 0.35 * turn))
        ctx.fill(Path(ellipseIn: CGRect(x: x0 - r, y: cy - r, width: 2 * r, height: 2 * r)),
                 with: .radialGradient(Gradient(stops: [.init(color: a.opacity(lit), location: 0), .init(color: a.opacity(lit * 0.35), location: 0.35), .init(color: a.opacity(0), location: 1)]),
                                       center: CGPoint(x: x0, y: cy), startRadius: 0, endRadius: r))
        for i in dots.indices {
            dots[i].life -= dt
            if dots[i].life <= 0 && !still && open > 0.3 && Double.random(in: 0..<1) < dt * (1.6 + 6 * turn) {
                let l = 1.4 + Double.random(in: 0..<1.6)
                dots[i] = Dot(x: x0, y: cy + Double.random(in: -7...7) * k, vx: -14 - Double.random(in: 0..<34), vy: Double.random(in: -8...8) * k, life: l, max: l)
            }
            if dots[i].life <= 0 { continue }
            dots[i].x += dots[i].vx * dt
            dots[i].y += dots[i].vy * dt
            let d = dots[i], q = d.life / d.max, s = 0.7 + 0.9 * q
            ctx.opacity = open * sin(Double.pi * q) * min(1, max(0, (cy - abs(d.y - cy)) / 10))
            ctx.fill(Path(ellipseIn: CGRect(x: d.x - s, y: d.y - s, width: 2 * s, height: 2 * s)), with: .color(q > 0.6 ? .white : a))
        }
    }
}

struct Braid: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var still
    var fx: MixFxState
    @State private var st = BraidState()
    var body: some View {
        let a = store.glowA, b = store.glowB
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            Canvas { ctx, size in
                _ = tl.date
                st.draw(&ctx, size, fx: fx, still: still, a: a, b: b)
            }
        }
        .id(fx.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/** the equalizer line; while two songs are mixed it splits into the two twisted lines */
struct StageLine: View {
    @EnvironmentObject var store: AppStore
    var active = true
    var body: some View {
        let fx = store.mixFx
        ZStack {
            WaveLine(active: active && fx == nil).opacity(fx == nil ? 1 : 0)
            if let fx, active { Braid(fx: fx).transition(.opacity) }
        }
    }
}

// MARK: - AI Enhance: dot clouds

final class CloudState {
    /** how far the clouds have built up on this song: reopening the panel carries on */
    static var memo = (fill: 0.0, song: "")
    private static let clouds: [(x: Double, y: Double, r: Double, p: Double)] = [(0.071, 0.113, 1, 0), (0.053, 0.087, 1.15, 2.1), (0.097, 0.061, 0.8, 4.2), (0.043, 0.103, 0.7, 5.4)]
    private var clock = Double.random(in: 0..<100), glow = 0.0, beat = 0.0, ring = -1.0, rest = 0.0, last = 0.0
    private var full = CloudState.memo.fill > 0.93

    private static func rnd(_ i: Int, _ j: Int) -> Double {
        let x = sin(Double(i) * 127.1 + Double(j) * 311.7) * 43758.5453
        return x - floor(x)
    }

    func draw(_ ctx: inout GraphicsContext, _ size: CGSize, fill to: Double, song: String, playing: Bool, still: Bool, tint: [Color]) {
        let now = CACurrentMediaTime(), dt = max(0, min(0.05, now - last))
        last = now
        if CloudState.memo.song != song { CloudState.memo = (0, song); full = false; ring = -1 }
        if playing { CloudState.memo.fill += (max(0.06, min(1, to)) - CloudState.memo.fill) * min(1, dt * 0.5) }
        let f = max(0.06, still ? to : CloudState.memo.fill)
        glow += ((playing ? 1 : 0.35) - glow) * min(1, dt * 1.6)
        let kick = playing ? Double(AudioMeter.shared.kick) : 0
        beat += (kick - beat) * min(1, dt * (kick > beat ? 9 : 3))
        if !still && playing { clock += dt }
        if !full && f > 0.93 { full = true; ring = 0 }
        if ring >= 0 {
            ring += dt * 0.55
            if ring > 1.3 { ring = -1; rest = 7 }
        } else if full && playing {
            rest -= dt
            if rest <= 0 { ring = 0 }
        }
        let w = Double(size.width), h = Double(size.height)
        guard w > 0, h > 0 else { return }
        let nx = max(8, Int((w / 12).rounded())), ny = max(4, Int((h / 12).rounded()))
        let px = w / Double(nx), py = h / Double(ny)
        let sz = min(w * 0.5, h) * (0.13 + 0.15 * f) * (1 + 0.08 * beat)
        let cl = CloudState.clouds.enumerated().map { n, k -> (x: Double, y: Double, s: Double, a: Double) in
            let grown = max(0, min(1, (f - Double(n) * 0.24) * 5 + (n > 0 ? 0 : 0.35)))
            return (w * (0.5 + 0.4 * sin(clock * k.x * 6.28 + k.p)), h * (0.5 + 0.34 * sin(clock * k.y * 6.28 + k.p * 1.7)),
                    1 / (2 * pow(sz * k.r, 2)), (0.62 + 0.38 * sin(clock * 0.55 + k.p)) * grown)
        }
        for i in 0..<nx {
            for j in 0..<ny {
                let x = (Double(i) + 0.5) * px, y = (Double(j) + 0.5) * py
                let mid = hypot((x / w - 0.5) * 2, (y / h - 0.5) * 0.9)
                let on = max(0, min(1, (f * 1.25 - 0.55 * mid - 0.5 * CloudState.rnd(i, j) + 0.06) * 6))
                if on <= 0 { continue }
                var v = 0.0
                for k in cl {
                    let dx = x - k.x, dy = y - k.y
                    v += k.a * exp(-(dx * dx * 0.7 + dy * dy) * k.s)
                }
                v = min(1, v * (0.5 + 0.5 * f)) * glow
                if ring >= 0 { v = min(1, v + 0.5 * glow * exp(-pow((mid - ring) / 0.11, 2)) * (1.3 - ring)) }
                v = max(v, 0.55 * sin(on * Double.pi)) // a dot that has just joined lights up
                let e = min(1, (Double(min(i, nx - 1 - i)) + 0.6) / 3)
                ctx.opacity = min(1, (0.08 + 0.08 * f + 0.78 * v) * e * min(1, on * 2))
                let r = 1 + 1.5 * v
                ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(tint[min(tint.count - 1, i * tint.count / nx)]))
            }
        }
    }
}

/** AI Enhance: a grid of tiny dots, soft clouds drift through it and slowly fill up while the engine learns the song */
struct DotCloud: View {
    var fill: Double
    var song: String
    var a: [Double]
    var b: [Double]
    @EnvironmentObject var store: AppStore
    @State private var st = CloudState()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let tint: [Color] = (0..<9).map { i in Color(rgb: zip(a, b).map { $0 + ($1 - $0) * Double(i) / 8 }) }
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            Canvas { ctx, size in
                _ = tl.date
                st.draw(&ctx, size, fill: fill, song: song, playing: store.playing, still: still, tint: tint)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - home: the current song on stage

/** the cover as the light of the stage: full width from the very top, running out into the black floor */
struct StageArt: View {
    @EnvironmentObject var store: AppStore
    var id: String
    var body: some View {
        CoverImage(id: id, radius: 0, big: true)
            .saturation(store.coverSaturation)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.5),
                                         .init(color: .black.opacity(0.45), location: 0.76), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.3)))
            .id(id)
            .transition(.opacity)
            .allowsHitTesting(false)
    }
}

struct StageHero: View {
    @EnvironmentObject var store: AppStore
    var track: Track
    @State private var spin = 0.0

    var body: some View {
        let isCur = store.current?.id == track.id
        let on = isCur && store.playing
        let p = prettify(track)
        let size: CGFloat = p.title.count > 34 ? 32 : p.title.count > 16 ? 42 : 58
        VStack(alignment: .leading, spacing: 0) {
            StageHello()
            Spacer(minLength: 210)
            Text(isCur ? (on ? L("Läuft gerade") : L("Pausiert")) : L("Weiterhören"))
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
            Text(p.title)
                .font(.stage(size)).tracking(-size * 0.04).lineSpacing(-size * 0.12)
                .lineLimit(2).minimumScaleFactor(0.45)
                .padding(.top, 4)
            Text(p.artist).font(.system(size: 19, weight: .medium)).foregroundStyle(.white.opacity(0.86)).lineLimit(1).padding(.top, 2)
            HStack(spacing: 10) {
                Button { isCur ? store.toggle() : store.playList([track]) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: on ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
                        Text(on ? L("Pause") : L("Abspielen"))
                    }
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 22).frame(height: 50)
                    .background(Capsule().fill(.white))
                }
                Button {
                    withAnimation(.easeOut(duration: 0.8)) { spin += 360 }
                    Task { await store.songRadio(track) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles").rotationEffect(.degrees(spin))
                        Text(L("Song-Radio")).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 16).frame(height: 50)
                    .background(Capsule().fill(.white.opacity(0.14)))
                }
                Button { store.toggleFavorite(track) } label: {
                    Image(systemName: store.isFav(track.id) ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                        .frame(width: 50, height: 50).background(Circle().fill(.white.opacity(0.14)))
                }
                .accessibilityLabel(L("Zu Favoriten hinzufügen"))
            }
            .foregroundStyle(.white)
            .buttonStyle(PressScale())
            .padding(.top, 18)
            StageLine(active: !store.nowPlayingOpen).frame(height: 62).padding(.horizontal, -DS.S.page).padding(.top, 6)
        }
        .padding(.horizontal, DS.S.page)
        .padding(.top, 10)
        .background(alignment: .top) {
            GeometryReader { g in
                StageArt(id: track.id).frame(width: g.size.width, height: g.size.width * 1.16)
            }
            .padding(.top, -70) // up behind the status bar
        }
        .contentShape(Rectangle())
        .onTapGesture { if isCur { Haptics.touch(); store.nowPlayingOpen = true } }
        .animation(DS.A.smooth, value: track.id)
    }
}

/** greeting, date and the line of the day, small on top of the stage */
struct StageHello: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting()).font(.system(size: 16, weight: .semibold))
                Text("\(todayString()) · \(L(chadQuoteOfLaunch))").font(.system(size: 13)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { store.tab = .settings } label: {
                Image("ChadFace").resizable().scaledToFill().frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(L("Einstellungen"))
        }
    }
}

/** quick tiles: the last songs, each one lit by its own cover */
struct QuickTiles: View {
    @EnvironmentObject var store: AppStore
    var tracks: [Track]
    var list: [Track]
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach(tracks) { t in
                let p = prettify(t)
                Button { store.playList(list, start: list.firstIndex { $0.id == t.id } ?? 0) } label: {
                    HStack(spacing: 10) {
                        CoverImage(id: t.id, radius: 0).frame(width: 60, height: 60)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.85).multilineTextAlignment(.leading)
                            Text(p.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                    }
                    .foregroundStyle(.white)
                    .background {
                        ZStack {
                            BlurredCover(id: t.id, amount: 0.3, saturation: store.colorful ? 1.9 : 0, brightness: -0.1)
                            Color.black.opacity(0.42)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
            }
        }
        .padding(.horizontal, DS.S.page)
    }
}
