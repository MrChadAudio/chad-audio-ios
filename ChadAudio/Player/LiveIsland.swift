import Foundation
import ActivityKit
import UIKit

// The app's side of the Live Activity: started while playing, kept in step with song, mode and play state,
// ended when nothing is loaded. Its buttons come back through LiveModeBridge.

@MainActor
final class LiveIsland {
    static let shared = LiveIsland()

    private var activity: Activity<ChadActivityAttributes>?
    private var last: ChadActivityAttributes.ContentState?
    private var artId = ""
    private var art: Data?

    func connect(_ store: AppStore) {
        LiveModeBridge.handler = { [weak store] a in
            guard let s = store else { return }
            if a == "toggle" { s.toggle() } else if let m = PlayMode(rawValue: a) { s.setMode(m) }
        }
    }

    /** a cover small enough for the 4 KB of a Live Activity */
    func setArt(_ img: UIImage, id: String) {
        artId = id
        // scale 1: the renderer would otherwise draw at screen scale (3×) and the JPEG never fit in 4 KB
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        var d: Data? = nil
        for side in [CGFloat(84), 64, 48] {
            let r = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt)
            let small = r.image { _ in img.draw(in: CGRect(x: 0, y: 0, width: side, height: side)) }
            for q in [CGFloat(0.7), 0.5, 0.35, 0.2] {
                if let x = small.jpegData(compressionQuality: q), x.count <= 2200 { d = x; break }
            }
            if d != nil { break }
        }
        art = d
    }

    func update(id: String, title: String, artist: String, mode: String, playing: Bool, tint: [Double]) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let s = ChadActivityAttributes.ContentState(title: title, artist: artist, mode: mode, playing: playing,
                                                     tint: tint, art: artId == id ? art : nil)
        // swiped away on the lock screen or ended by the system: start a new one later
        if let a = activity, a.activityState == .ended || a.activityState == .dismissed {
            activity = nil
        }
        if activity == nil {
            // after a relaunch the old one is still there: keep using it
            activity = Activity<ChadActivityAttributes>.activities.first { $0.activityState == .active || $0.activityState == .stale }
            last = nil
        }
        if activity == nil {
            // only while playing, and only the app in front may start one – it is tried again on the next change
            guard playing else { return }
            activity = try? Activity.request(attributes: ChadActivityAttributes(),
                                             content: ActivityContent(state: s, staleDate: nil))
            last = activity == nil ? nil : s
            return
        }
        guard s != last, let a = activity else { return }
        last = s
        Task { await a.update(ActivityContent(state: s, staleDate: nil)) }
    }

    func end() {
        last = nil
        let all = Activity<ChadActivityAttributes>.activities
        activity = nil
        for a in all {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
