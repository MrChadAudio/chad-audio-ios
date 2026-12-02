import SwiftUI

/// Frame rate of the background effects (galaxy, stars, glow, light effects): 60 fps, or 24 fps in the
/// Low Performance Mode (Settings). The store keeps `low` in sync with the setting.
final class FrameRate: ObservableObject {
    static let shared = FrameRate()
    @Published var low = false
    /** minimum interval between frames of a background animation */
    var bg: Double { low ? 1 / 24 : 1 / 60 }
}

/// Central design tokens (colours, glass, radii, spacing, type, motion).
/// Direction: dark anthracite, real backdrop-blur glass, calm lavender accent – like the desktop app.
enum DS {
    // MARK: colours
    enum C {
        /// default accent – clean white
        static let defaultAccent = "#ffffff"
        static let bgTop = Color(white: 0.07)
        static let bgBottom = Color(white: 0.02)
        static let surface = Color.white.opacity(0.055)
        static let surfaceStrong = Color.white.opacity(0.085)
        static let text = Color.white
        static let text2 = Color.white.opacity(0.62)
        static let text3 = Color.white.opacity(0.40)
        static let hairline = Color.white.opacity(0.10)
        static let live = Color(red: 0.30, green: 0.85, blue: 0.52)   // "playing" status
    }

    // MARK: glass – clear, crisp, edged with light
    enum Glass {
        static let rimTop = Color.white.opacity(0.38)
        static let rimMid = Color.white.opacity(0.07)
        static let rimBottom = Color.white.opacity(0.14)
        static let sheen = Color.white.opacity(0.11)
        static let tint = Color.black.opacity(0.06)
        static let tintStrong = Color.black.opacity(0.13)
        static let shadow = Color.black.opacity(0.35)
    }

    // MARK: radii
    enum R {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 22
        static let xl: CGFloat = 28
    }

    // MARK: spacing
    enum S {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let page: CGFloat = 18     // horizontal page gutter
        static let section: CGFloat = 28  // space between home sections
    }

    // MARK: type
    enum F {
        static let display = Font.system(size: 34, weight: .heavy)
        static let title = Font.system(size: 22, weight: .heavy)
        static let section = Font.system(size: 20, weight: .bold)
        static let body = Font.system(size: 15, weight: .semibold)
        static let sub = Font.system(size: 13)
        static let caption = Font.system(size: 12, weight: .medium)
        static let eyebrow = Font.system(size: 11, weight: .bold)
    }

    // MARK: motion
    enum A {
        static let quick = Animation.easeOut(duration: 0.18)
        static let smooth = Animation.easeInOut(duration: 0.28)
        static let spring = Animation.spring(response: 0.38, dampingFraction: 0.84)
    }
}

/// small "status" label: green dot while playing, accent otherwise
struct StatusPill: View {
    @EnvironmentObject var store: AppStore
    var text: String
    var live: Bool
    var body: some View {
        HStack(spacing: 6) {
            if live {
                EqBars(playing: store.playing, color: DS.C.live).scaleEffect(0.8)
            } else {
                Circle().fill(store.accentInk.opacity(0.9)).frame(width: 6, height: 6)
            }
            Text(text.uppercased()).font(DS.F.eyebrow).tracking(1.2)
                .foregroundStyle(live ? DS.C.live : store.accentInk)
        }
    }
}

/// press feedback: subtle scale-down
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(DS.A.quick, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in if down { Haptics.touch() } }
    }
}

/// like `.plain`, plus a very light haptic tick when pressed
struct PlainPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .onChange(of: configuration.isPressed) { _, down in if down { Haptics.touch() } }
    }
}
