import SwiftUI
import UIKit
import QuartzCore

// AI Enhance panel – port of the desktop's src/components/Enhance.tsx + EnhanceEq.tsx:
// long press on the AI button opens it: switch, the Lite / Ultra / Max slider, the dot equalizer of the live sound,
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

    var body: some View {
        let on = store.settings.enhance
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("AI Enhance").font(.stage(19))
                Spacer()
                Toggle("", isOn: $store.settings.enhance).labelsHidden().tint(store.accentInk)
                    .onChange(of: store.settings.enhance) { _, _ in Haptics.select() }
            }
            EnhLevel()
            if on {
                let r = live.report
                let ready = r?.ready ?? false
                EnhCompare(fill: ready ? Double(max(r?.stab ?? 0, 12)) / 100 : 0.08)
                HStack {
                    Text(ready ? L("Stabilität") : L("Hört zu …"))
                    Spacer()
                    if ready { Text("\(r?.stab ?? 0) %").monospacedDigit() }
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(DS.C.text2)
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

}

/** the dot picture as an A/B button: while the finger rests on it the untouched song plays, letting go brings Enhance back */
struct EnhCompare: View {
    @EnvironmentObject var store: AppStore
    var fill: Double
    /** falls back to false by itself when the system takes the touch away (call, control center) */
    @GestureState private var held = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(spacing: 6) {
            ZStack {
                DotCloud(fill: fill, song: store.current?.id ?? "", a: store.glowRGB.a, b: store.glowRGB.b)
                    .opacity(held ? 0.2 : 1)
                VStack(spacing: 3) {
                    Text(L("AI Enhance aus")).font(.stage(19)).foregroundStyle(.white)
                    Text(L("Du hörst das Original")).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                }
                .opacity(held ? 1 : 0)
                .scaleEffect(held ? 1 : 0.9)
            }
            .frame(height: 128)
            .frame(maxWidth: .infinity)
            .background(shape.fill(Color.white.opacity(held ? 0.16 : 0)))
            .overlay(shape.strokeBorder(Color.white.opacity(held ? 0.7 : 0), lineWidth: 1.5))
            .shadow(color: store.accentInk.opacity(held ? 0.7 : 0), radius: 14)
            .scaleEffect(held ? 0.98 : 1)
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, s, _ in s = true })
            Text(held ? L("Loslassen: AI Enhance wieder an") : L("Gedrückt halten: ohne AI Enhance hören"))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(DS.C.text3)
                .frame(maxWidth: .infinity)
        }
        .animation(.easeOut(duration: 0.15), value: held)
        .onChange(of: held) { _, v in
            EnhDSP.cmp.pointee = v ? 1 : 0
            Haptics.tap()
        }
        .onDisappear { EnhDSP.cmp.pointee = 0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Gedrückt halten: ohne AI Enhance hören"))
        .accessibilityAddTraits(.allowsDirectInteraction)
    }
}
