import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents
import UIKit

// The Live Activity of Chad Audio: the song in the Dynamic Island and on the lock screen,
// with Slowed / Normal / Speed Up right there.

@main
struct ChadLiveBundle: WidgetBundle {
    var body: some Widget {
        ChadLiveActivity()
    }
}

private let MODES: [(id: String, label: String, icon: String)] = [
    ("slowed", "Slowed", "tortoise.fill"),
    ("normal", "Normal", "music.note"),
    ("speed", "Speed Up", "hare.fill"),
]

private func icon(_ mode: String) -> String { MODES.first { $0.id == mode }?.icon ?? "music.note" }
private func short(_ mode: String) -> String { mode == "slowed" ? "SLOW" : mode == "speed" ? "FAST" : "1×" }

private extension ChadActivityAttributes.ContentState {
    var color: Color {
        let c = tint.count >= 3 ? tint : [168, 120, 255]
        return Color(red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255)
    }
}

struct ChadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ChadActivityAttributes.self) { ctx in
            LockScreenLive(s: ctx.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Cover(data: s.art, size: 52, tint: s.color)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PlayButton(playing: s.playing, tint: s.color)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        Text(s.artist).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ModeRow(mode: s.mode, tint: s.color)
                        .padding(.top, 6)
                }
            } compactLeading: {
                Cover(data: s.art, size: 24, tint: s.color)
            } compactTrailing: {
                HStack(spacing: 3) {
                    Image(systemName: icon(s.mode)).font(.system(size: 11, weight: .bold))
                    Text(short(s.mode)).font(.system(size: 11, weight: .heavy))
                }
                .foregroundStyle(s.color)
            } minimal: {
                Image(systemName: icon(s.mode))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(s.color)
            }
            .keylineTint(s.color)
        }
    }
}

/** the three modes as glassy capsules, the active one lit in the song's colour */
private struct ModeRow: View {
    let mode: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            ForEach(MODES, id: \.id) { m in
                ModeButton(id: m.id, label: m.label, icon: m.icon, on: m.id == mode, tint: tint)
            }
        }
    }
}

private struct ModeButton: View {
    let id: String
    let label: String
    let icon: String
    let on: Bool
    let tint: Color

    var body: some View {
        let shape = Capsule()
        let fill: Color = on ? tint.opacity(0.55) : Color.white.opacity(0.08)
        let rim: Color = on ? Color.white.opacity(0.6) : Color.white.opacity(0.16)
        Button(intent: LiveActionIntent(id)) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .bold))
                Text(label).font(.system(size: 13, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white.opacity(on ? 1 : 0.75))
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background {
                ZStack {
                    shape.fill(fill)
                    shape.fill(LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .top, endPoint: .center))
                }
            }
            .overlay(shape.strokeBorder(rim, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct PlayButton: View {
    let playing: Bool
    let tint: Color

    var body: some View {
        Button(intent: LiveActionIntent("toggle")) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.12)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct Cover: View {
    let data: Data?
    let size: CGFloat
    let tint: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        Group {
            if let d = data, let img = UIImage(data: d) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    tint.opacity(0.4)
                    Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
    }
}

private struct LockScreenLive: View {
    let s: ChadActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Cover(data: s.art, size: 52, tint: s.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Text(s.artist).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 0)
                PlayButton(playing: s.playing, tint: s.color)
            }
            ModeRow(mode: s.mode, tint: s.color)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}
