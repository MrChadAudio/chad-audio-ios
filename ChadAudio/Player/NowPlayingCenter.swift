import Foundation
import MediaPlayer
import AVFoundation
import UIKit

// Lock screen / Control Center / headphone controls (desktop: media keys + tray).

@MainActor
final class NowPlayingCenter {
    weak var store: AppStore?
    private var artworkId = ""
    private var artwork: MPMediaItemArtwork?

    func setup(_ store: AppStore) {
        self.store = store
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let info = note.userInfo, let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let opts = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            Task { @MainActor in
                if type == .began {
                    let reason = (info[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init(rawValue:))
                    if reason != .appWasSuspended { self?.store?.engine.interrupted() }
                }
                if type == .ended && opts.contains(.shouldResume) {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self?.store?.engine.play()
                }
            }
        }
        // headphones / Bluetooth removed: iOS convention is to pause (and not auto-resume)
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor in self?.store?.pauseIt() }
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
            return
        }
        let p = prettify(t)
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
            info[MPMediaItemPropertyAlbumTitle] = s.settings.mode == .slowed ? "Slowed + Reverb" : "Speed Up"
        }
        if artworkId == t.id, let a = artwork { info[MPMediaItemPropertyArtwork] = a }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = s.playing ? .playing : .paused

        if artworkId != t.id {
            artworkId = t.id
            artwork = nil
            let id = t.id
            Task { @MainActor [weak self] in
                guard let img = await ColorExtractor.image(for: id), let self, self.artworkId == id else { return }
                // crop the 4:3 letterbox of hqdefault to the 16:9 picture, then to a centred square
                let cropped = img.centerSquare()
                self.artwork = NowPlayingCenter.makeArtwork(cropped)
                self.update()
            }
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
