import SwiftUI
import UIKit
import QuartzCore

// AI Enhance panel – port of the desktop's src/components/Enhance.tsx + EnhanceEq.tsx:
// long press on the AI button opens it: switch, Lite / Ultra, strength, the dot equalizer of the live sound,
// the stability needle and what the analysis found.

/** what the engine reports for the deck you hear; written by LocalEngine on the main thread */
final class EnhanceLive: ObservableObject {
    static let shared = EnhanceLive()
    /** every 0.5 s (only the panel and the button observe it) */
    @Published var report: EnhanceBrain.Report?
    /** 10× a second while the panel is open – read by the canvas, deliberately not @Published (no re-render storm) */
    var spec: (pre: [Double], post: [Double])? {
        didSet {
            guard let s = spec else { return }
            specAt = CACurrentMediaTime()
            specEnergy = (s.post.max() ?? -120) > -95
        }
    }
    /** when the last spectrum came and whether it had sound in it (the desktop's "playing": bus energy) */
    var specAt = -1e9
    var specEnergy = false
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
    @State private var maxMenu = false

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
                modes(ultra)
            }
            .overlay(alignment: .bottomTrailing) {
                if maxMenu {
                    maxCard.offset(y: 50).transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .topTrailing)))
                }
            }
            .zIndex(2)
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
                EnhDotEq(ultra: ultra, lock: ready ? (r?.lock ?? 0) : 0, stab: ready ? (r?.stab ?? 0) : 0, color: store.accentInk, song: store.current?.id ?? "")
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

    /** Lite / Ultra (desktop Seg); Ultra carries the MAX badge and the chevron that opens the Max menu (long press too) */
    private func modes(_ ultra: Bool) -> some View {
        HStack(spacing: 2) {
            seg(!ultra, tap: { store.settings.enhMode = "realtime" }) {
                Text("Lite").font(.system(size: 13, weight: .semibold))
            }
            seg(ultra, tap: { store.settings.enhMode = "ultra" }) {
                HStack(spacing: 5) {
                    Text("Ultra").font(.system(size: 13, weight: .semibold))
                    if store.settings.ultraMax { maxBadge }
                    chevron
                }
            }
            .onLongPressGesture(minimumDuration: 0.4) { openMenu(true) }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.08)))
        .frame(maxWidth: .infinity)
    }

    private var maxBadge: some View {
        Text("MAX").font(.system(size: 9.5, weight: .heavy)).tracking(0.5)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 6).fill(store.accentInk.opacity(0.85)))
            .foregroundStyle(Color.white)
            .shadow(color: store.accentInk.opacity(0.7), radius: 5)
    }

    private var chevron: some View {
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            .rotationEffect(.degrees(maxMenu ? 180 : 0))
            .frame(width: 18, height: 18)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(maxMenu ? 0.2 : 0.1)))
            .opacity(maxMenu ? 1 : 0.75)
            .contentShape(Rectangle())
            .onTapGesture { openMenu(!maxMenu) }
            .accessibilityLabel(L("Ultra-Optionen"))
            .accessibilityAddTraits(.isButton)
    }

    private func openMenu(_ v: Bool) {
        Haptics.select()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { maxMenu = v }
    }

    private func seg<C: View>(_ sel: Bool, tap: @escaping () -> Void, @ViewBuilder _ label: () -> C) -> some View {
        label()
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(sel ? Color.white.opacity(0.22) : Color.clear))
            .foregroundStyle(sel ? Color.white : DS.C.text2)
            .contentShape(Rectangle())
            .onTapGesture {
                if sel { return }
                Haptics.select()
                withAnimation(.easeOut(duration: 0.2)) { tap() }
            }
            .accessibilityAddTraits(sel ? [.isButton, .isSelected] : .isButton)
    }

    /** desktop .enh-ultra__menu: just "Max" and a switch; switching on also selects Ultra and turns Enhance on */
    private var maxCard: some View {
        HStack(spacing: 12) {
            Text("Max").font(.system(size: 13, weight: .bold))
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { store.settings.ultraMax }, set: { v in
                Haptics.select()
                store.settings.ultraMax = v
                if v { store.settings.enhMode = "ultra"; store.settings.enhance = true }
            }))
            .labelsHidden().tint(store.accentInk)
            .accessibilityLabel("Ultra Max")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 150)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 20 / 255, green: 20 / 255, blue: 26 / 255).opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 15, y: 12)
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

/** state of the dot equalizer (desktop DotEq in EnhanceEq.tsx): meters, the reveal thresholds and the slow fills */
final class EnhDotState {
    /** reopening the panel shortly after (same song): carry on where it was instead of building up again */
    static var memo = (rv: 0.0, rs: 0.0, at: -1e9, song: "")
    var cols = 0, rows = 0
    var lvl: [Double] = [], diff: [Double] = [], peak: [Double] = [], hold: [Double] = []
    var thr: [Double] = [], fthr: [Double] = []
    var rv: Double, rs: Double
    var gain = 0.6, tail = 0.0, clock = 0.0
    var last = 0.0
    // the halo sprite and the 13-step palette (accent → lighter), rebuilt when the colour changes
    var rgb: (Double, Double, Double) = (-1, -1, -1)
    var halo: Image?
    var palette: [Color] = []

    init() {
        let now = CACurrentMediaTime()
        let fresh = now - EnhDotState.memo.at > 240
        rv = fresh ? 0 : EnhDotState.memo.rv
        rs = fresh ? 0 : EnhDotState.memo.rs
    }

    /** dot pitch ~8 pt: the matrix fills the canvas, whatever its size; every dot its own moment, a soft front from the centre */
    func size(_ w: Double, _ h: Double) {
        let nc = max(12, min(40, Int((w / 8).rounded()))), nr = max(6, min(14, Int((h / 8).rounded())))
        if nc == cols && nr == rows { return }
        cols = nc; rows = nr
        lvl = [Double](repeating: 0, count: nc); diff = lvl; peak = lvl; hold = lvl
        thr = (0..<(nc * nr)).map { n in
            let x = (Double(n / nr) + 0.5) / Double(nc) - 0.5
            let y = (Double(n % nr) + 0.5) / Double(nr) - 0.5
            let r = Double.random(in: 0..<1)
            let t: Double = r * r * 0.49 + (x * x + y * 0.65 * y * 0.65).squareRoot() * 0.68
            return t
        }
        fthr = thr.map { 0.42 * $0 + 0.5 * Double.random(in: 0..<1) }
    }

    func tint(_ c: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        let k = (Double(max(0, min(1, r))) * 255, Double(max(0, min(1, g))) * 255, Double(max(0, min(1, b))) * 255)
        if halo != nil && abs(k.0 - rgb.0) < 0.5 && abs(k.1 - rgb.1) < 0.5 && abs(k.2 - rgb.2) < 0.5 { return }
        rgb = k
        palette = (0...12).map { i in
            let f = Double(i) / 32
            return Color(red: (k.0 + (255 - k.0) * f) / 255, green: (k.1 + (255 - k.1) * f) / 255, blue: (k.2 + (255 - k.2) * f) / 255)
        }
        let base = UIColor(red: k.0 / 255, green: k.1 / 255, blue: k.2 / 255, alpha: 1)
        let img = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).image { ctx in
            let cols = [base.cgColor, base.withAlphaComponent(0.28).cgColor, base.withAlphaComponent(0).cgColor] as CFArray
            let locs: [CGFloat] = [0, 0.46, 1]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols, locations: locs) {
                ctx.cgContext.drawRadialGradient(grad, startCenter: CGPoint(x: 24, y: 24), startRadius: 0,
                                                 endCenter: CGPoint(x: 24, y: 24), endRadius: 24, options: [])
            }
        }
        halo = Image(uiImage: img)
    }

    private static func norm(_ db: Double) -> Double { max(0, min(1, (db + 95) / 70)) } // −95 dB empty, −25 dB full

    /** one frame of the desktop's loop (without drawing); playing = the deck renders sound right now */
    func step(now: Double, spec: (pre: [Double], post: [Double])?, playing: Bool, lock: Int, stab: Int, song: String, still: Bool) {
        let dt = last == 0 ? 0.016 : max(0, min(0.05, now - last))
        last = now
        if playing { tail = 1.4 } else { tail = max(0, tail - dt) }
        let idle = tail == 0
        if playing { clock += dt }
        // new song: build up again from nothing (the carry-over is only for reopening on the same song)
        if song != EnhDotState.memo.song { EnhDotState.memo.song = song; rv = 0; rs = 0 }
        rv += (max(0, min(1, Double(lock) / 100)) - rv) * min(1, dt * 1.2)
        rs += (max(0, min(1, Double(stab) / 100)) - rs) * min(1, dt * 0.7) // the picture grows with the trust
        EnhDotState.memo.rv = rv; EnhDotState.memo.rs = rs; EnhDotState.memo.at = now
        var top = 0.0
        for k in 0..<cols {
            var pre = 0.0, post = 0.0
            if playing, let s = spec, !s.post.isEmpty, s.pre.count == s.post.count {
                // spread the 56 bins over the columns
                let L = s.post.count
                let i0 = Int(floor(Double(k) / Double(cols) * Double(L)))
                let i1 = max(i0 + 1, Int(floor(Double(k + 1) / Double(cols) * Double(L))))
                var a = -120.0, b = -120.0
                for i in i0..<min(i1, L) { a = max(a, s.pre[i]); b = max(b, s.post[i]) }
                pre = EnhDotState.norm(a); post = EnhDotState.norm(b)
            }
            if post > top { top = post }
            let v: Double = 0.86 * (1 - exp(-1.9 * post / gain)) / (1 - exp(-1.9))
            if still || idle { lvl[k] = v } else {
                let rate = v > lvl[k] ? min(1, dt * 20) : min(1, dt * 5)
                lvl[k] += (v - lvl[k]) * rate
            }
            diff[k] += ((post - pre) * 70 - diff[k]) * min(1, dt * 4) // dB the chain adds (+) or takes (−)
            if still || idle || lvl[k] >= peak[k] { peak[k] = lvl[k]; hold[k] = 0.6 } else {
                hold[k] -= dt
                if hold[k] <= 0 { peak[k] = max(0, peak[k] - dt * 0.5) }
            }
        }
        gain += (max(0.45, top) - gain) * min(1, dt * (top > gain ? 3 : 0.25)) // auto gain: uses the full height
    }
}

/** dot-matrix equalizer of the treated sound (desktop DotEq): while the engine gets its grip the dots switch on one by
 *  one with a short flash; the higher the stability, the more dots show what the engine does (lit to the band's level,
 *  accent glow where Enhance boosts, pale where it cuts). Once built up a soft wave keeps running through the resting
 *  dots and single dots ignite again now and then – only while music plays. */
struct EnhDotEq: View {
    var ultra: Bool
    var lock: Int
    var stab: Int
    var color: Color
    var song: String
    @State private var st = EnhDotState()
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
            let now = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let live = EnhanceLive.shared
                let playing = CACurrentMediaTime() - live.specAt < 0.25 && live.specEnergy
                st.size(size.width, size.height)
                st.tint(color)
                st.step(now: CACurrentMediaTime(), spec: live.spec, playing: playing, lock: lock, stab: stab, song: song, still: still)
                draw(&ctx, size)
                _ = now
            }
        }
        .accessibilityHidden(true)
    }

    private func dot(_ ctx: inout GraphicsContext, _ halo: GraphicsContext.ResolvedImage?, _ x: Double, _ y: Double, _ r: Double,
                     _ a: Double, _ light: Double, _ glow: Double) {
        if glow > 0.015, let halo {
            let d = r * 3.8
            ctx.opacity = min(0.38, glow * 0.24)
            ctx.draw(halo, in: CGRect(x: x - d, y: y - d, width: 2 * d, height: 2 * d))
        }
        ctx.opacity = min(1, max(0, a))
        let i = Int((min(1, max(0, light)) * 12).rounded())
        let c = i < st.palette.count ? st.palette[i] : color
        ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(c))
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let C = st.cols, R = st.rows
        if C == 0 || R == 0 { return }
        let w = size.width, h = size.height
        let cw = w / Double(C), rh = h / Double(R)
        let rad = max(1.2, min(cw, rh) * 0.3)
        let amb: Double = still ? 0 : min(1, st.tail * 3) * st.rv * st.rs
        let tl3 = min(1, st.tail * 3)
        // the glow sprite, resolved once per frame (the desktop's drawImage of its halo canvas; never a blur per dot)
        let halo: GraphicsContext.ResolvedImage? = st.halo.map { ctx.resolve($0) }
        for k in 0..<C {
            let x = (Double(k) + 0.5) * cw
            let on = st.lvl[k] * Double(R)
            let boost = max(0, min(1, st.diff[k] / (ultra ? 4 : 6)))
            let cut = max(0, min(1, -st.diff[k] / 6))
            let pj = min(R - 1, Int(floor(st.peak[k] * Double(R))))
            let onTop = Int(ceil(on)) - 1
            for j in 0..<R {
                let n = k * R + j
                let y = h - (Double(j) + 0.5) * rh
                let vis: Double = still ? 1 : max(0, min(1, (st.rv - st.thr[n]) * 10))
                let flash: Double = still ? 0 : sin(vis * Double.pi)
                let show: Double = still ? 1 : max(0, min(1, (st.rs - st.fthr[n]) * 8))
                let lit: Double = max(0, min(1, on - Double(j))) * show
                let head: Double = j == onTop ? lit : 0
                let tip: Double = j == pj && pj >= onTop + 1 && st.peak[k] > 0.04 ? show * tl3 : 0
                let rest: Double = amb * (1 - lit)
                let wave: Double = max(0, sin(Double(k) * 0.57 - Double(j) * 0.35 + st.clock * 1.5))
                let crest: Double = rest * pow(wave, 6)
                let re: Double = (st.clock * 0.07 + st.thr[n] * 3).truncatingRemainder(dividingBy: 1)
                let blip: Double = rest * max(0, sin(min(1, max(0, (re - 0.48) * 25)) * Double.pi))
                let spark: Double = max(flash * tl3, 0.7 * blip) + 0.3 * crest
                let hi = Double(j) / Double(R - 1)
                let base: Double = 0.095 + vis * (0.16 - 0.105 * show)
                let strength: Double = lit * (0.46 + 0.22 * hi + 0.18 * head) * (1 - 0.38 * cut)
                let r: Double = rad * (0.52 + 0.22 * vis + 0.24 * lit + 0.28 * spark)
                let sway: Double = sin(Double(k) * 0.57 + st.clock * 1.5)
                let drift: Double = still ? 0 : ((1 - vis) * vis + 0.14 * rest) * rh * sway
                let alpha: Double = base + strength + 0.42 * tip + 0.56 * spark
                let light: Double = 0.35 * lit + 0.55 * head + 0.46 * tip + 0.65 * spark
                let glow: Double = lit * (0.62 + boost * 0.45) + 0.38 * head + 0.42 * tip + spark
                dot(&ctx, halo, x, y + drift, r, alpha, light, glow)
            }
        }
        ctx.opacity = 1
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
