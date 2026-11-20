import SwiftUI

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

struct GlassModifier: ViewModifier {
    var radius: CGFloat = 20
    var strong = false
    @EnvironmentObject var store: AppStore

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                ZStack {
                    // real backdrop blur, darkened so text stays readable
                    if store.settings.theme == .oled {
                        shape.fill(Color.white.opacity(strong ? 0.072 : 0.05))
                    } else {
                        // clear glass: thin blur at 90 %, only lightly tinted so the backdrop shines through
                        shape.fill(Material.ultraThinMaterial).opacity(0.9)
                        shape.fill(strong ? DS.Glass.tintStrong : DS.Glass.tint)
                    }
                    // light reflection across the upper half
                    shape.fill(LinearGradient(colors: [DS.Glass.sheen, .clear], startPoint: .top, endPoint: .center))
                }
            }
            // crisp light-catching edge: bright top, faint sides, soft bottom bounce
            .overlay(shape.strokeBorder(LinearGradient(colors: [DS.Glass.rimTop, DS.Glass.rimMid, DS.Glass.rimBottom],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.9))
            .clipShape(shape)
            .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
    }
}

extension View {
    func glass(_ radius: CGFloat = 20, strong: Bool = false) -> some View {
        modifier(GlassModifier(radius: radius, strong: strong))
    }
}

/** full-screen ambient background: theme base + blurred current cover + calm accent glow.
 *  Must be used as a `.background` (never as a sizing ZStack child) and the cover is clipped into a
 *  flexible frame – an unconstrained scaledToFill image here once stretched the whole UI to ~4× screen width. */
struct AmbientBackground: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        ZStack {
            base
            if let id = store.current?.id, store.settings.theme != .space {
                Color.clear
                    .overlay {
                        AsyncImage(url: coverURL(id)) { img in
                            img.resizable().scaledToFill()
                        } placeholder: { Color.clear }
                    }
                    .clipped()
                    .blur(radius: 80)
                    // black & white look: the backdrop stays monochrome unless the accent follows the cover
                    .saturation(store.settings.accent == "auto" ? 1.1 : 0)
                    .opacity(store.settings.theme == .oled ? 0.18 : 0.26)
                    .id(id)
                    .transition(.opacity)
            }
            RadialGradient(colors: [store.accentInk.opacity(0.07), .clear], center: .topLeading, startRadius: 0, endRadius: 460)
            if store.settings.theme == .space { StarField() }
            LinearGradient(colors: [.clear, Color.black.opacity(0.5)], startPoint: .center, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.8), value: store.current?.id)
    }

    @ViewBuilder private var base: some View {
        switch store.settings.theme {
        case .deep:
            LinearGradient(colors: [DS.C.bgTop, DS.C.bgBottom], startPoint: .top, endPoint: .bottom)
        case .oled, .space:
            Color.black
        }
    }
}

struct StarField: View {
    private struct Star { var x, y, r, a, speed: Double }
    private static let stars: [Star] = (0..<160).map { _ in
        Star(x: .random(in: 0...1), y: .random(in: 0...1), r: .random(in: 0.4...1.6), a: .random(in: 0.25...0.9), speed: .random(in: 0.002...0.012))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            Canvas { ctx, size in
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
    }
}

/** the gradient text used for the greeting dot and brand */
struct AccentDot: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        Text(".").foregroundStyle(store.accentInk)
    }
}

/** the only accent options: white, black, or derived from the cover */
let ACCENT_OPTIONS = ["#ffffff", "#000000", "auto"]
