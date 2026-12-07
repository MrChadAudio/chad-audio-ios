import SwiftUI

// Cinema mode of the lyrics (like the desktop app's fullscreen "Kino-Modus"):
// full screen, blurred cover as a dark backdrop, calm star dust drifting upwards, the lyrics
// centered and big, and the sung line lights up word by word.
// Switched on in Settings → Lyrics; then the lyrics tab of the player shows a "Kino" button.

struct CineWord { let text: String; let s: Double; let e: Double }

private func syllables(_ w: String) -> Int {
    var n = 0, inVowel = false
    for ch in w.lowercased() {
        let v = "aeiouyäöü".contains(ch)
        if v && !inVowel { n += 1 }
        inVowel = v
    }
    return max(1, n)
}

/** start / end of every word: the line is sung from its stamp for ~0.26 s per syllable
 *  (at most 90 % of the gap to the next line), split over the words by syllable count – same as desktop */
func wordTimes(_ line: LyricLine, next: Double?) -> [CineWord] {
    let end = next ?? line.t + 6
    let parts = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !parts.isEmpty else { return [] }
    let weights = parts.map { Double(syllables($0)) + 0.35 }
    let total = weights.reduce(0, +)
    let sylTotal = Double(parts.reduce(0) { $0 + syllables($1) })
    let sing = max(0.45, min((end - line.t) * 0.9, sylTotal * 0.26 + 0.2))
    var acc = 0.0
    return parts.enumerated().map { i, text in
        let s = line.t + (acc / total) * sing
        acc += weights[i]
        return CineWord(text: text, s: s, e: line.t + (acc / total) * sing)
    }
}

struct CinemaLyricsView: View {
    let lines: [LyricLine]
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var clock: PlaybackClock
    @Environment(\.dismiss) private var dismiss
    @State private var userScrolled = Date.distantPast
    // the player reports the position every 0.5 s; in between it is extrapolated for a smooth word sweep
    @State private var basePos = 0.0
    @State private var baseAt = Date()

    var body: some View {
        ZStack {
            backdrop
            CinemaStarDust()
            lyrics
            controls
        }
        .statusBarHidden()
        .onAppear { basePos = clock.position; baseAt = Date() }
        .onChange(of: clock.position) { _, p in basePos = p; baseAt = Date() }
    }

    private func livePos(_ now: Date) -> Double {
        guard store.playing else { return clock.position }
        return basePos + min(0.6, now.timeIntervalSince(baseAt)) * store.fxConfig.rate
    }

    // MARK: backdrop

    private var backdrop: some View {
        ZStack {
            Color.black
            if let t = store.current {
                BlurredCover(id: t.id, amount: 0.22, saturation: store.colorful ? 1.6 : 0)
                    .scaleEffect(1.4)
                    .opacity(0.3)
                    .animation(.easeInOut(duration: 1), value: t.id)
            }
            RadialGradient(colors: [Color.black.opacity(0.25), Color.black.opacity(0.85)],
                           center: .center, startRadius: 40, endRadius: 520)
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom).frame(height: 90)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).frame(height: 110)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: lyrics

    private var lyrics: some View {
        let cur = lines.lastIndex { $0.t <= clock.position + 0.25 } ?? -1
        return ScrollViewReader { proxy in
            ScrollView {
                // one clock drives both the word light and the floating wave, so the sung line keeps
                // floating too (a separate repeatForever animation froze while that line redrew every frame)
                TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
                let now = tl.date
                let t = now.timeIntervalSinceReferenceDate
                VStack(spacing: 26) {
                    Color.clear.frame(height: 280)
                    ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                        Group {
                            if i == cur {
                                activeLine(l, next: i + 1 < lines.count ? lines[i + 1].t : nil, now: now)
                            } else {
                                (l.text.isEmpty ? Text("♪") : LyricFx.text(l.text, alpha: i < cur ? 0.4 : 0.6, iconSize: 26))
                                    .foregroundStyle(Color.white.opacity(i < cur ? max(0.12, 0.45 - Double(cur - i) * 0.07) : 0.4))
                                    .blur(radius: i > cur ? min(2.5, Double(i - cur) * 0.6) : 0)
                            }
                        }
                        .font(.system(size: 30, weight: .heavy))
                        .kerning(-0.5)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .scaleEffect(i == cur ? 1.06 : 1)
                        .offset(floatOffset(i, t))
                        .rotationEffect(.degrees(0.35 * sin(t * 2 * .pi / 6.8 - Double(i) * 0.55 + 1.2)))
                        .id(i)
                        .contentShape(Rectangle())
                        .onTapGesture { Haptics.touch(); store.seek(l.t) }
                        .animation(.easeOut(duration: 0.45), value: cur)
                    }
                    Color.clear.frame(height: 340)
                }
                .padding(.horizontal, 26)
                }
            }
            .scrollIndicators(.hidden)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.24),
                                         .init(color: .black, location: 0.76), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in userScrolled = Date() })
            .onAppear { if cur >= 0 { proxy.scrollTo(cur, anchor: .center) } }
            .onChange(of: cur) { _, c in
                guard c >= 0, Date().timeIntervalSince(userScrolled) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.55)) { proxy.scrollTo(c, anchor: .center) }
            }
        }
    }

    /** gentle wave: each line floats up and down a little later than the one above */
    private func floatOffset(_ i: Int, _ t: Double) -> CGSize {
        let ph = t * 2 * .pi / 6.8 - Double(i) * 0.55
        return CGSize(width: 1.5 * sin(ph + 1.2), height: 5 * sin(ph))
    }

    /** the sung line: every word fills with light the moment it is sung */
    private func activeLine(_ l: LyricLine, next: Double?, now: Date) -> some View {
        let words = wordTimes(l, next: next)
        return Group {
            let pos = livePos(now)
            if words.isEmpty {
                Text("♪").foregroundStyle(.white)
            } else {
                words.enumerated().reduce(Text("")) { acc, item in
                    let (i, w) = item
                    let v = max(0, min(1, (pos - w.s) / max(0.08, w.e - w.s)))
                    // key words light up in their own colours; the gradient shimmers while the line is sung
                    let shimmer = 0.35 * sin(now.timeIntervalSinceReferenceDate * 2.4 + Double(i))
                    let word = LyricFx.word(w.text, alpha: 0.45 + 0.55 * v, shift: shimmer, iconSize: 28)
                        ?? Text(w.text).foregroundColor(Color.white.opacity(0.34 + 0.66 * v))
                    return i == 0 ? word : acc + Text(" ") + word
                }
                .shadow(color: (LyricFx.glow(l.text) ?? store.accentInk).opacity(0.7), radius: 16)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
            }
        }
    }

    // MARK: controls (faded, like the desktop)

    private var controls: some View {
        VStack {
            HStack(alignment: .center, spacing: 12) {
                Button { Haptics.touch(); dismiss() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 18, weight: .bold))
                        .frame(width: 40, height: 40)
                        .glassButton(Circle()) { Circle().fill(.white.opacity(0.1)) }
                }
                .buttonStyle(PlainPress())
                if let t = store.current {
                    let p = prettify(t)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        Text(p.artist).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer()
                Button { Haptics.touch(); store.toggle() } label: {
                    Image(systemName: store.playing ? "pause.fill" : "play.fill").font(.system(size: 18, weight: .bold))
                        .frame(width: 40, height: 40)
                        .glassButton(Circle()) { Circle().fill(.white.opacity(0.1)) }
                }
                .buttonStyle(PlainPress())
            }
            .foregroundStyle(.white)
            .opacity(0.55)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            Spacer()
        }
    }
}

/** calm star dust drifting slowly upwards behind the lyrics (no beat reaction) */
private struct CinemaStarDust: View {
    private struct Mote { var x, y, r, vy, vx, a, ph: Double }
    private static let motes: [Mote] = (0..<60).map { _ in
        Mote(x: .random(in: 0...1), y: .random(in: 0...1), r: .random(in: 0.5...1.4),
             vy: .random(in: 0.006...0.02), vx: .random(in: -0.003...0.003), a: .random(in: 0.12...0.47), ph: .random(in: 0...6.28))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            Canvas(rendersAsynchronously: true) { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                for m in Self.motes {
                    var y = (m.y - t * m.vy).truncatingRemainder(dividingBy: 1.04)
                    if y < -0.02 { y += 1.04 }
                    var x = (m.x + t * m.vx + sin(t * 0.4 + m.ph) * 0.01).truncatingRemainder(dividingBy: 1)
                    if x < 0 { x += 1 }
                    let rect = CGRect(x: x * size.width, y: y * size.height, width: m.r * 2, height: m.r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(.white.opacity(m.a)))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
