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
                    if store.settings.theme == .oled {
                        shape.fill(Color.white.opacity(strong ? 0.07 : 0.045))
                    } else {
                        shape.fill(strong ? Material.regularMaterial : Material.ultraThinMaterial)
                    }
                    shape.fill(LinearGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.03), Color.white.opacity(0.02)],
                                              startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
            .clipShape(shape)
    }
}

extension View {
    func glass(_ radius: CGFloat = 20, strong: Bool = false) -> some View {
        modifier(GlassModifier(radius: radius, strong: strong))
    }
}

/** full-screen ambient background: theme base + blurred current cover + accent glow */
struct AmbientBackground: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        ZStack {
            base
            if let id = store.current?.id, store.settings.theme != .space {
                AsyncImage(url: coverURL(id)) { img in
                    img.resizable().scaledToFill()
                } placeholder: { Color.clear }
                .blur(radius: 70)
                .saturation(1.5)
                .opacity(store.settings.theme == .oled ? 0.28 : 0.42)
                .id(id)
                .transition(.opacity)
            }
            RadialGradient(colors: [store.accentColor.opacity(0.35), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(rgb: accent2(store.accent)).opacity(0.22), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 480)
            if store.settings.theme == .space { StarField() }
            LinearGradient(colors: [.clear, Color.black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: store.current?.id)
    }

    @ViewBuilder private var base: some View {
        switch store.settings.theme {
        case .deep:
            LinearGradient(colors: [Color(red: 0.035, green: 0.045, blue: 0.10), Color(red: 0.02, green: 0.024, blue: 0.055)], startPoint: .top, endPoint: .bottom)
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
        Text(".").foregroundStyle(LinearGradient(colors: [store.accentColor, Color(rgb: accent2(store.accent))], startPoint: .leading, endPoint: .trailing))
    }
}

let ACCENT_SWATCHES = ["#8a9aff", "#ff5f9e", "#a855f7", "#22d3ee", "#34d399", "#facc15", "#fb923c", "#ef4444"]
