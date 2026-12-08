import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents
import UIKit

// The Live Activity of Chad Audio – the one player on the lock screen and in the Dynamic Island:
// cover, title, a running bar, back / play / next, and small buttons for the mode (tap: next mode), 8D and BP.

@main
struct ChadLiveBundle: WidgetBundle {
    var body: some Widget {
        ChadLiveActivity()
    }
}

private func icon(_ mode: String) -> String { mode == "slowed" ? "tortoise.fill" : mode == "speed" ? "hare.fill" : "music.note" }
private func label(_ mode: String) -> String { mode == "slowed" ? "Slowed" : mode == "speed" ? "Speed Up" : "Normal" }
private func short(_ mode: String) -> String { mode == "slowed" ? "SLOW" : mode == "speed" ? "FAST" : "1×" }

private func clock(_ s: Double) -> String {
    let t = max(0, Int(s.rounded()))
    return String(format: "%d:%02d", t / 60, t % 60)
}

private typealias LiveState = ChadActivityAttributes.ContentState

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
                    Cover(data: s.art, size: 50, tint: s.color)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Transport(s: s, small: true)
                        .padding(.trailing, 2)
                }
                DynamicIslandExpandedRegion(.center) {
                    TitleBlock(s: s, size: 15)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        Bar(s: s)
                        FxRow(s: s)
                    }
                    .padding(.top, 4)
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

private struct LockScreenLive: View {
    let s: LiveState

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Cover(data: s.art, size: 52, tint: s.color)
                TitleBlock(s: s, size: 16)
                Spacer(minLength: 0)
            }
            Bar(s: s)
            HStack(spacing: 0) {
                FxRow(s: s)
                Spacer(minLength: 8)
                Transport(s: s, small: false)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

private struct TitleBlock: View {
    let s: LiveState
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.title).font(.system(size: size, weight: .bold)).lineLimit(1)
            Text(s.artist).font(.system(size: size - 3, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/** the song's bar with the time played and left; while playing it runs on its own */
private struct Bar: View {
    let s: LiveState

    var body: some View {
        HStack(spacing: 8) {
            if s.playing, let a = s.start, let b = s.end, b > a {
                Text(a, style: .timer)
                    .frame(width: 40, alignment: .leading)
                ProgressView(timerInterval: a...b, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear)
                    .tint(s.color)
                Text(timerInterval: min(Date(), b)...b, countsDown: true)
                    .frame(width: 44, alignment: .trailing)
            } else {
                Text(clock(s.elapsed))
                    .frame(width: 40, alignment: .leading)
                ProgressView(value: s.length > 0 ? min(1, s.elapsed / s.length) : 0)
                    .progressViewStyle(.linear)
                    .tint(s.color)
                Text("-" + clock(s.length - s.elapsed))
                    .frame(width: 44, alignment: .trailing)
            }
        }
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
        .foregroundStyle(.white.opacity(0.6))
        .lineLimit(1)
    }
}

/** back · play/pause · next */
private struct Transport: View {
    let s: LiveState
    let small: Bool

    var body: some View {
        HStack(spacing: small ? 4 : 10) {
            if !small {
                Button(intent: LiveActionIntent("prev")) {
                    Image(systemName: "backward.fill").font(.system(size: 17, weight: .bold)).frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
            }
            Button(intent: LiveActionIntent("toggle")) {
                Image(systemName: s.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: small ? 17 : 19, weight: .bold))
                    .frame(width: small ? 40 : 44, height: small ? 40 : 44)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
            }
            .buttonStyle(.plain)
            Button(intent: LiveActionIntent("next")) {
                Image(systemName: "forward.fill").font(.system(size: small ? 15 : 17, weight: .bold)).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
    }
}

/** small chips: the mode (each tap the next one), 8D and BP */
private struct FxRow: View {
    let s: LiveState

    var body: some View {
        HStack(spacing: 6) {
            Chip(action: "mode", on: s.mode != "normal", tint: s.color) {
                HStack(spacing: 4) {
                    Image(systemName: icon(s.mode)).font(.system(size: 11, weight: .bold))
                    Text(label(s.mode))
                }
            }
            Chip(action: "8d", on: s.eightD, tint: s.color) { Text("8D") }
            Chip(action: "bp", on: s.bp, tint: s.color) { Text("BP") }
        }
    }
}

private struct Chip<Label: View>: View {
    let action: String
    let on: Bool
    let tint: Color
    @ViewBuilder let label: () -> Label

    var body: some View {
        let shape = Capsule()
        let fill: Color = on ? tint.opacity(0.6) : Color.white.opacity(0.08)
        let rim: Color = on ? Color.white.opacity(0.55) : Color.white.opacity(0.16)
        Button(intent: LiveActionIntent(action)) {
            label()
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(.white.opacity(on ? 1 : 0.75))
                .padding(.horizontal, 11)
                .frame(height: 28)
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
