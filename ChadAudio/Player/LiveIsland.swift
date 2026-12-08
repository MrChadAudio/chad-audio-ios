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
        // the app is closed (swiped away in the app switcher): the island goes with it
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            LiveIsland.endBlocking()
        }
        // iOS ended the app without telling it: whatever island was left over goes at the next start
        end()
        LiveModeBridge.handler = { [weak store] a in
            guard let s = store else { return }
            switch a {
            case "toggle": s.toggle()
            case "next": Task { await s.next() }
            case "prev": s.prev()
            case "8d": s.settings.eightD.toggle()
            case "bp": s.settings.distortion.toggle()
            // one small button: normal → slowed → speed → normal
            case "mode": s.setMode(s.settings.mode == .normal ? .slowed : s.settings.mode == .slowed ? .speed : .normal)
            default: if let m = PlayMode(rawValue: a) { s.setMode(m) }
            }
            s.nowPlaying.update()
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

    /** pos / dur in song seconds, rate the playback speed of the mode */
    func update(id: String, title: String, artist: String, mode: String, playing: Bool, eightD: Bool, bp: Bool,
                pos: Double, dur: Double, rate: Double, tint: [Double]) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let r = rate > 0.05 ? rate : 1
        let elapsed = pos / r, length = dur / r
        var s = ChadActivityAttributes.ContentState(title: title, artist: artist, mode: mode, playing: playing,
                                                     eightD: eightD, bp: bp, elapsed: elapsed, length: length,
                                                     tint: tint, art: artId == id ? art : nil)
        if playing && length > 0 {
            let a = Date().addingTimeInterval(-elapsed)
            s.start = a
            s.end = a.addingTimeInterval(length)
        }
        // the clock runs in the widget by itself: a few hundred ms of drift is no reason to send it again
        if var l = last, l.playing == s.playing, abs(l.length - s.length) < 0.5 {
            let drift = abs((l.start?.timeIntervalSince1970 ?? 0) - (s.start?.timeIntervalSince1970 ?? 0))
            if s.playing ? drift < 1.5 : abs(l.elapsed - s.elapsed) < 1.5 {
                l.title = s.title; l.artist = s.artist; l.mode = s.mode; l.eightD = s.eightD; l.bp = s.bp
                l.tint = s.tint; l.art = s.art
                s = l
            }
        }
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

    /** at termination there is no time for a Task to run later: end every activity and wait (at most 2 s) */
    nonisolated static func endBlocking() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for a in Activity<ChadActivityAttributes>.activities {
                await a.end(nil, dismissalPolicy: .immediate)
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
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
