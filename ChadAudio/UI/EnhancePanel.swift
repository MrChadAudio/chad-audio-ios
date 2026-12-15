import SwiftUI

// AI Enhance panel – port of the desktop's src/components/Enhance.tsx + EnhanceEq.tsx:
// long press on the AI button opens it: switch, Lite / Ultra, strength, the dot equalizer of the live sound,
// the stability needle and what the analysis found.

/** what the engine reports for the deck you hear; written by LocalEngine on the main thread */
final class EnhanceLive: ObservableObject {
    static let shared = EnhanceLive()
    /** every 0.5 s (only the panel and the button observe it) */
    @Published var report: EnhanceBrain.Report?
    /** 10× a second while the panel is open – read by the canvas, deliberately not @Published (no re-render storm) */
    var spec: (pre: [Double], post: [Double])?
    private var wanted = 0
    private var hook: ((Bool) -> Void)?

    /** LocalEngine hands over how to switch the engine's live spectrum on / off */
    func attach(_ h: @escaping (Bool) -> Void) {
        hook = h
        h(wanted > 0)
    }

    func wantLive(_ on: Bool) {
        wanted = max(0, wanted + (on ? 1 : -1))
        hook?(wanted > 0)
        if wanted == 0 { spec = nil }
    }
}

// MARK: - button

/** AI Enhance: tap = on / off, long press = the panel (desktop: click / right-click) */
struct EnhanceButton: View {
    @EnvironmentObject var store: AppStore
    @State private var open = false
    @State private var pressed = false

    var body: some View {
        let on = store.settings.enhance
        let ultra = store.settings.enhMode != "realtime"
        let ac = store.colorful ? store.accentColor : Color.clear
        VStack(spacing: 1) {
            if on {
                EnhBars(ultra: ultra, color: store.accentInk, height: 11, width: 1.8)
                    .transition(.opacity)
                Text(ultra ? "ULTRA" : "LITE")
                    .font(.system(size: 6.5, weight: .black)).tracking(0.3).opacity(0.85)
                    .transition(.opacity)
            } else {
                Text("AI").font(.system(size: 12, weight: .heavy))
            }
        }
        .foregroundStyle(on ? Color.white : DS.C.text2)
        .frame(width: FxMetrics.height, height: FxMetrics.height)
        .glassButton(Circle(), tint: on ? ac.opacity(0.55) : nil) {
            ZStack {
                Circle().fill(Color.black.opacity(0.25))
                if on {
                    Circle().fill(LinearGradient(colors: [ac.opacity(0.55), ac.opacity(0.25)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: ac.opacity(0.55), radius: 10)
                        .transition(.opacity)
                }
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(on ? 0.45 : 0.2), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
        }
        .burst(on, color: store.accentInk, radius: 18, sparks: false, duration: 0.65)
        .scaleEffect(pressed ? 0.9 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: pressed)
        .contentShape(Circle())
        .onTapGesture {
            Haptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { store.settings.enhance.toggle() }
        }
        .onLongPressGesture(minimumDuration: 0.4, perform: {
            Haptics.select()
            open = true
        }, onPressingChanged: { pressed = $0 })
        .popover(isPresented: $open, arrowEdge: .bottom) {
            EnhancePanel()
                .environmentObject(store)
                .presentationCompactAdaptation(.popover)
        }
        .accessibilityElement()
        .accessibilityLabel("AI Enhance")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.settings.enhance.toggle() }
        .accessibilityAction(named: L("Einstellungen + Analyse")) { open = true }
    }
}

/** the animated equalizer bars (desktop .enh-eqz: Lite calm, Ultra wild) */
struct EnhBars: View {
    var ultra: Bool
    var color: Color
    var height: CGFloat
    var width: CGFloat
    var n = 5

    var body: some View {
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: width * 0.85) {
                ForEach(0..<n, id: \.self) { i in
                    Capsule()
                        .fill(ultra ? AnyShapeStyle(LinearGradient(colors: [.white, color, color.opacity(0.6)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(color))
                        .frame(width: width, height: height * EnhBars.scale(t, i, ultra))
                }
            }
            .frame(height: height)
            .shadow(color: color.opacity(0.8), radius: ultra ? 3 : 2)
        }
    }

    /** CSS keyframes enhBar (1.1 s, delay −0.23 s·i) and enhBarWild (0.7 s, delay −0.17 s·i) */
    static func scale(_ t: Double, _ i: Int, _ ultra: Bool) -> Double {
        if !ultra {
            let p = ((t + Double(i) * 0.23) / 1.1).truncatingRemainder(dividingBy: 1)
            return 0.3 + 0.7 * (0.5 - 0.5 * cos(2 * Double.pi * p))
        }
        let p = ((t + Double(i) * 0.17) / 0.7).truncatingRemainder(dividingBy: 1)
        let k: [(Double, Double)] = [(0, 0.22), (0.22, 1), (0.48, 0.5), (0.70, 0.9), (1, 0.22)]
        for j in 1..<k.count where p <= k[j].0 {
            let a = k[j - 1], b = k[j], u = (p - a.0) / (b.0 - a.0)
            let e = u * u * (3 - 2 * u) // ease-in-out
            return a.1 + (b.1 - a.1) * e
        }
        return 0.22
    }
}

// MARK: - panel

struct EnhancePanel: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var live = EnhanceLive.shared

    var body: some View {
        let on = store.settings.enhance
        let ultra = store.settings.enhMode != "realtime"
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "waveform").font(.system(size: 15, weight: .semibold))
                Text("AI Enhance").font(.system(size: 16, weight: .bold))
                Spacer()
                Toggle("", isOn: $store.settings.enhance).labelsHidden().tint(store.accentInk)
                    .onChange(of: store.settings.enhance) { _, _ in Haptics.select() }
            }
            HStack(spacing: 10) {
                Text(L("Modus")).font(.system(size: 13)).foregroundStyle(DS.C.text2)
                Picker(L("Modus"), selection: $store.settings.enhMode) {
                    Text("Lite").tag("realtime")
                    Text("Ultra").tag("ultra")
                }
                .pickerStyle(.segmented)
                .onChange(of: store.settings.enhMode) { _, _ in Haptics.select() }
            }
            HStack(spacing: 10) {
                Text(L("Stärke")).font(.system(size: 13)).foregroundStyle(DS.C.text2)
                Slider(value: $store.settings.enhStrength, in: 0...100, step: 1)
                    .tint(store.accentInk)
                Text("\(Int(store.settings.enhStrength.rounded())) %")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                    .onTapGesture(count: 2) { store.settings.enhStrength = 60 }
            }
            if on {
                let r = live.report
                let ready = r?.ready ?? false
                EnhDotEq(ultra: ultra, lock: ready ? (r?.lock ?? 0) : 0, stab: ready ? (r?.stab ?? 0) : 0, color: store.accentInk)
                    .frame(height: 92)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.03)))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(ultra ? store.accentInk.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: ultra ? store.accentInk.opacity(0.45) : .clear, radius: 12)
                EnhStabGauge(v: ready ? (r?.stab ?? 0) : 0, color: store.accentInk)
                analysis(r)
            } else {
                Text(L("Aus. Schalte AI Enhance oben ein, dann siehst du hier live, was die Engine macht."))
                    .font(.system(size: 12)).foregroundStyle(DS.C.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 330)
        .onAppear { if on { live.wantLive(true) } }
        .onDisappear { if store.settings.enhance { live.wantLive(false) } }
        .onChange(of: store.settings.enhance) { _, v in live.wantLive(v) }
    }

    @ViewBuilder private func analysis(_ r: EnhanceBrain.Report?) -> some View {
        if let r, r.ready {
            HStack(spacing: 8) {
                stat(L("Lautheit"), "\(fmt(r.lufsOut)) LUFS")
                stat("True Peak", "\(fmt(r.tpOut)) dBTP")
                stat(L("Bandbreite"), r.cutoff > 0 && r.cutoff < 19000 ? "\(fmt(r.cutoff / 1000)) kHz" : L("voll"))
            }
            // what the correction EQ does right now: up = boost, down = cut
            GeometryReader { geo in
                let h = geo.size.height / 2
                HStack(alignment: .center, spacing: 5) {
                    ForEach(0..<10, id: \.self) { i in
                        let g = i < r.eq.count ? r.eq[i] : 0
                        let len = max(2, min(h, abs(g) / 4 * h))
                        ZStack {
                            Capsule().fill(g >= 0 ? store.accentInk : Color.white.opacity(0.45))
                                .frame(height: len)
                                .offset(y: g >= 0 ? -len / 2 : len / 2)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .animation(.easeOut(duration: 0.5), value: r.eq)
            }
            .frame(height: 40)
        } else {
            Text(!store.isLocal ? L("Wirkt auf gespeicherte Songs: startet, sobald der Song geladen ist …")
                 : r != nil ? L("Analysiert den Song … {s} s", ["s": Int((r?.seconds ?? 0).rounded())]) : L("Startet, sobald ein Song läuft …"))
                .font(.system(size: 12)).foregroundStyle(DS.C.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fmt(_ v: Double) -> String { v.isFinite ? String(format: "%.1f", v) : "–" }

    private func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.system(size: 10.5)).foregroundStyle(DS.C.text3)
            Text(v).font(.system(size: 13, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
    }
}

// MARK: - dot equalizer

/** state of the dot equalizer (desktop DotEq): meters, the random reveal thresholds and the slow fills */
final class EnhDotState {
    static let cols = 28, rows = 11
    /** reopening the panel shortly after: carry on where it was instead of building up again */
    static var memo = (rv: 0.0, rs: 0.0, at: -1e9)
    var lvl = [Double](repeating: 0, count: cols), orig = [Double](repeating: 0, count: cols), diff = [Double](repeating: 0, count: cols)
    var peak = [Double](repeating: 0, count: cols), hold = [Double](repeating: 0, count: cols)
    let thr: [Double] = (0..<(cols * rows)).map { _ in Double.random(in: 0..<0.98) }
    let fthr: [Double] = (0..<(cols * rows)).map { _ in Double.random(in: 0..<0.97) }
    var rv: Double, rs: Double
    var last = 0.0

    init() {
        let now = Date().timeIntervalSinceReferenceDate
        let fresh = now - EnhDotState.memo.at > 240
        rv = fresh ? 0 : EnhDotState.memo.rv
        rs = fresh ? 0 : EnhDotState.memo.rs
    }

    private static func norm(_ db: Double) -> Double { max(0, min(1, (db + 95) / 70)) } // −95 dB empty, −25 dB full

    func step(now: Double, spec: (pre: [Double], post: [Double])?, lock: Int, stab: Int) -> Double {
        let dt = last == 0 ? 0.016 : min(0.05, now - last)
        last = now
        rv += (max(0, min(1, Double(lock) / 100)) - rv) * min(1, dt * 1.6)
        rs += (max(0, min(1, Double(stab) / 100)) - rs) * min(1, dt * 0.35) // slow fill
        EnhDotState.memo = (rv, rs, now)
        for k in 0..<EnhDotState.cols {
            var pre = 0.0, post = 0.0
            if let s = spec, s.pre.count >= 56, s.post.count >= 56 {
                let i = k * 2
                pre = EnhDotState.norm(max(s.pre[i], s.pre[i + 1]))
                post = EnhDotState.norm(max(s.post[i], s.post[i + 1]))
            }
            // fast attack, slow release (like a real meter)
            lvl[k] += (post - lvl[k]) * (post > lvl[k] ? min(1, dt * 22) : min(1, dt * 5))
            orig[k] += (pre - orig[k]) * min(1, dt * 8)
            diff[k] += ((post - pre) * 70 - diff[k]) * min(1, dt * 4) // dB the chain adds (+) or takes (−)
            if lvl[k] >= peak[k] { peak[k] = lvl[k]; hold[k] = 0.6 } else {
                hold[k] -= dt
                if hold[k] <= 0 { peak[k] = max(0, peak[k] - dt * 0.6) }
            }
        }
        return dt
    }
}

/** dot-matrix equalizer of the treated sound: columns light up to the band's level, a ring marks where the original
 *  was; boosted bands glow in the accent colour, cut ones turn pale. The grip reveals the matrix, the stability
 *  fills it dot by dot. */
struct EnhDotEq: View {
    var ultra: Bool
    var lock: Int
    var stab: Int
    var color: Color
    @State private var st = EnhDotState()

    var body: some View {
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            let now = tl.date.timeIntervalSinceReferenceDate
            let spec = EnhanceLive.shared.spec
            Canvas { ctx, size in
                _ = st.step(now: now, spec: spec, lock: lock, stab: stab)
                draw(&ctx, size, now)
            }
        }
        .accessibilityHidden(true)
    }

    private func dot(_ ctx: inout GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ c: Color) {
        ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(c))
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ now: Double) {
        let C = EnhDotState.cols, R = EnhDotState.rows
        let w = size.width, h = size.height
        let cw = w / Double(C), rh = h / Double(R), rad = max(1.2, min(cw, rh) * 0.3)
        ctx.blendMode = .plusLighter // neon: overlapping glows add up
        for k in 0..<C {
            let x = (Double(k) + 0.5) * cw
            let on = Int((st.lvl[k] * Double(R)).rounded())
            let boost = max(0, min(1, st.diff[k] / (ultra ? 4 : 6)))
            let cut = max(0, min(1, -st.diff[k] / 6))
            for j in 0..<R {
                let y = h - (Double(j) + 0.5) * rh
                let vis = max(0, min(1, (st.rv - st.thr[k * R + j]) * 12)) // fades + grows in
                if vis <= 0 { continue }
                if j < on {
                    let top = Double(j) / Double(R) // higher dots glow more
                    let a = min(1, 0.5 + 0.5 * top)
                    let head = j == on - 1
                    let r0 = rad * (0.4 + 0.6 * vis) * (head ? 1.2 : 1)
                    // glow (the desktop's shadowBlur, as a soft halo: cheap enough for every frame)
                    let blur = (ultra ? 9.0 : 5.0) * (0.35 + boost) + (head ? 6 : 0)
                    dot(&ctx, x, y, r0 + blur * 0.45, color.opacity(0.16 * vis))
                    let fill = cut > 0.08 ? Color.white.opacity(a * (0.35 + 0.3 * (1 - cut)) * vis) : color.opacity(a * (boost > 0.08 ? 1 : 0.7) * vis)
                    dot(&ctx, x, y, r0, fill)
                    if head { dot(&ctx, x, y, r0 * 0.45, Color.white.opacity(0.75 * vis)) }
                } else {
                    let fill = max(0, min(1, (st.rs - st.fthr[k * R + j]) * 10))
                    let r1 = rad * (0.4 + 0.6 * vis)
                    if fill > 0 {
                        // filled dot: accent colour, breathing with the column's level (the equalizer stays visible on top)
                        let a = fill * (0.22 + 0.5 * st.lvl[k] + 0.12 * sin(now / 0.42 + Double(k) * 0.7 + Double(j)))
                        dot(&ctx, x, y, r1 * (0.7 + 0.25 * fill) + 2 * fill, color.opacity(0.1 * fill * vis))
                        dot(&ctx, x, y, r1 * (0.7 + 0.25 * fill), color.opacity(max(0.08, a) * vis))
                    } else {
                        dot(&ctx, x, y, r1 * 0.8, Color.white.opacity(0.05 * vis))
                    }
                }
            }
            // ring: where the original song was in this band
            let oj = Int((st.orig[k] * Double(R)).rounded()) - 1
            if oj >= 0 && oj != on - 1 {
                let yy = h - (Double(oj) + 0.5) * rh, rr = rad * 1.35
                ctx.stroke(Path(ellipseIn: CGRect(x: x - rr, y: yy - rr, width: 2 * rr, height: 2 * rr)), with: .color(.white.opacity(0.45 * st.rv)), lineWidth: 1)
            }
            // peak dot
            let pj = Int((st.peak[k] * Double(R)).rounded()) - 1
            if pj >= on {
                let yy = h - (Double(pj) + 0.5) * rh
                dot(&ctx, x, yy, rad * 1.9, Color.white.opacity(0.18 * st.rv))
                dot(&ctx, x, yy, rad * 0.9, Color.white.opacity(st.rv))
            }
        }
    }
}

// MARK: - stability gauge

/** stability of the engine on this song as a mechanical needle gauge: three zones in the accent colour
 *  (weak / normal / strong), the needle swings with a little overshoot (desktop StabGauge) */
struct EnhStabGauge: View {
    var v: Int
    var color: Color

    private static func pt(_ p: Double, _ r: Double) -> CGPoint {
        let a = Double.pi * (1 - p / 100) // 0 % left, 100 % right
        return CGPoint(x: 60 + r * cos(a), y: 58 - r * sin(a))
    }

    private static func arc(_ p0: Double, _ p1: Double) -> Path {
        Path { p in
            p.move(to: pt(p0, 46))
            for i in 1...40 { p.addLine(to: pt(p0 + (p1 - p0) * Double(i) / 40, 46)) }
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack(alignment: .topLeading) {
                EnhStabGauge.arc(0, 49).stroke(color.opacity(0.28), style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                EnhStabGauge.arc(51, 79).stroke(color.opacity(0.6), style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                EnhStabGauge.arc(81, 100).stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                    .shadow(color: color.opacity(0.7), radius: 4)
                Path { p in
                    for i in 0...10 {
                        p.move(to: EnhStabGauge.pt(Double(i) * 10, 36))
                        p.addLine(to: EnhStabGauge.pt(Double(i) * 10, i % 5 == 0 ? 41 : 39))
                    }
                }
                .stroke(Color.white.opacity(0.45), lineWidth: 1)
                Path { p in
                    p.move(to: CGPoint(x: 58.6, y: 58)); p.addLine(to: CGPoint(x: 60, y: 16)); p.addLine(to: CGPoint(x: 61.4, y: 58)); p.closeSubpath()
                }
                .fill(Color.white)
                .shadow(color: .black.opacity(0.5), radius: 1, y: 1)
                .rotationEffect(.degrees(Double(v) / 100 * 180 - 90), anchor: UnitPoint(x: 60.0 / 120, y: 58.0 / 66))
                .animation(.spring(response: 1.1, dampingFraction: 0.55), value: v)
                Circle().fill(color).overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.5))
                    .frame(width: 10, height: 10).position(x: 60, y: 58)
            }
            .frame(width: 120, height: 66)
            VStack(alignment: .leading, spacing: 2) {
                (Text("\(v)").font(.system(size: 24, weight: .heavy)) + Text("%").font(.system(size: 12, weight: .bold)).foregroundColor(.white.opacity(0.7)))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.4), value: v)
                Text(L("Stabilität").uppercased()).font(.system(size: 10)).tracking(0.8).opacity(0.6)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .accessibilityElement()
        .accessibilityLabel(L("Stabilität") + " \(v) %")
    }
}
