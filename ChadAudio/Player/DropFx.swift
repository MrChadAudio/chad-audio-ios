import Foundation
import AVFoundation

// AI Enhance Max: the drops of a song hit harder (port of the drop mode of the desktop's Remix 2.0, src/lib/stems/remix2.ts):
// a snare roll that speeds up and climbs, rising noise, the lows step back – then a deep boom and a crash on the drop.
// Every build is rendered once per song, on its own beats (BeatMap), and played by a second player that sits next to the
// song's own player: it shares its clock, so it stays on the beat in every mode, and both run through Enhance's limiter.
// Nothing is ever muted: there are no separate vocals here, a gap would swallow words.

/** everything prepared for one song; made on a background queue, then only read */
final class DropFx: @unchecked Sendable {
    struct Build {
        /** song seconds: the roll starts, the drop, the last sound is over */
        let start: Double
        let drop: Double
        let end: Double
        let sound: AVAudioPCMBuffer
    }
    let id: String
    let heavy: Bool
    let builds: [Build]

    private init(id: String, heavy: Bool, builds: [Build]) {
        self.id = id
        self.heavy = heavy
        self.builds = builds
    }

    private static let queue = DispatchQueue(label: "chad.dropfx", qos: .utility)

    /** `done` comes back on the main queue; a song without a clear beat or without drops gets an empty list */
    static func make(_ id: String, file: URL, heavy: Bool, done: @escaping (DropFx) -> Void) {
        queue.async {
            let fx = DropFx(id: id, heavy: heavy, builds: render(id, file, heavy))
            DispatchQueue.main.async { done(fx) }
        }
    }

    private static func render(_ id: String, _ url: URL, _ heavy: Bool) -> [Build] {
        guard let m = BeatMap.load(id, file: url), m.fit >= 0.08, !m.drops.isEmpty,
              let f = try? AVAudioFile(forReading: url) else { return [] }
        let fmt = f.processingFormat
        let kit = Kit(sr: fmt.sampleRate)
        // very fast songs count in half time, like the wait before a drop in the game
        let unit = m.div * (60 / m.bpm < 0.42 ? 2 : 1)
        var out: [Build] = []
        for d in m.drops {
            guard let i = m.steps.indices.min(by: { abs(m.steps[$0] - d) < abs(m.steps[$1] - d) }), i >= 8 * unit,
                  let ref = level(f, from: m.steps[i]),
                  let b = build(m.steps, i, unit, fmt, kit, ref, heavy) else { continue }
            out.append(b)
        }
        return out
    }

    /** loudness (RMS) of the 4 s after the drop: the sounds follow the song's own level */
    private static func level(_ f: AVAudioFile, from: Double) -> Float? {
        let sr = f.processingFormat.sampleRate
        let at = AVAudioFramePosition(from * sr), n = AVAudioFrameCount(4 * sr)
        guard at >= 0, at + Int64(n) < f.length, let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n) else { return nil }
        f.framePosition = at
        guard (try? f.read(into: buf, frameCount: n)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { return nil }
        var s: Float = 0
        for i in 0..<Int(buf.frameLength) { s += ch[0][i] * ch[0][i] }
        let r = (s / Float(buf.frameLength)).squareRoot()
        return r > 0.01 ? min(0.35, r) : nil
    }

    private static func build(_ steps: [Double], _ drop: Int, _ unit: Int, _ fmt: AVAudioFormat, _ kit: Kit, _ ref: Float, _ heavy: Bool) -> Build? {
        let len = 8.0
        let sr = fmt.sampleRate
        /** song time `x` units after the start of the build, on the song's own (slowly moving) grid */
        func time(_ x: Double) -> Double {
            let p: Double = Double(drop) - (len - x) * Double(unit)
            let k = max(0, min(steps.count - 2, Int(p)))
            return steps[k] + (steps[k + 1] - steps[k]) * (p - Double(k))
        }
        let t0 = time(0), tD = steps[drop], end = tD + 2.4
        let total = Int((end - t0) * sr)
        guard total > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(total)), let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(total)
        let chans = Int(fmt.channelCount)
        for c in 0..<chans { ch[c].update(repeating: 0, count: total) }
        func add(_ x: [Float], _ c: Int, _ sec: Double, _ g: Float) {
            let at = Int((sec - t0) * sr)
            guard at >= 0 else { return }
            let n = min(x.count, total - at)
            var i = 0
            while i < n { ch[c][at + i] += x[i] * g; i += 1 }
        }
        // the roll: halves, quarters, at the end eighths of a beat; it stops half a beat before the drop
        let stop = len - 0.5
        var x = 0.0
        while x < stop - 1e-6 {
            let p = x / len
            let step: Double = p < 0.5 ? 0.5 : (p < 0.88 || !heavy ? 0.25 : 0.125)
            let climb = Int(((heavy ? 7.0 : 4.0) * p).rounded())
            let whole = abs(x - x.rounded()) < 1e-6
            let g: Float = ref * Float(0.35 + 1.05 * p) * (whole ? 1 : 0.8) * (heavy ? 1.15 : 0.9)
            for c in 0..<chans { add(kit.snares[climb], c, time(x), g) }
            x += step
        }
        // rising noise, different left and right
        let nEnd = Int((time(stop) - t0) * sr)
        for c in 0..<chans {
            let n = Kit.rise(nEnd, sr: sr, seed: UInt32(41 + c))
            let g: Float = ref * (heavy ? 0.7 : 0.45)
            for i in 0..<min(nEnd, total) {
                let p = Float(i) / Float(nEnd)
                let out = min(1, Float(nEnd - i) / 800)
                ch[c][i] += n[i] * g * p * p * out
            }
        }
        // the hit
        for c in 0..<chans {
            add(kit.boom, c, tD, ref * (heavy ? 2.2 : 1.5))
            add(c == 0 ? kit.crashL : kit.crashR, c, tD, ref * (heavy ? 1.2 : 0.85))
        }
        return Build(start: t0, drop: tD, end: end, sound: buf)
    }

    // MARK: sounds (computed, no samples – same recipes as the desktop's synth.ts)

    private struct Kit {
        /** the snare, 0 … 7 semitones up */
        var snares: [[Float]] = []
        let boom: [Float]
        let crashL: [Float]
        let crashR: [Float]

        init(sr: Double) {
            let tau = 2 * Double.pi
            // drum skin, wires and the crack
            func snare(_ up: Double) -> [Float] {
                let n = Int(0.3 * sr)
                var rnd = Noise(21), hp = Pole(1100, sr), lp = Pole(9000, sr)
                var p1 = 0.0, p2 = 0.0
                var x = [Float](repeating: 0, count: n)
                for i in 0..<n {
                    let t = Double(i) / sr
                    let f = 190 * up * (1 + 0.9 * exp(-t / 0.008))
                    p1 += tau * f / sr
                    p2 += tau * f * 1.72 / sr
                    let skin: Double = 0.9 * sin(p1) * exp(-t / 0.09) + 0.45 * sin(p2) * exp(-t / 0.054)
                    let env: Double = 0.75 * exp(-t / 0.1) + 0.8 * exp(-t / 0.012)
                    let wires: Double = lp.low(hp.high(rnd.next() * env))
                    x[i] = Float(tanh(1.6 * (skin + 0.9 * wires)))
                }
                return Kit.norm(x)
            }
            for k in 0...7 { snares.append(snare(pow(2, Double(k) / 12))) }
            // falls from 2.5 x 46 Hz onto it
            var ph = 0.0
            var b = [Float](repeating: 0, count: Int(1.8 * sr))
            for i in b.indices {
                let t = Double(i) / sr
                ph += tau * 46 * (1 + 1.5 * exp(-t / 0.07)) / sr
                b[i] = Float(tanh(1.5 * sin(ph)) * exp(-t / 0.5) * min(1, t / 0.002))
            }
            boom = Kit.norm(b)
            func crash(_ seed: UInt32) -> [Float] {
                var rnd = Noise(seed), hp = Pole(3000, sr), lp = Pole(11000, sr)
                var x = [Float](repeating: 0, count: Int(2 * sr))
                for i in x.indices {
                    let t = Double(i) / sr
                    let env: Double = exp(-t / 0.5) * min(1, t / 0.002)
                    x[i] = Float(lp.low(hp.high(rnd.next() * env)))
                }
                return Kit.norm(x)
            }
            crashL = crash(11)
            crashR = crash(12)
        }

        /** noise through a band-pass that climbs from 350 Hz to 9 kHz */
        static func rise(_ n: Int, sr: Double, seed: UInt32) -> [Float] {
            var rnd = Noise(seed)
            var x = [Float](repeating: 0, count: max(1, n))
            var s1 = 0.0, s2 = 0.0, g = 0.0
            let k = 1 / 1.6
            for i in 0..<n {
                if i % 32 == 0 { g = tan(Double.pi * min(350 * pow(26, Double(i) / Double(n)), sr * 0.45) / sr) }
                let h: Double = (rnd.next() - (k + g) * s1 - s2) / (1 + g * (g + k))
                let b: Double = g * h + s1
                let l: Double = g * b + s2
                s1 = g * h + b
                s2 = g * b + l
                x[i] = Float(b * k)
            }
            return x
        }

        /** peak 1, the last 400 samples fade out */
        static func norm(_ x: [Float]) -> [Float] {
            var m: Float = 1e-6
            for v in x { m = max(m, abs(v)) }
            let n = x.count
            return x.indices.map { x[$0] / m * min(1, Float(n - $0) / 400) }
        }
    }

    /** repeatable random numbers (-1 … 1): a drop always sounds the same */
    private struct Noise {
        private var s: UInt32
        init(_ seed: UInt32) { s = seed &* 2654435761 | 1 }
        mutating func next() -> Double {
            s ^= s << 13
            s ^= s >> 17
            s ^= s << 5
            return Double(s) / Double(UInt32.max) * 2 - 1
        }
    }

    /** two one-pole low-passes in a row, or what they leave over */
    private struct Pole {
        private let a: Double
        private var y1 = 0.0, y2 = 0.0
        init(_ hz: Double, _ sr: Double) { a = 1 - exp(-2 * Double.pi * hz / sr) }
        mutating func low(_ x: Double) -> Double {
            y1 += (x - y1) * a
            y2 += (y1 - y2) * a
            return y2
        }
        mutating func high(_ x: Double) -> Double {
            y1 += (x - y1) * a
            let u = x - y1
            y2 += (u - y2) * a
            return u - y2
        }
    }
}
