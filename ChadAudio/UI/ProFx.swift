import SwiftUI

// Pro controls of the player (port of the desktop Pro's ModeButton, 8D button and AI-transition button)
// and the AI transition's liquid-glass animation (port of the desktop MixFx).

// MARK: - mode colours + icons

extension PlayMode {
    var title: String {
        switch self {
        case .normal: return "Normal"
        case .slowed: return "Slowed"
        case .speed: return "Nightcore"
        }
    }
    var longTitle: String {
        switch self {
        case .normal: return "Normal"
        case .slowed: return "Slowed + Reverb"
        case .speed: return "Nightcore"
        }
    }
    /** desktop .mode-btn--slowed / --speed */
    var tint: [Double]? {
        switch self {
        case .normal: return nil
        case .slowed: return [140, 160, 255]
        case .speed: return [255, 110, 210]
        }
    }
    var next: PlayMode {
        switch self {
        case .normal: return .slowed
        case .slowed: return .speed
        case .speed: return .normal
        }
    }
}

/** the desktop's mode icons on a 24 grid: a wave with its echo (Slowed), a double chevron with a plus
    (Nightcore), five bars (Normal) */
struct ModeGlyph: View {
    var mode: PlayMode
    var size: CGFloat = 16

    var body: some View {
        Canvas { ctx, sz in
            let s = sz.width / 24
            func P(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            let style = StrokeStyle(lineWidth: 2 * s, lineCap: .round, lineJoin: .round)
            switch mode {
            case .slowed:
                func wave(_ dy: Double) -> Path {
                    var p = Path()
                    p.move(to: P(2, 12 + dy))
                    p.addCurve(to: P(12, 12 + dy), control1: P(5, 5 + dy), control2: P(9, 5 + dy))
                    p.addCurve(to: P(22, 12 + dy), control1: P(15, 19 + dy), control2: P(19, 19 + dy))
                    return p
                }
                ctx.stroke(wave(-2), with: .foreground, style: style)
                ctx.stroke(wave(4), with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1.5 * s, lineCap: .round))
            case .speed:
                var p = Path()
                p.move(to: P(4, 6)); p.addLine(to: P(10, 12)); p.addLine(to: P(4, 18))
                p.move(to: P(11, 6)); p.addLine(to: P(17, 12)); p.addLine(to: P(11, 18))
                ctx.stroke(p, with: .foreground, style: style)
                var plus = Path()
                plus.move(to: P(20.5, 3)); plus.addLine(to: P(20.5, 8))
                plus.move(to: P(18, 5.5)); plus.addLine(to: P(23, 5.5))
                ctx.stroke(plus, with: .foreground, style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
            case .normal:
                let hs: [Double] = [6, 12, 16, 10, 7]
                var p = Path()
                for (i, h) in hs.enumerated() {
                    let x = 4 + Double(i) * 4
                    p.move(to: P(x, 12 - h / 2)); p.addLine(to: P(x, 12 + h / 2))
                }
                ctx.stroke(p, with: .foreground, style: style)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - burst (sweep + ring + 8 sparks) – plays once per trigger

private struct BurstCanvas: View {
    var e: Double
    var color: Color
    var radius: CGFloat
    var sparks = true

    var body: some View {
        Canvas { ctx, size in
            guard e > 0.001 && e < 0.999 else { return }
            // the canvas reaches 40 pt past the button on every side (room for the ring and sparks)
            ctx.translateBy(x: 40, y: 40)
            let w = size.width - 80, h = size.height - 80
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
            ctx.blendMode = .plusLighter
            // light sweep through the glass
            var c = ctx
            c.clip(to: shape)
            let sx = -w * 0.5 + e * w * 2
            c.fill(Path(CGRect(x: sx - w * 0.35, y: 0, width: w * 0.7, height: h)),
                   with: .linearGradient(Gradient(colors: [.clear, .white.opacity(0.45 * (1 - e)), .clear]),
                                         startPoint: CGPoint(x: sx - w * 0.35, y: 0), endPoint: CGPoint(x: sx + w * 0.35, y: 0)))
            // a ring that grows and fades
            let k = 1 + 0.6 * e
            let rr = rect.insetBy(dx: -w * (k - 1) / 2, dy: -h * (k - 1) / 2)
            ctx.stroke(RoundedRectangle(cornerRadius: radius * k, style: .continuous).path(in: rr),
                       with: .color(color.opacity(0.9 * (1 - e))), lineWidth: 1.5 + 2 * (1 - e))
            // eight sparks fly out
            guard sparks else { return }
            let cx = w / 2, cy = h / 2
            for i in 0..<8 {
                let a = Double(i) / 8 * 2 * .pi + 0.3
                let d0 = max(w, h) * 0.35, d1 = max(w, h) * (0.35 + 0.45 * e)
                let p0 = CGPoint(x: cx + cos(a) * d0 * 0.9, y: cy + sin(a) * d0 * 0.45)
                let p1 = CGPoint(x: cx + cos(a) * d1, y: cy + sin(a) * d1 * 0.5)
                var p = Path(); p.move(to: p0); p.addLine(to: p1)
                ctx.stroke(p, with: .linearGradient(Gradient(colors: [.clear, color.opacity(1 - e)]), startPoint: p0, endPoint: p1),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: p1.x - 1.5, y: p1.y - 1.5, width: 3, height: 3)), with: .color(.white.opacity(1 - e)))
            }
        }
        .allowsHitTesting(false)
    }
}

private extension View {
    /** one burst every time `trigger` changes */
    func burst<T: Equatable>(_ trigger: T, color: Color, radius: CGFloat, sparks: Bool = true, duration: Double = 0.75) -> some View {
        overlay {
            if !Self.liquidGlass {
            Color.clear
                .keyframeAnimator(initialValue: 1.0, trigger: trigger) { _, e in
                    BurstCanvas(e: e, color: color, radius: radius, sparks: sparks).padding(-40)
                } keyframes: { _ in
                    LinearKeyframe(0.0, duration: 0.001)
                    CubicKeyframe(1.0, duration: duration)
                }
            }
        }
    }
}

// MARK: - the row under the transport: [mode] [8D] [distortion] [AI transition]
// All four share one height and one gap, the mode capsule has a fixed width (its content is centred in it),
// so the row sits exactly centred under the play button and doesn't shift when the mode changes.

enum FxMetrics {
    static let height: CGFloat = 38
    static let gap: CGFloat = 8
    static let modeWidth: CGFloat = 122
}

struct FxRow: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
        }
        .frame(height: FxMetrics.height)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

extension FxRow {
    private func row(compact: Bool) -> some View {
        HStack(spacing: FxMetrics.gap) {
            ModeButton()
            EightDButton()
            DistortionButton()
            EnhanceButton()
            AiMixButton(compact: compact)
        }
        .fixedSize()
    }
}

/** AI Enhance on / off with one tap (the desktop engine, see Enhance.swift); same glass circle as 8D */
struct EnhanceButton: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let on = store.settings.enhance
        let ac = store.colorful ? store.accentColor : Color.clear
        Button {
            Haptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { store.settings.enhance.toggle() }
        } label: {
            VStack(spacing: -1) {
                Text("AI").font(.system(size: 12, weight: .heavy))
                if on {
                    Text(store.settings.enhMode == "realtime" ? "LITE" : "ULTRA")
                        .font(.system(size: 6.5, weight: .black)).tracking(0.3).opacity(0.85)
                        .transition(.opacity)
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
            .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("AI Enhance")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** is the current song a saved file (check), still downloading (ring) or streaming? */
struct SongFileStatus: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var dl = Downloads.shared

    var body: some View {
        Group {
            if let id = store.current?.id {
                if store.isLocal {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(store.accentInk)
                        .accessibilityLabel(L("Datei"))
                } else if let p = dl.progress[id] {
                    ProgressRing(value: p).frame(width: 15, height: 15)
                        .accessibilityLabel(L("Lädt"))
                } else {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(DS.C.text3)
                        .accessibilityLabel("Stream")
                }
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .frame(width: 18, height: 18)
        .transition(.scale.combined(with: .opacity))
        .animation(DS.A.spring, value: store.isLocal)
    }
}

/** desktop Pro .mode-btn: one capsule with the current mode – tap cycles, the chevron opens all modes + tempo */
struct ModeButton: View {
    @EnvironmentObject var store: AppStore
    @State private var open = false
    @State private var spin = 0.0

    var body: some View {
        let m = store.settings.mode
        let mc = m.tint.map { Color(rgb: $0) } ?? store.accentInk
        // what you see (icon, name, chevron) is one group centred in the capsule; the taps lie on top:
        // the right part opens all modes, the rest cycles to the next mode
        HStack(spacing: 6) {
            ModeGlyph(mode: m, size: 17)
                .rotationEffect(.degrees(spin))
                .foregroundStyle(m == .normal ? DS.C.text : Color.white)
            Text(m.title)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(m == .normal ? DS.C.text2 : Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .id(m)
                .transition(.asymmetric(insertion: .offset(y: 10).combined(with: .opacity),
                                        removal: .offset(y: -10).combined(with: .opacity)))
            Image(systemName: "chevron.down")
                .font(.system(size: 9.5, weight: .heavy))
                .foregroundStyle(m == .normal ? DS.C.text3 : Color.white.opacity(0.8))
                .rotationEffect(.degrees(open ? 180 : 0))
        }
        .frame(width: FxMetrics.modeWidth, height: FxMetrics.height)
        .clipped()
        .overlay {
            HStack(spacing: 0) {
                Button {
                    Haptics.select()
                    spin = -120
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) {
                        store.setMode(m.next)
                        spin = 0
                    }
                } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(PlainPress())
                .accessibilityLabel(L("Modus: {m}", ["m": m.longTitle]))
                Button { Haptics.select(); open = true } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(PlainPress())
                    .frame(width: 36)
                    .accessibilityLabel(L("Alle Modi"))
            }
        }
        .glassButton(Capsule(), tint: m == .normal ? nil : mc.opacity(0.55)) {
            ZStack {
                Capsule().fill(Color.black.opacity(0.25))
                if m != .normal {
                    Capsule().fill(LinearGradient(colors: [mc.opacity(0.58), mc.opacity(0.26)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: mc.opacity(0.6), radius: 12)
                        .transition(.opacity)
                }
                Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(m == .normal ? 0.2 : 0.45), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
        }
        .burst(m, color: mc, radius: 18)
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: m)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ModePicker()
                .environmentObject(store)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/** the popover: mode rows (icon tile, name, active dot) + tempo / reverb for the current mode */
struct ModePicker: View {
    @EnvironmentObject var store: AppStore
    @Namespace private var ns

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(PlayMode.allCases) { m in
                let on = store.settings.mode == m
                let mc = m.tint.map { Color(rgb: $0) } ?? Color.white
                Button {
                    Haptics.select()
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { store.setMode(m) }
                } label: {
                    HStack(spacing: 11) {
                        ModeGlyph(mode: m, size: 18)
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(LinearGradient(colors: [mc.opacity(on ? 0.6 : 0.22), mc.opacity(on ? 0.3 : 0.08)], startPoint: .top, endPoint: .bottom)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.longTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(DS.C.text)
                            Text(sub(m)).font(.system(size: 11.5)).foregroundStyle(DS.C.text3)
                        }
                        Spacer(minLength: 8)
                        ZStack {
                            if on {
                                Circle().fill(mc).frame(width: 8, height: 8)
                                    .shadow(color: mc, radius: 5)
                                    .matchedGeometryEffect(id: "dot", in: ns)
                            }
                        }
                        .frame(width: 10)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background { if on { RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.07)) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainPress())
            }
            if store.settings.mode != .normal {
                Divider().overlay(Color.white.opacity(0.1)).padding(.vertical, 4)
                tempo
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(10)
        .frame(width: 290)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: store.settings.mode)
    }

    private func sub(_ m: PlayMode) -> String {
        switch m {
        case .normal: return L("Original")
        case .slowed: return String(format: "%.2f×", store.settings.slowedRate) + " · " + L("Hall {n} %", ["n": Int((store.settings.reverb * 100).rounded())])
        case .speed: return String(format: "%.2f×", store.settings.speedRate)
        }
    }

    @ViewBuilder private var tempo: some View {
        let slowed = store.settings.mode == .slowed
        let range = RATE_RANGE[store.settings.mode] ?? 0.75...1.4
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Tempo")).font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.C.text2)
                Spacer()
                Text(String(format: "%.2f×", slowed ? store.settings.slowedRate : store.settings.speedRate))
                    .font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(DS.C.text)
                    .contentTransition(.numericText())
            }
            Slider(value: Binding(get: { slowed ? store.settings.slowedRate : store.settings.speedRate },
                                  set: { v in
                                      let r = (v * 100).rounded() / 100
                                      if slowed { store.settings.slowedRate = r } else { store.settings.speedRate = r }
                                  }), in: range)
                .tint((store.settings.mode.tint.map { Color(rgb: $0) }) ?? .white)
            if slowed {
                HStack {
                    Text(L("Hall")).font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.C.text2)
                    Spacer()
                    Text("\(Int((store.settings.reverb * 100).rounded())) %")
                        .font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(DS.C.text)
                        .contentTransition(.numericText())
                }
                Slider(value: Binding(get: { store.settings.reverb }, set: { store.settings.reverb = ($0 * 100).rounded() / 100 }), in: 0...0.6)
                    .tint(Color(rgb: [140, 160, 255]))
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 4)
    }
}

/** desktop .fx8d-btn: a circle with a dashed orbit and a dot that circles while 8D is on */
struct EightDButton: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let on = store.settings.eightD
        let ac = store.colorful ? store.accentColor : Color.clear
        Button {
            Haptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { store.settings.eightD.toggle() }
        } label: {
            ZStack {
                if on {
                    Circle().strokeBorder(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .padding(4)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                    TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
                        let a = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8) / 8 * 2 * .pi
                        Circle().fill(Color.white).frame(width: 5, height: 5)
                            .shadow(color: .white, radius: 3)
                            .offset(x: cos(a) * 14.5, y: sin(a) * 14.5)
                    }
                    .transition(.opacity)
                }
                Text("8D").font(.system(size: 11.5, weight: .heavy)).foregroundStyle(on ? Color.white : DS.C.text2)
            }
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
            .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("8D Audio")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** BP (the distortion, one fixed strength, see TikDistortion.swift): the button only switches it on and off.
    Switching on slams the letters into the button: they come in huge, tear apart into red and cyan, shake
    and throw off two shock waves. While on they keep kicking a little, like a speaker at its limit. */
struct DistortionButton: View {
    @EnvironmentObject var store: AppStore
    @State private var slams = 0

    private struct Slam {
        var scale = 1.0
        var split = 0.0
        var shake = 0.0
        var flash = 0.0
        var wave = 1.0
    }

    var body: some View {
        let on = store.settings.distortion
        let ac = store.colorful ? store.accentColor : Color.clear
        let hot = Color(rgb: [255, 96, 72])
        Button {
            Haptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { store.settings.distortion.toggle() }
        } label: {
            KeyframeAnimator(initialValue: Slam(), trigger: slams) { v in
                ZStack {
                    // two shock waves, one behind the other
                    wave(v.wave, hot, 1)
                    wave(v.wave * 1.35 - 0.35, .white, 0.7)
                    Circle().fill(hot).blur(radius: 5).opacity(v.flash * 0.85)
                    if on {
                        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
                            let t = tl.date.timeIntervalSinceReferenceDate
                            let kick = exp(-t.truncatingRemainder(dividingBy: 0.9) / 0.9 * 7)
                            letters(split: v.split + 0.9 * kick, hot: hot)
                                .scaleEffect(1 + 0.08 * kick)
                                .shadow(color: hot.opacity(0.35 + 0.55 * kick), radius: 3 + 4 * kick)
                        }
                        .transition(.opacity)
                    } else {
                        Text("BP").font(.system(size: 12.5, weight: .black)).foregroundStyle(DS.C.text2)
                            .transition(.opacity)
                    }
                }
                .frame(width: FxMetrics.height, height: FxMetrics.height)
                .scaleEffect(v.scale)
                .offset(x: v.shake)
                .rotationEffect(.degrees(v.shake * 2.5))
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    LinearKeyframe(2.7, duration: 0.01)
                    CubicKeyframe(0.72, duration: 0.17)
                    SpringKeyframe(1.0, duration: 0.6, spring: .bouncy)
                }
                KeyframeTrack(\.split) {
                    LinearKeyframe(9.0, duration: 0.01)
                    CubicKeyframe(1.0, duration: 0.17)
                    LinearKeyframe(5.0, duration: 0.05)
                    CubicKeyframe(0.0, duration: 0.5)
                }
                KeyframeTrack(\.shake) {
                    LinearKeyframe(0.0, duration: 0.17)
                    LinearKeyframe(-4.0, duration: 0.04)
                    LinearKeyframe(3.5, duration: 0.05)
                    LinearKeyframe(-2.5, duration: 0.05)
                    LinearKeyframe(1.6, duration: 0.05)
                    LinearKeyframe(-0.8, duration: 0.05)
                    LinearKeyframe(0.0, duration: 0.06)
                }
                KeyframeTrack(\.flash) {
                    LinearKeyframe(0.0, duration: 0.15)
                    LinearKeyframe(1.0, duration: 0.03)
                    CubicKeyframe(0.0, duration: 0.5)
                }
                KeyframeTrack(\.wave) {
                    LinearKeyframe(0.0, duration: 0.01)
                    LinearKeyframe(0.0, duration: 0.16)
                    CubicKeyframe(1.0, duration: 0.6)
                }
            }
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
            .burst(on, color: hot, radius: 20, sparks: true, duration: 0.75)
            .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .onChange(of: on) { _, now in
            guard now else { return }
            slams += 1
            // the hit you feel lands together with the letters
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { Haptics.like() }
        }
        .accessibilityLabel("BP")
        .accessibilityValue(on ? L("An") : L("Aus"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func wave(_ x: Double, _ color: Color, _ strength: Double) -> some View {
        let k = max(0, min(1, x))
        return Circle().stroke(color, lineWidth: 0.4 + 2.6 * (1 - k))
            .scaleEffect(0.5 + 1.5 * k)
            .opacity(k <= 0 ? 0 : (1 - k) * strength)
    }

    private func letters(split: Double, hot: Color) -> some View {
        let t = Text("BP").font(.system(size: 13, weight: .black))
        return ZStack {
            t.foregroundStyle(Color(rgb: [255, 50, 70])).offset(x: -split, y: split * 0.2)
            t.foregroundStyle(Color(rgb: [60, 225, 255])).offset(x: split, y: -split * 0.2)
            t.foregroundStyle(Color.white)
        }
    }
}

/** desktop .beatmix-btn: AI transition on / off; while a transition runs the sparkles pulse on the beat */
struct AiMixButton: View {
    @EnvironmentObject var store: AppStore
    /** narrow phones: only the star */
    var compact = false

    var body: some View {
        let on = store.settings.aiTransition
        let ac = store.colorful ? store.accentColor : Color.clear
        let mixing = store.mixFx != nil
        Button {
            Haptics.select()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { store.settings.aiTransition.toggle() }
        } label: {
            HStack(spacing: 6) {
                AiMixStar(on: on, mixing: mixing && on, glow: store.accentInk)
                if !compact { Text(L("KI-Übergang")).font(.system(size: 12.5, weight: .bold)).lineLimit(1) }
            }
            .foregroundStyle(on ? Color.white : DS.C.text2)
            .padding(.horizontal, compact ? 11 : 13)
            .frame(height: FxMetrics.height)
            .glassButton(Capsule(), tint: on ? ac.opacity(mixing ? 0.7 : 0.55) : nil) {
                ZStack {
                    Capsule().fill(Color.black.opacity(0.25))
                    if on {
                        Capsule().fill(LinearGradient(colors: [ac.opacity(0.55), ac.opacity(0.25)], startPoint: .top, endPoint: .bottom))
                            .shadow(color: ac.opacity(mixing ? 0.85 : 0.45), radius: mixing ? 16 : 11)
                            .transition(.opacity)
                    }
                    Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(on ? 0.45 : 0.2), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
            }
            .overlay { if mixing { MixFxOverlay(radius: 18, variant: .chip).transition(.opacity) } }
            .burst(on, color: store.accentInk, radius: 18)
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(L("KI-Übergang"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.easeInOut(duration: 0.5), value: mixing)
    }
}

/** the button's star: still while nothing happens; while a transition is mixing it spins and twinkles */
private struct AiMixStar: View {
    let on: Bool, mixing: Bool, glow: Color
    var body: some View {
        if mixing {
            TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                let tw = 0.5 + 0.5 * sin(t * 2 * .pi / 0.65)
                star.rotationEffect(.degrees((t / 1.3).truncatingRemainder(dividingBy: 1) * 360))
                    .scaleEffect(1.05 + 0.12 * tw)
                    .shadow(color: glow.opacity(0.5 + 0.45 * tw), radius: 2 + 5 * tw)
            }
        } else {
            star.rotationEffect(.degrees(on ? 18 : 0)).scaleEffect(on ? 1.1 : 1)
        }
    }
    private var star: some View { Image(systemName: "sparkles").font(.system(size: 13, weight: .bold)) }
}

// MARK: - AI transition animation (desktop MixFx): a light rim racing around the edge, a frosted wave
// gliding across over the mix, beat ripples from the cover and a sheet of light at the bass swap

struct MixFxOverlay: View {
    enum Variant { case bar, full, chip, card }
    @EnvironmentObject var store: AppStore
    var radius: CGFloat
    var variant: Variant
    /** where the beat ripples start (the cover), relative to the frame */
    var rippleAt: UnitPoint = .center
    var rippleBase: CGFloat = 26

    var body: some View {
        if let fx = store.mixFx {
            let ac = store.accentInk
            let ac2 = store.colorful ? store.accent2Color : store.accentInk
            TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
                let now = tl.date
                Canvas(rendersAsynchronously: true) { ctx, size in
                    draw(&ctx, size: size, fx: fx, now: now, ac: ac, ac2: ac2)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, fx: MixFxState, now: Date, ac: Color, ac2: Color) {
        let w = size.width, h = size.height
        let el = now.timeIntervalSince(fx.start)
        let t = now.timeIntervalSinceReferenceDate
        let fade = min(1, max(0, el / 0.6))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let lw: CGFloat = variant == .full ? 2.2 : 1.5
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect.insetBy(dx: lw / 2, dy: lw / 2))
        let beat = 60 / max(60, min(200, fx.bpm))
        ctx.opacity = fade
        ctx.blendMode = .plusLighter

        // the wave: a frosted band with a softly glowing, undulating front edge, once across over the mix
        if variant != .chip {
            let k = min(1, el / fx.len)
            let e = k < 0.5 ? 2 * k * k : 1 - pow(-2 * k + 2, 2) / 2
            let bw = w * (variant == .full ? 0.3 : 0.34)
            let x0 = -w * 0.36 + e * w * 1.4
            var c = ctx
            c.clip(to: RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect))
            c.fill(Path(CGRect(x: x0, y: 0, width: bw, height: h)),
                   with: .linearGradient(Gradient(stops: [.init(color: .clear, location: 0), .init(color: ac.opacity(0.07), location: 0.62),
                                                          .init(color: .white.opacity(0.14), location: 0.9), .init(color: .clear, location: 1)]),
                                         startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x0 + bw, y: 0)))
            var edge = Path()
            let steps = 24
            for i in 0...steps {
                let y = h * Double(i) / Double(steps)
                let x = x0 + bw * 0.9 + (variant == .full ? 5 : 4) * sin(Double(i) / Double(steps) * 2 * .pi * 1.3 + t * 2)
                if i == 0 { edge.move(to: CGPoint(x: x, y: y)) } else { edge.addLine(to: CGPoint(x: x, y: y)) }
            }
            if variant == .full {
                c.stroke(edge, with: .color(ac.opacity(0.14)), lineWidth: 6)
                c.stroke(edge, with: .color(.white.opacity(0.55)), lineWidth: 1.2)
            } else {
                c.stroke(edge, with: .color(ac.opacity(0.3)), lineWidth: 7)
                c.stroke(edge, with: .color(.white.opacity(0.85)), lineWidth: 1.5)
            }
        }

        // beat ripples from the cover, in the song's tempo
        if variant == .bar {
            let period = beat * 2
            let cx = w * rippleAt.x, cy = h * rippleAt.y
            for i in 0..<3 {
                var p = (el + Double(i) * period / 3) / period
                p -= floor(p)
                let r = rippleBase * (0.75 + (variant == .full ? 1.1 : 2.4) * (1 - pow(1 - p, 3)))
                let o = 0.75 * (1 - p)
                let path = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                ctx.stroke(path, with: .color(ac.opacity(o * 0.45)), lineWidth: variant == .full ? 9 : 5)
                ctx.stroke(path, with: .color(.white.opacity(o * 0.6)), lineWidth: 1.3)
            }
        }

        // the bass swap: a quick sheet of light through the glass
        if let s = fx.swapAt {
            let d = now.timeIntervalSince(s)
            if d >= 0 && d < 1.1 {
                let o = d < 0.2 ? d / 0.2 * 0.9 : 0.9 * (1 - (d - 0.2) / 0.9)
                let sx = 0.6 + 0.55 * min(1, d / 1.1)
                var c = ctx
                c.clip(to: RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect))
                c.translateBy(x: w / 2, y: h / 2)
                c.scaleBy(x: sx, y: 1)
                let R = max(w, h) * 0.75
                c.fill(Path(ellipseIn: CGRect(x: -R, y: -R, width: R * 2, height: R * 2)),
                       with: .radialGradient(Gradient(colors: [.white.opacity(0.3 * o), ac.opacity(0.2 * o), .clear]),
                                             center: .zero, startRadius: 0, endRadius: R))
            }
        }

        // a light rim racing around the edge
        let a = Angle.degrees((t / (variant == .full ? 4.2 : 2.6)).truncatingRemainder(dividingBy: 1) * 360)
        let rim = Gradient(stops: [
            .init(color: .clear, location: 0), .init(color: ac.opacity(0), location: 0.11), .init(color: ac.opacity(0.95), location: 0.26),
            .init(color: .white, location: 0.305), .init(color: ac2.opacity(0.9), location: 0.36), .init(color: .clear, location: 0.53),
            .init(color: .clear, location: 0.61), .init(color: ac2.opacity(0.7), location: 0.79), .init(color: .white, location: 0.833),
            .init(color: ac.opacity(0.6), location: 0.875), .init(color: .clear, location: 1),
        ])
        let center = CGPoint(x: w / 2, y: h / 2)
        if variant == .full {
            // a wide, faint halo and a crisp line – reads as light running along the glass
            var halo = ctx
            halo.opacity = fade * 0.55
            halo.stroke(shape, with: .conicGradient(rim, center: center, angle: a), lineWidth: lw * 6)
            ctx.blendMode = .normal
            ctx.stroke(shape, with: .conicGradient(rim, center: center, angle: a), lineWidth: 1.6)
        } else {
            ctx.stroke(shape, with: .conicGradient(rim, center: center, angle: a), lineWidth: lw * 3.5)
            ctx.blendMode = .normal
            ctx.stroke(shape, with: .conicGradient(rim, center: center, angle: a), lineWidth: lw)
        }
    }
}

/** the cover pulses on the beat while an AI transition runs (desktop mixfx-art) */
struct MixPulse: ViewModifier {
    @EnvironmentObject var store: AppStore
    var radius: CGFloat

    func body(content: Content) -> some View {
        if let fx = store.mixFx {
            TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
                let beat = 60 / max(60, min(200, fx.bpm))
                let x = tl.date.timeIntervalSince(fx.start) / beat
                let p = x - floor(x)
                let k = p < 0.12 ? p / 0.12 : max(0, 1 - (p - 0.12) / 0.6)
                content
                    .scaleEffect(1 + 0.018 * k)
                    .brightness(0.06 * k)
            }
        } else {
            content
        }
    }
}

extension View {
    func mixPulse(_ radius: CGFloat) -> some View { modifier(MixPulse(radius: radius)) }
}
