import Foundation
import AVFoundation

// AI Transition 3.0 – the riser of the cut (same sound as the desktop's riser() in preload.cjs): white noise
// through a band-pass sweeping 350 Hz → 9 kHz plus a saw 110 → 880 Hz under a low-pass 600 → 5000 Hz, swelling
// slowly at first and steep at the end, gone right at the one; high-passed at 380 Hz, 45 % dry + 110 % into a big
// hall. The hall ducks to 35 % on the one (B's first hit stays clean) and rings out from there.
// The sound is rendered into a buffer when the transition is armed and started on the device clock.

final class Riser3 {
    let player = AVAudioPlayerNode()
    let hall = AVAudioUnitReverb()
    let out = AVAudioMixerNode()
    private let format: AVAudioFormat
    private var idleGen = 0

    init(format: AVAudioFormat) {
        self.format = format
        hall.loadFactoryPreset(.largeHall2)
        // dry 0.45 : wet 1.1 (the buffer carries the 1.55 that the crossfade takes away)
        hall.wetDryMix = 71
        hall.bypass = true
        out.outputVolume = 1
    }

    private struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        enum Kind { case lp, hp, bp }
        mutating func set(_ k: Kind, _ f: Double, _ q: Double, _ sr: Double) {
            let w = 2 * Double.pi * min(f, sr * 0.45) / sr, c = cos(w), al = sin(w) / (2 * q)
            var nb0 = 0.0, nb1 = 0.0, nb2 = 0.0
            switch k {
            case .lp: nb0 = (1 - c) / 2; nb1 = 1 - c; nb2 = (1 - c) / 2
            case .hp: nb0 = (1 + c) / 2; nb1 = -(1 + c); nb2 = (1 + c) / 2
            case .bp: nb0 = al; nb1 = 0; nb2 = -al
            }
            let a0 = 1 + al
            b0 = nb0 / a0; b1 = nb1 / a0; b2 = nb2 / a0; a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    /** the riser sound: `sec` seconds up to the one, at peak level `lvl` */
    private func render(sec: Double, lvl: Double) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let n = Int(((sec + 0.05) * sr).rounded(.up))
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        let nch = Int(format.channelCount)
        var bpL = Biquad(), bpR = Biquad(), olp = Biquad(), hpL = Biquad(), hpR = Biquad()
        hpL.set(.hp, 380, 0.6, sr); hpR = hpL
        var phase = 0.0
        let end = Int(sec * sr)
        for i in 0..<n {
            let t = Double(i) / sr
            let k = min(1, t / sec)
            if i % 32 == 0 {
                let fb = 350 * pow(9000 / 350, k), fl = 600 * pow(5000 / 600.0, k)
                bpL.set(.bp, fb, 1.1, sr); bpR.b0 = bpL.b0; bpR.b1 = bpL.b1; bpR.b2 = bpL.b2; bpR.a1 = bpL.a1; bpR.a2 = bpL.a2
                olp.set(.lp, fl, 0.7, sr)
            }
            let f0 = 110 * pow(8, k)
            phase += f0 / sr
            if phase >= 1 { phase -= 1 }
            let saw = olp.run(2 * phase - 1) * 0.22
            var env: Double
            if i >= end { env = 0 }
            else if t >= sec - 0.004 { env = lvl * max(0, (sec - t) / 0.004) }
            else { env = lvl * pow(k, 2.2) }
            env *= 1.55
            let nl = bpL.run(Double.random(in: -1...1)), nr = bpR.run(Double.random(in: -1...1))
            let l = hpL.run((nl + saw) * env), r = hpR.run((nr + saw) * env)
            ch[0][i] = Float(l)
            if nch > 1 { ch[1][i] = Float(r) }
        }
        return buf
    }

    /** start the riser so that it peaks at host second `end` (it began `sec` before) */
    func arm(end: Double, sec: Double, lvl: Double) {
        guard sec > 0.3, let buf = render(sec: sec, lvl: lvl) else { return }
        idleGen += 1
        player.stop()
        hall.reset()
        hall.bypass = false
        out.outputVolume = 1
        let start = end - sec
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        if start > now + 0.01 {
            player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
            player.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start)))
        } else {
            // late: skip the part that is already over
            let skip = AVAudioFrameCount(max(0, (now - start) * format.sampleRate))
            if skip < buf.frameLength {
                var play = buf
                let left = AVAudioFrameCount(buf.frameLength - skip)
                if skip > 0, let cut = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: left), let src = buf.floatChannelData, let dst = cut.floatChannelData {
                    cut.frameLength = left
                    for c in 0..<Int(format.channelCount) { dst[c].update(from: src[c] + Int(skip), count: Int(left)) }
                    play = cut
                }
                player.scheduleBuffer(play, at: nil, options: [], completionHandler: nil)
                player.play()
            }
        }
        sleepLater(after: max(0, end - now) + 5)
    }

    /** the hall ducks on the one (called around it) */
    func duck(_ v: Float) { out.outputVolume = v }

    /** a stopped transition: the riser and its hall go away fast */
    func kill() {
        idleGen += 1
        out.outputVolume = 0
        let g = idleGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.idleGen == g else { return }
            self.player.stop()
            self.hall.bypass = true
            self.out.outputVolume = 1
        }
    }

    /** when the hall has rung out, it stops working (battery) */
    private func sleepLater(after sec: Double) {
        let g = idleGen
        DispatchQueue.main.asyncAfter(deadline: .now() + sec) { [weak self] in
            guard let self, self.idleGen == g else { return }
            self.player.stop()
            self.hall.bypass = true
        }
    }
}
