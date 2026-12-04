import Foundation

// The crash after the riser: a cymbal and a short deep hit, exactly on the beat the new song takes over.
// Made live like the riser; raw pointers only, nothing is allocated on the audio thread.

final class CrashDSP {
    /** written by the main thread: when it hits (host time of the device clock; 0 = not planned, 1 = right now) */
    let at = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    /** written by the main thread: 0 level, 1 cut (1 = fade out now) */
    let p = UnsafeMutablePointer<Float>.allocate(capacity: 2)

    private static let tones: [Float] = [2417, 3163, 4271, 5387, 6793, 8117]
    private static let spread: [Float] = [0, 0.0013, 0.0026, 0, 0.0013, 0.0026]
    private let ph = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    private let inc = UnsafeMutablePointer<Float>.allocate(capacity: 12)
    private let s = UnsafeMutablePointer<Float>.allocate(capacity: 8)   // high-pass L R, low-pass L R
    private let c = UnsafeMutablePointer<Float>.allocate(capacity: 8)   // a1 a2 a3 k for both
    private var seed: UInt32 = 0x1F12_3BB5
    private var t = -1                                                  // samples since the hit, -1 = silent
    private var fast: Float = 0, slow: Float = 0, deep: Float = 0, fall: Float = 0, deepPh: Float = 0
    private var gain: Float = 0, fade: Float = 1
    private let sr: Float = 44100

    init() {
        at.initialize(to: 0)
        p.initialize(repeating: 0, count: 2)
        s.initialize(repeating: 0, count: 8)
        c.initialize(repeating: 0, count: 8)
        ph.initialize(repeating: 0, count: 12)
        inc.initialize(repeating: 0, count: 12)
        for ch in 0..<2 {
            for j in 0..<6 {
                let side: Float = ch == 0 ? -1 : 1
                inc[ch * 6 + j] = CrashDSP.tones[j] * (1 + side * CrashDSP.spread[j]) / 44100
            }
        }
    }
    deinit { at.deallocate(); p.deallocate(); s.deallocate(); c.deallocate(); ph.deallocate(); inc.deallocate() }

    private func tune(_ k: Int, _ hz: Float) {
        let g = tanf(Float.pi * min(hz, sr * 0.45) / sr)
        let res: Float = 1 / 0.7
        let a1 = 1 / (1 + g * (g + res))
        c[k] = a1; c[k + 1] = g * a1; c[k + 2] = g * g * a1; c[k + 3] = res
    }

    private func hit() {
        t = 0
        fast = 1; slow = 1; deep = 1; fall = 1; deepPh = 0
        gain = p[0]; fade = 1
        s.update(repeating: 0, count: 8)
        for i in 0..<12 { ph[i] = Float(i) * 0.137 }
    }

    /** adds the crash to what is already in the buffer; false = nothing to hear */
    func render(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, host: UInt64, hostPerSample: Double) -> Bool {
        var from = 0
        let due = at.pointee
        if due != 0 {
            var off = 0
            if due > 1 {
                // without a clock the main thread sets it to "now" once the moment is there
                off = host == 0 ? n : due <= host ? 0 : Int(min(1e9, Double(due - host) / hostPerSample))
            }
            if off < n {
                at.pointee = 0
                if t >= 0 { add(l, r, 0, off) }
                hit()
                from = off
            }
        }
        guard t >= 0 else { return false }
        add(l, r, from, n)
        return true
    }

    private func add(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ a: Int, _ b: Int) {
        guard b > a else { return }
        let kFast = expf(-1 / (0.06 * sr)), kSlow = expf(-1 / (1.05 * sr))
        let kDeep = expf(-1 / (0.17 * sr)), kFall = expf(-1 / (0.035 * sr))
        let kFade = expf(-1 / (0.03 * sr))
        let cut = p[1] > 0.5
        for i in a..<b {
            if t % 16 == 0 {
                let x = Float(t) / sr
                tune(0, 1500 + 1700 * (1 - expf(-x / 0.5)))
                tune(4, 4800 + 12000 * expf(-x / 0.8))
            }
            fast *= kFast; slow *= kSlow; deep *= kDeep; fall *= kFall
            if cut { fade *= kFade }
            let env = (0.5 * fast + 0.5 * slow) * min(1, Float(t) / 53)
            deepPh += (42 + 95 * fall) / sr
            if deepPh >= 1 { deepPh -= 1 }
            let low = sinf(2 * Float.pi * deepPh) * deep * min(1, Float(t) / 88) * 0.34
            let g = gain * fade
            l[i] += g * (voice(0) * env + low)
            r[i] += g * (voice(1) * env + low)
            t += 1
        }
        if t > Int(sr * 7) || fade < 1e-4 { t = -1 }
    }

    /** one ear of the cymbal: noise and six clashing tones, opened and closed by two filters */
    private func voice(_ ch: Int) -> Float {
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
        let noise = Float(seed) / 2_147_483_648 - 1
        var metal: Float = 0
        for j in (ch * 6)..<(ch * 6 + 6) {
            var q = ph[j] + inc[j]
            if q >= 1 { q -= 1 }
            ph[j] = q
            metal += q < 0.5 ? 1 : -1
        }
        let x = noise * 0.8 + metal * 0.058
        let z = ch * 2
        let v3 = x - s[z + 1]
        let v1 = c[0] * s[z] + c[1] * v3
        let v2 = s[z + 1] + c[1] * s[z] + c[2] * v3
        s[z] = 2 * v1 - s[z]; s[z + 1] = 2 * v2 - s[z + 1]
        let high = x - c[3] * v1 - v2
        let y = 4 + z
        let w3 = high - s[y + 1]
        let w1 = c[4] * s[y] + c[5] * w3
        let w2 = s[y + 1] + c[5] * s[y] + c[6] * w3
        s[y] = 2 * w1 - s[y]; s[y + 1] = 2 * w2 - s[y + 1]
        return w2
    }
}
