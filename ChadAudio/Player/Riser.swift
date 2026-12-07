import Foundation
import AVFoundation

// The riser of the AI transition: air and a tone in the new song's key that climb towards the moment the new song
// takes over – and stop right there. It is made live, so it always ends exactly on that beat, wherever it falls.
// On that beat follows the crash (CrashDSP.swift).

/** the sound itself; raw pointers only, nothing is allocated on the audio thread */
final class RiserDSP {
    /** written by the main thread, read by the render thread (whole Floats):
        0 running, 1 progress 0…1, 2 level, 3 root (Hz), 4 length in beats (0 = no pulse), 5 start counter */
    let p = UnsafeMutablePointer<Float>.allocate(capacity: 6)

    private let s = UnsafeMutablePointer<Float>.allocate(capacity: 8)   // filter state: air L R, tone L R
    private let ph = UnsafeMutablePointer<Float>.allocate(capacity: 5)
    private let det = UnsafeMutablePointer<Float>.allocate(capacity: 5)
    private let pan = UnsafeMutablePointer<Float>.allocate(capacity: 5)
    private let c = UnsafeMutablePointer<Float>.allocate(capacity: 8)   // g1 g2 g3 k for air and tone
    private var seed: UInt32 = 0x9E37_79B9
    private var pos: Float = 0, env: Float = 0, amp: Float = 0, f0: Float = 110
    private var started: Float = 0
    private let sr: Float = 44100

    init() {
        p.initialize(repeating: 0, count: 6)
        s.initialize(repeating: 0, count: 8)
        c.initialize(repeating: 0, count: 8)
        for (i, v) in ([(1, -0.9, 0.1), (1.0045, 0.8, 0.37), (0.9955, 0.1, 0.62), (1.4983, -0.5, 0.81), (1.502, 0.6, 0.23)] as [(Float, Float, Float)]).enumerated() {
            det[i] = v.0; pan[i] = v.1; ph[i] = v.2
        }
    }
    deinit { p.deallocate(); s.deallocate(); ph.deallocate(); det.deallocate(); pan.deallocate(); c.deallocate() }

    private func noise() -> Float {
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
        return Float(seed) / 2_147_483_648 - 1
    }

    private func tune(_ at: Int, _ hz: Float, _ q: Float) {
        let g = tanf(Float.pi * min(hz, sr * 0.45) / sr), k = 1 / q
        let a1 = 1 / (1 + g * (g + k))
        c[at] = a1; c[at + 1] = g * a1; c[at + 2] = g * g * a1; c[at + 3] = k
    }

    private func control() {
        let x = pos
        tune(0, 320 * powf(30, powf(x, 1.15)), 0.8 + 1.4 * x)
        tune(4, 500 * powf(16, x), 0.9)
        f0 = p[3] * powf(2, 2 * powf(x, 1.4))
        let a = powf(10, -14 * powf(1 - x, 1.15) / 20) * min(1, x / 0.06)
        var gate: Float = 1
        if p[4] > 0 {
            // a pulse on the beat that doubles its speed twice on the way up
            let div: Float = x < 0.4 ? 1 : x < 0.7 ? 2 : 4
            let left = (1 - x) * p[4] * div
            let u = left.rounded(.up) - left
            let w = 1 - min(1, u * 1.6)
            gate = 1 - (0.12 + 0.4 * x) * w * w
        }
        amp = a * gate * p[2]
    }

    /** false = silence */
    func render(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) -> Bool {
        let on = p[0] > 0.5
        if !on && env < 1e-5 { env = 0; return false }
        if on && started != p[5] {
            started = p[5]
            pos = p[1]
            s.update(repeating: 0, count: 8)
        }
        let kp = 1 - expf(-16 / (0.03 * sr))
        let ke = 1 - expf(-1 / ((on ? 0.005 : 0.012) * sr))
        for i in 0..<n {
            if i % 16 == 0 {
                if on { pos += (p[1] - pos) * kp }
                control()
            }
            env += ((on ? amp : 0) - env) * ke
            var tl: Float = 0, tr: Float = 0
            for v in 0..<5 {
                let dt = f0 * det[v] / sr
                var t = ph[v] + dt
                if t >= 1 { t -= 1 }
                ph[v] = t
                var w = 2 * t - 1
                // polyBLEP: a saw without aliasing
                if t < dt { let x = t / dt; w -= x + x - x * x - 1 } else if t > 1 - dt { let x = (t - 1) / dt; w -= x * x + x + x + 1 }
                tl += w * (1 - pan[v]) * 0.5
                tr += w * (1 + pan[v]) * 0.5
            }
            let al = band(noise(), 0, 0), ar = band(noise(), 2, 0)
            let ol = low(tl, 4), or = low(tr, 6)
            l[i] = env * (al * 1.65 + ol * 0.16)
            r[i] = env * (ar * 1.65 + or * 0.16)
        }
        return true
    }

    /** state variable filter: band-pass (air) and low-pass (tone) */
    private func band(_ x: Float, _ z: Int, _ k: Int) -> Float {
        let v3 = x - s[z + 1]
        let v1 = c[k] * s[z] + c[k + 1] * v3
        let v2 = s[z + 1] + c[k + 1] * s[z] + c[k + 2] * v3
        s[z] = 2 * v1 - s[z]; s[z + 1] = 2 * v2 - s[z + 1]
        return v1 * c[k + 3]
    }
    private func low(_ x: Float, _ z: Int) -> Float {
        let v3 = x - s[z + 1]
        let v1 = c[4] * s[z] + c[5] * v3
        let v2 = s[z + 1] + c[5] * s[z] + c[6] * v3
        s[z] = 2 * v1 - s[z]; s[z + 1] = 2 * v2 - s[z + 1]
        return v2
    }
}

/** when the riser runs and where it has to end (seconds on the host clock) */
@MainActor
final class Riser {
    private let dsp: RiserDSP
    private let crash: CrashDSP
    let node: AVAudioSourceNode
    /** a small room, so the stop doesn't sound cut off */
    let room = AVAudioUnitReverb()

    private var start: Double = 0, end: Double = 0
    private var progress: Double = 0
    private var armed = false
    private var fixed = false
    private var restUntil: Double = 0
    /** the crash is planned for this moment (0 = none) */
    private var crashAt: Double = 0
    private(set) var running = false
    /** sounding, or its room still is */
    var busy: Bool { armed || running || restUntil > 0 || crashAt > 0 }

    init(format: AVAudioFormat) {
        let d = RiserDSP()
        dsp = d
        let c = CrashDSP()
        crash = c
        node = Riser.source(d, c, format)
        room.loadFactoryPreset(.mediumHall)
        room.wetDryMix = 20
        room.bypass = true
    }

    private nonisolated static func source(_ dsp: RiserDSP, _ crash: CrashDSP, _ format: AVAudioFormat) -> AVAudioSourceNode {
        let perSample = Double(AVAudioTime.hostTime(forSeconds: 1)) / 44100
        return AVAudioSourceNode(format: format) { silence, time, frames, abl in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            let n = Int(frames)
            guard list.count > 1, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let rising = dsp.render(l, r, n)
            if !rising {
                l.update(repeating: 0, count: n)
                r.update(repeating: 0, count: n)
            }
            let host = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : 0
            let crashing = crash.render(l, r, n, host: host, hostPerSample: perSample)
            if !rising && !crashing { silence.pointee = true }
            return noErr
        }
    }

    /** level = loudness at the top (dB), key = 0…11 (C…B) or nil */
    func arm(start: Double, end: Double, beats: Double, level: Double, key: Int?) {
        self.start = start; self.end = end
        progress = 0; armed = true; fixed = false; running = false
        let k = key ?? 9
        let midi = 43 + (k - 43 % 12 + 12) % 12
        dsp.p[3] = Float(440 * pow(2, Double(midi - 69) / 12))
        dsp.p[4] = Float(beats)
        // the raw sound reaches −8.7 dB at the top
        dsp.p[2] = Float(min(0.7, pow(10, (level + 8.7) / 20)))
        // the crash hits about as loud as the riser is at its top
        crash.at.pointee = 0
        crashAt = 0
        crash.p[0] = Float(min(0.7, pow(10, (level + 8) / 20)))
        crash.p[1] = 0
    }

    /** the takeover is certain now: end exactly there */
    func fix(end e: Double) {
        guard armed || running else { return }
        end = e
        fixed = true
        // the takeover comes earlier than expected: a short riser, or none
        if armed && e - start < 1.2 { start = min(start, LocalEngine.now()); if e - start < 0.8 { armed = false } }
        // no riser, no crash
        guard armed || running else { return }
        crashAt = e
        crash.at.pointee = AVAudioTime.hostTime(forSeconds: e)
    }

    /** the mix was called off (skip, seek, pause, switched off): no crash, and one that rings fades out */
    func cancel() {
        crash.at.pointee = 0
        crashAt = 0
        crash.p[1] = 1
        stop()
    }

    /** the new song comes in early (skipped to it): the riser stops, no crash – one that already rings rings out */
    func calm() {
        crash.at.pointee = 0
        crashAt = 0
        stop()
    }

    /** the new song is there */
    func stop() {
        armed = false
        guard running else { return }
        running = false
        dsp.p[0] = 0
        restUntil = LocalEngine.now() + 4
    }

    /** 50×/s */
    func tick(_ now: Double, _ dt: Double) {
        if armed && now >= start {
            armed = false
            running = true
            room.bypass = false
            restUntil = 0
            progress = 0
            dsp.p[1] = 0
            dsp.p[5] += 1
            dsp.p[0] = 1
        }
        if running {
            // steers to the end it has right now; while that is only a forecast it never quite gets there
            let left = max(fixed ? 0.02 : 0.7, end - now)
            progress = min(1, progress + (1 - progress) * min(1, dt / left))
            dsp.p[1] = Float(progress)
            if now > end + 12 { stop() }
        }
        if crashAt > 0 && now >= crashAt {
            // a moment later it must have started; without a clock in the audio thread it starts here
            if now > crashAt + 0.06 {
                if crash.at.pointee > 1 { crash.at.pointee = 1 }
                crashAt = 0
                // the cymbal and its room ring out
                restUntil = now + 8
            }
        }
        if restUntil > 0 && now > restUntil {
            restUntil = 0
            room.reset()
            room.bypass = true
        }
    }
}
