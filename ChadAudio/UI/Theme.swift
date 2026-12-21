import SwiftUI
import UIKit

// Look & feel of the desktop app: deep / OLED / space themes, cover-driven accent colour and
// "liquid glass" panels (translucent material + fine light stroke + top sheen).

extension Color {
    init(rgb: [Double], opacity: Double = 1) {
        let c = rgb.count >= 3 ? rgb : [138, 154, 255]
        self.init(.sRGB, red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, opacity: opacity)
    }
    init(hex: String) {
        self.init(rgb: hexToRgb(hex))
    }
    static let ink = Color.white
    static let dim = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.38)
    static let stroke = Color.white.opacity(0.13)
}

/** second accent colour: hue-shifted, like --accent-2 on the desktop */
func accent2(_ c: [Double]) -> [Double] {
    [min(255, c[2] * 0.9 + 40), min(255, c[0] * 0.6 + 30), min(255, c[1] * 0.9 + 60)]
}

/** the colour turned around the colour wheel by `deg` degrees and mixed `lighten` towards white
 *  (like --accent-3 on the desktop: hue −48°, 18 % lighter) */
func hueShift(_ c: [Double], _ deg: Double, lighten: Double = 0) -> [Double] {
    guard c.count >= 3 else { return c }
    let u = UIColor(red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1)
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    u.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    var nh = Double(h) + deg / 360
    nh -= floor(nh)
    let o = UIColor(hue: CGFloat(nh), saturation: s, brightness: b, alpha: 1)
    var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
    o.getRed(&r, green: &g, blue: &bl, alpha: &a)
    return [Double(r), Double(g), Double(bl)].map { v in (v * 255) * (1 - lighten) + 255 * lighten }
}

/** the same hue, but bright and strongly saturated – for the lights in the background */
func vivid(_ c: [Double]) -> [Double] {
    guard c.count >= 3 else { return c }
    let mx = max(c[0], c[1], c[2]), mn = min(c[0], c[1], c[2])
    guard mx - mn > 1 else { return c }
    let sat: Double = max(0.82, (mx - mn) / mx)
    let top: Double = max(242, mx)
    return c.map { v in
        let pos: Double = (v - mn) / (mx - mn)
        return top * (1 - sat + sat * pos)
    }
}

struct GlassModifier: ViewModifier {
    var radius: CGFloat = 20
    var strong = false
    /** floating panels (mini player, hero) cast a deeper shadow */
    var lifted = false
    @EnvironmentObject var store: AppStore
    @Environment(\.glassLite) private var lite

    // Desktop .glass: frosted white body (light at the top, fading down), a faint tint in the accent colours,
    // a specular highlight in the top-left corner and a refractive rim that is brightest top-left and bottom-right.
    @ViewBuilder func body(content: Content) -> some View {
        if !strong && !lifted {
            flat(content)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26, *), !lite {
                liquid(content)
            } else {
                classic(content)
            }
            #else
            classic(content)
            #endif
        }
    }

    /** panels that are part of the page: a quiet plain surface */
    private func flat(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill: Color = store.design.map { Color(rgb: $0.b, opacity: 0.1) } ?? Color.white.opacity(0.09)
        return content
            .background { ZStack { shape.fill(fill); multiTint(shape, 0.75) } }
            .clipShape(shape)
    }

    #if compiler(>=6.2)
    /** iOS 26: Apple's real Liquid Glass (refraction, light on the edges), tinted in the design / cover colour */
    @available(iOS 26, *)
    private func liquid(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let oled = store.settings.theme == .oled
        let tint: Color
        if let d = store.design {
            tint = Color(rgb: d.a, opacity: d.id == "stars" ? 0.12 : 0.22)
        } else if store.colorful {
            tint = store.accentColor.opacity(0.14)
        } else {
            tint = Color.black.opacity(oled ? 0.35 : 0.12)
        }
        return content
            // a faint dark film keeps text readable on bright covers
            .background { ZStack { shape.fill(Color.black.opacity(oled ? 0.3 : strong ? 0.16 : 0.08)); multiTint(shape, 1) }.allowsHitTesting(false) }
            // backgrounds inside the panel (a scaled blurred cover) must stay in its shape, like the old glass
            .clipShape(shape)
            .glassEffect(.regular.tint(tint), in: shape)
    }
    #endif

    @ViewBuilder private func classic(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let oled = store.settings.theme == .oled
        let design = store.design
        // Stars: clear glass, so the galaxy shines through (still frosted enough to read)
        let clear = design?.id == "stars"
        content
            .background {
                ZStack {
                    if lite {
                        // full player: the backdrop behind is already soft and dark – a tinted fill looks the
                        // same and spares a live blur per panel on every frame of the animated background
                        shape.fill(Color.black.opacity(clear ? 0.22 : 0.3))
                    } else if clear {
                        shape.fill(Material.ultraThinMaterial).opacity(strong ? 0.42 : 0.3)
                        shape.fill(Color(rgb: [10, 12, 30], opacity: strong ? 0.22 : 0.12))
                    } else if oled {
                        shape.fill(Color.black.opacity(0.35))
                        shape.fill(Material.ultraThinMaterial).opacity(0.55)
                    } else {
                        shape.fill(Material.ultraThinMaterial).opacity(0.92)
                        shape.fill(strong ? DS.Glass.tintStrong : DS.Glass.tint)
                    }
                    // frosted white body
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(lite ? 0.04 : clear ? 0.07 : oled ? 0.06 : 0.13), location: 0),
                        .init(color: .white.opacity(lite ? 0.01 : clear ? 0.025 : oled ? 0.02 : 0.06), location: 0.4),
                        .init(color: .white.opacity(lite ? 0 : clear ? 0.015 : oled ? 0.012 : 0.045), location: 1),
                    ], startPoint: .top, endPoint: .bottom))
                    if let d = design {
                        // a design colours the glass itself (like the desktop designs' panels)
                        shape.fill(LinearGradient(colors: [Color(rgb: d.a, opacity: clear ? 0.12 : 0.22), Color(rgb: d.b, opacity: clear ? 0.07 : 0.12),
                                                           Color(rgb: d.a, opacity: clear ? 0.1 : 0.18)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    } else if store.colorful {
                        // tinted in the accent colours (only when the accent follows the cover)
                        shape.fill(LinearGradient(colors: [store.accentColor.opacity(0.10), store.accent2Color.opacity(0.05), store.accentColor.opacity(0.08)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                    multiTint(shape, lite ? 0.6 : 1)
                    // specular highlight, like light catching curved glass
                    shape.fill(RadialGradient(colors: [.white.opacity(oled ? 0.06 : 0.12), .clear], center: .topLeading, startRadius: 0, endRadius: 240))
                }
            }
            .overlay(shape.strokeBorder(LinearGradient(stops: [
                .init(color: rimColor(0.55), location: 0),
                .init(color: .white.opacity(0.12), location: 0.28),
                .init(color: .white.opacity(0.04), location: 0.55),
                .init(color: rimColor2(0.12), location: 0.8),
                .init(color: rimColor2(0.32), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .clipShape(shape)
            // the shadow is cast by a plain shape behind the panel: a .shadow on the panel itself made
            // SwiftUI re-render the whole content (lists, text, covers) offscreen on every change
            .background {
                // rendered once into a texture: a live shadow was recomputed on every frame
                shape.fill(Color.black.opacity(clear ? (lifted ? 0.1 : 0.05) : (lifted ? 0.24 : 0.16)))
                    .shadow(color: .black.opacity(clear ? 0.5 : 1), radius: lifted ? 18 : 12, y: lifted ? 10 : 7)
                    .padding(40)
                    .drawingGroup()
                    .padding(-40)
                    .allowsHitTesting(false)
            }
    }

    /** Auto accent: contrasting colours in the corners of every panel (like the desktop's .glass::after) */
    @ViewBuilder private func multiTint(_ shape: RoundedRectangle, _ k: Double) -> some View {
        if store.multiColor {
            ZStack {
                shape.fill(RadialGradient(colors: [store.glowB.opacity(0.3 * k), store.glowB.opacity(0.1 * k), .clear], center: .topTrailing, startRadius: 0, endRadius: 230))
                shape.fill(RadialGradient(colors: [store.glowC.opacity(0.26 * k), store.glowC.opacity(0.08 * k), .clear], center: .bottomLeading, startRadius: 0, endRadius: 210))
                shape.fill(RadialGradient(colors: [store.glowB.opacity(0.12 * k), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 170))
            }
            .allowsHitTesting(false)
        }
    }

    /** the rim picks up the design colour (light catching tinted glass) */
    private func rimColor(_ o: Double) -> Color {
        guard let d = store.design else { return .white.opacity(o) }
        return Color(rgb: d.a.map { $0 * 0.35 + 255 * 0.65 }, opacity: o)
    }
    private func rimColor2(_ o: Double) -> Color {
        guard let d = store.design else { return .white.opacity(o) }
        return Color(rgb: d.b.map { $0 * 0.5 + 255 * 0.5 }, opacity: o)
    }
}

private struct GlassLiteKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /** glass without a live blur (screens whose backdrop is already blurred and animated) */
    var glassLite: Bool {
        get { self[GlassLiteKey.self] }
        set { self[GlassLiteKey.self] = newValue }
    }
}

/** glass button; in the full player (glassLite) a dark see-through button instead of Liquid Glass */
private struct GlassButtonModifier<S: Shape, B: View>: ViewModifier {
    let shape: S
    let tint: Color?
    let fallback: B
    @Environment(\.glassLite) private var lite
    func body(content: Content) -> some View {
        content.glassButtonRaw(shape, tint: tint, lite: lite, fallback: fallback)
    }
}

/** is a list scrolling right now? (only the background animations observe it) */
final class ScrollActivity: ObservableObject {
    static let shared = ScrollActivity()
    @Published private(set) var scrolling = false
    func set(_ on: Bool) { if scrolling != on { scrolling = on } }
}

extension View {
    /** the animated background holds still while this scroll view moves (iOS 18+) */
    @ViewBuilder func pausesBackdrop() -> some View {
        if #available(iOS 18, *) {
            self.onScrollPhaseChange { _, phase in ScrollActivity.shared.set(phase != .idle) }
                .onDisappear { ScrollActivity.shared.set(false) }
        } else {
            self
        }
    }

    /** a button in Liquid Glass: iOS 26 real glass that reacts to the finger (tinted when on);
        before iOS 26 the given background */
    func glassButton<S: Shape, B: View>(_ shape: S, tint: Color? = nil, @ViewBuilder fallback: () -> B) -> some View {
        modifier(GlassButtonModifier(shape: shape, tint: tint, fallback: fallback()))
    }

    @ViewBuilder fileprivate func glassButtonRaw<S: Shape, B: View>(_ shape: S, tint: Color?, lite: Bool, fallback: B) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *), !lite {
            // never .interactive(): interactive glass takes the touch itself and the Button / tap gesture
            // underneath no longer fires (the game's Start button and its words were dead)
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? Glass.regular, in: shape)
                .contentShape(shape)
        } else {
            self.background { fallback }
        }
        #else
        self.background { fallback }
        #endif
    }

    /** true when the system draws real Liquid Glass */
    static var liquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }

    /** sheets: the system's Liquid Glass on iOS 26, a frosted material before */
    @ViewBuilder func sheetGlass() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { self } else { presentationBackground(.ultraThinMaterial) }
        #else
        presentationBackground(.ultraThinMaterial)
        #endif
    }

    func glass(_ radius: CGFloat = 20, strong: Bool = false, lifted: Bool = false) -> some View {
        modifier(GlassModifier(radius: radius, strong: strong, lifted: lifted))
    }
}

/** full-screen ambient background: theme base + blurred current cover + calm accent glow.
 *  Must be used as a `.background` (never as a sizing ZStack child) and the cover is clipped into a
 *  flexible frame – an unconstrained scaledToFill image here once stretched the whole UI to ~4× screen width. */
struct AmbientBackground: View {
    @EnvironmentObject var store: AppStore
    @State private var visible = false

    var body: some View {
        let d = store.design
        let stars = d?.id == "stars"
        ZStack {
            if let d { DesignBackdrop(d: d) } else { base }
            if let id = store.current?.id, store.settings.theme != .space || d != nil {
                // desktop .ambient__cover: the cover, heavily blurred and saturated, washing the whole screen
                // pre-blurred cached bitmap (a live blur 70 here was the biggest GPU cost of the app);
                // the backdrop stays monochrome unless the accent follows the cover; a design keeps it faint
                BlurredCover(id: id, amount: 0.2, saturation: store.colorful ? 2.1 : 0, brightness: -0.03)
                    .scaleEffect(1.2)
                    .opacity(d != nil ? (stars ? 0.05 : 0.1) : store.settings.theme == .oled ? 0.25 : (store.colorful ? 0.8 : 0.35))
                    .id(id)
                    .transition(.opacity)
            }
            if !stars {
                // nebula haze in the accent colours for depth
                RadialGradient(colors: [store.accentColor.opacity(store.colorful ? 0.2 : 0.1), .clear], center: UnitPoint(x: 0.85, y: 0.12), startRadius: 0, endRadius: 380)
            }
            // the colour of the cover lies at the top and calms down towards the bottom
            LinearGradient(stops: [.init(color: .black.opacity(d == nil ? 0.2 : 0), location: 0),
                                   .init(color: .black.opacity(d == nil ? 0.68 : 0.15), location: 0.45),
                                   .init(color: .black.opacity(d == nil ? 0.92 : 0.45), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            if !stars {
                // two strong lights in the song's colours, on top of the darkening so they keep their full colour
                let w: Double = store.colorful ? 0.5 : 0
                RadialGradient(colors: [store.glowA.opacity(0.85 * w), store.glowA.opacity(0.3 * w), .clear], center: UnitPoint(x: 0.95, y: 0.02), startRadius: 0, endRadius: 430)
                RadialGradient(colors: [store.glowB.opacity(0.68 * w), store.glowB.opacity(0.22 * w), .clear], center: UnitPoint(x: 0.0, y: 0.78), startRadius: 0, endRadius: 400)
                if store.multiColor {
                    // Auto accent: more spots of contrasting colour (desktop data-multi): a third colour bottom right,
                    // the second one again top left and the third once more in the middle
                    RadialGradient(colors: [store.glowC.opacity(0.26), store.glowC.opacity(0.08), .clear], center: UnitPoint(x: 1.0, y: 0.96), startRadius: 0, endRadius: 380)
                    RadialGradient(colors: [store.glowB.opacity(0.24), store.glowB.opacity(0.07), .clear], center: UnitPoint(x: 0.02, y: 0.12), startRadius: 0, endRadius: 300)
                    RadialGradient(colors: [store.glowC.opacity(0.12), .clear], center: UnitPoint(x: 0.6, y: 0.45), startRadius: 0, endRadius: 260)
                }
                if !store.colorful {
                    RadialGradient(colors: [.white.opacity(0.2), .clear], center: UnitPoint(x: 0.95, y: 0.02), startRadius: 0, endRadius: 420)
                }
            }
            if visible {
                // animated layers only run while this page is on screen (every tab / pushed page has its own background)
                if stars {
                    StarsSky(react: store.settings.bgReact / 100, active: !store.nowPlayingOpen)
                } else {
                    PlaybackGlow(active: !store.nowPlayingOpen)
                    if store.settings.theme == .space && !store.nowPlayingOpen { StarField() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.8), value: store.current?.id)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }

    @ViewBuilder fileprivate var base: some View {
        switch store.settings.theme {
        case .deep:
            LinearGradient(colors: [DS.C.bgTop, DS.C.bgBottom], startPoint: .top, endPoint: .bottom)
        case .oled, .space:
            Color.black
        }
    }
}

struct StarField: View {
    @ObservedObject private var fps = FrameRate.shared
    private struct Star { var x, y, r, a, speed: Double }
    @State private var visible = false
    @ObservedObject private var scroll = ScrollActivity.shared
    private static let stars: [Star] = (0..<160).map { _ in
        Star(x: .random(in: 0...1), y: .random(in: 0...1), r: .random(in: 0.4...1.6), a: .random(in: 0.25...0.9), speed: .random(in: 0.002...0.012))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: fps.bg, paused: !visible || scroll.scrolling)) { tl in
            Canvas(rendersAsynchronously: true) { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                for s in StarField.stars {
                    let y = (s.y + t * s.speed).truncatingRemainder(dividingBy: 1)
                    let tw = 0.65 + 0.35 * sin(t * 1.7 + s.x * 40)
                    let rect = CGRect(x: s.x * size.width, y: y * size.height, width: s.r * 2, height: s.r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(.white.opacity(s.a * tw)))
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

/** the only accent options: derived from the cover (default, like the desktop), white or black */
let ACCENT_OPTIONS = ["auto", "#ffffff", "#000000"]
