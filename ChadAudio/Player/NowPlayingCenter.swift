import Foundation
import MediaPlayer
import AVFoundation
import UIKit
import ActivityKit

// Lock screen / Control Center / headphone controls (desktop: media keys + tray).

@MainActor
final class NowPlayingCenter {
    weak var store: AppStore?
    private var artworkId = ""
    private var artwork: MPMediaItemArtwork?

    func setup(_ store: AppStore) {
        self.store = store
        LiveIsland.shared.connect(store)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let info = note.userInfo, let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let opts = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            Task { @MainActor in
                if type == .ended && opts.contains(.shouldResume) { self?.store?.resume() }
            }
        }

        let cc = MPRemoteCommandCenter.shared()
        // track skipping instead of ±15 s jumps
        cc.skipForwardCommand.isEnabled = false
        cc.skipBackwardCommand.isEnabled = false
        cc.seekForwardCommand.isEnabled = false
        cc.seekBackwardCommand.isEnabled = false
        cc.nextTrackCommand.isEnabled = true
        cc.previousTrackCommand.isEnabled = true
        cc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.store?.resume() }
            return .success
        }
        cc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.store?.pauseIt() }
            return .success
        }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.store?.toggle() }
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.store?.next() }
            return .success
        }
        cc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.store?.prev() }
            return .success
        }
        cc.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in self?.store?.seek(t) }
            return .success
        }
    }

    func update() {
        guard let s = store, let t = s.current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            LiveIsland.shared.end()
            return
        }
        let p = prettify(t)
        // the Dynamic Island / lock screen player with the mode, 8D and BP buttons
        LiveIsland.shared.update(id: t.id, title: p.title, artist: p.artist, mode: s.settings.mode.rawValue,
                                 playing: s.playing, eightD: s.settings.eightD, bp: s.settings.distortion,
                                 pos: s.position, dur: s.duration, rate: s.fxConfig.rate, tint: s.glowRGB.a)
        // one player: our Live Activity alone, Apple's player is hidden (only when Live Activities are allowed)
        let one = s.settings.onePlayer && ActivityAuthorizationInfo().areActivitiesEnabled
        applyOne(one)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: p.title,
            MPMediaItemPropertyArtist: p.artist,
            MPMediaItemPropertyPlaybackDuration: s.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: s.position,
            MPNowPlayingInfoPropertyPlaybackRate: s.playing ? s.fxConfig.rate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: s.fxConfig.rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if s.settings.mode != .normal {
            info[MPMediaItemPropertyAlbumTitle] = s.settings.mode == .slowed ? "Slowed + Reverb" : "Nightcore"
        }
        if artworkId == t.id, let a = artwork { info[MPMediaItemPropertyArtwork] = a }
        if !one {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().playbackState = s.playing ? .playing : .paused
        }

        if artworkId != t.id {
            artworkId = t.id
            artwork = nil
            let id = t.id
            Task { @MainActor [weak self] in
                guard let img = await ColorExtractor.image(for: id), let self, self.artworkId == id else { return }
                // crop the 4:3 letterbox of hqdefault to the 16:9 picture, then to a centred square
                let cropped = img.centerSquare()
                LiveIsland.shared.setArt(cropped, id: id)
                self.artwork = NowPlayingCenter.makeArtwork(cropped)
                self.update()
            }
        }
    }

    private var oneOn: Bool?

    /** one player on: a mixable audio session is never Apple's "Now Playing" app, so its player on the lock screen
        and in the island goes away and only the Live Activity is left. Off: everything as before. */
    private func applyOne(_ on: Bool) {
        guard oneOn != on else { return }
        oneOn = on
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: on ? [.mixWithOthers] : [])
        let cc = MPRemoteCommandCenter.shared()
        for c in [cc.playCommand, cc.pauseCommand, cc.togglePlayPauseCommand, cc.nextTrackCommand,
                  cc.previousTrackCommand, cc.changePlaybackPositionCommand] {
            c.isEnabled = !on
        }
        if on {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    /** built outside the main actor: MediaPlayer calls the handler on a background queue */
    nonisolated static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }
}

extension UIImage {
    func centerSquare() -> UIImage {
        guard let cg = cgImage else { return self }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let contentH = min(h, w * 9 / 16)          // remove letterbox bars
        let side = min(w, contentH)
        let rect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
        guard let c = cg.cropping(to: rect) else { return self }
        return UIImage(cgImage: c, scale: scale, orientation: imageOrientation)
    }
}
