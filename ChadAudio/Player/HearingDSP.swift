import Foundation
import AVFoundation
import AudioToolbox

// Hearing profile: what the hearing test found, the curve made from it, and the effect that applies it
// to the whole mix – with its own curve for each ear (AVAudioUnitEQ can't do that).

/** the result of the hearing test for one pair of headphones */
struct HearingProfile: Codable, Equatable {
    /** test tones (Hz) */
    static let freqs: [Double] = [250, 500, 1000, 2000, 3000, 4000, 6000, 8000]
    /** what a young, healthy ear needs at each tone compared with 1 kHz (dB), on typical headphones */
    static let normal: [Double] = [11.5, 4, 0, 0, -2, 2.5, 8, 10.5]

    var device: String
    var date: Date
    /** quietest level heard (dB full scale) per test tone */
    var left: [Double]
    var right: [Double]
    /** taste, from the comparison with music (dB) */
    var bass: Double = 0
    var treble: Double = 0

    /** how much more (+) or less (−) level this ear needs than the better ear's middle range */
    var loss: (l: [Double], r: [Double]) {
        let l = zip(left, HearingProfile.normal).map { $0 - $1 }
        let r = zip(right, HearingProfile.normal).map { $0 - $1 }
        let ml = (l[1] + l[2] + l[3]) / 3, mr = (r[1] + r[2] + r[3]) / 3
        let base = min(ml, mr)
        return (l.map { $0 - base }, r.map { $0 - base })
    }

    /** the correction per test tone (dB): half of what is missing, small differences are left alone */
    static func correction(_ loss: [Double], strength: Double) -> [Double] {
        let n = loss.count
        return (0..<n).map { i -> Double in
            let a = loss[max(0, i - 1)], b = loss[min(n - 1, i + 1)]
            let x = loss[i] * 0.6 + (a + b) * 0.2
            var g = 0.0
            if x > 1.5 { g = (x - 1.5) * 0.5 } else if x < -1.5 { g = (x + 1.5) * 0.35 }
            // the lowest tone also measures the room and the fit of the headphones
            let top = i == 0 ? 3.0 : 9.0
            return max(-4, min(top, g)) * strength
        }
    }

    struct Curve { var l: [Double]; var r: [Double]; var pre: Double }

    /** band gains for both ears and a level trim, so switching it on is not louder or quieter */
    func curve(strength: Double) -> Curve {
        let x = loss
        let l = HearBands.fit(HearingProfile.correction(x.l, strength: strength)) + [bass, treble]
        let r = HearBands.fit(HearingProfile.correction(x.r, strength: strength)) + [bass, treble]
        var sum = 0.0, all = 0.0
        for (i, f) in HearBands.musicF.enumerated() {
            let w = pow(10, HearBands.musicDb[i] / 10)
            let pl = pow(10, HearBands.response(l, f) / 10)
            let pr = pow(10, HearBands.response(r, f) / 10)
            sum += w * (pl + pr) / 2
            all += w
        }
        let pre = -10 * log10(sum / all)
        return Curve(l: l, r: r, pre: max(-10, min(3, pre)))
    }
}

/** the filters: 8 for the test tones, then bass and treble */
enum HearBands {
    static let count = 10
    static let f: [Double] = [300, 500, 1000, 2000, 3000, 4000, 6000, 7200, 110, 7500]
    static let q: [Double] = [0, 1.1, 1.2, 1.6, 2.4, 2.2, 2.2, 0, 0, 0]
    /** −1 low shelf, 0 bell, 1 high shelf */
    static let kind: [Int] = [-1, 0, 0, 0, 0, 0, 0, 1, -1, 1]

    /** how loud music typically is per third octave, as heard (dB) */
    static let musicF: [Double] = [63, 100, 160, 250, 400, 630, 1000, 1600, 2500, 4000, 6300, 10000]
    static let musicDb: [Double] = [-2, -1, -2, -4, -5, -6, -7.5, -7.5, -8, -9.5, -12.5, -16]

    /** RBJ biquad: b0 b1 b2 a1 a2 */
    static func coef(_ i: Int, _ gain: Double, _ sr: Double, _ o: UnsafeMutablePointer<Double>) {
        let A = pow(10, gain / 40)
        let w = 2 * Double.pi * f[i] / sr
        let c = cos(w), s = sin(w)
        if kind[i] == 0 {
            let al = s / (2 * q[i])
            let a0 = 1 + al / A
            o[0] = (1 + al * A) / a0
            o[1] = -2 * c / a0
            o[2] = (1 - al * A) / a0
            o[3] = o[1]
            o[4] = (1 - al / A) / a0
            return
        }
        let k = Double(kind[i])
        let slope: Double = (A + 1 / A) * 0.25 + 2 // shelf slope 0.8
        let al = s / 2 * slope.squareRoot()
        let r = 2 * A.squareRoot() * al
        let p = A + 1, m = A - 1
        let a0 = p - k * m * c + r
        o[0] = A * (p + k * m * c + r) / a0
        o[1] = -2 * k * A * (m + k * p * c) / a0
        o[2] = A * (p + k * m * c - r) / a0
        o[3] = 2 * k * (m - k * p * c) / a0
        o[4] = (p - k * m * c - r) / a0
    }

    /** response of the filters at one frequency (dB) */
    static func response(_ g: [Double], _ hz: Double, sr: Double = 44100) -> Double {
        let o = UnsafeMutablePointer<Double>.allocate(capacity: 5)
        defer { o.deallocate() }
        let w = 2 * Double.pi * hz / sr
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        var db = 0.0
        for i in 0..<g.count where g[i] != 0 {
            coef(i, g[i], sr, o)
            let br = o[0] + o[1] * c1 + o[2] * c2, bi = o[1] * s1 + o[2] * s2
            let ar = 1 + o[3] * c1 + o[4] * c2, ai = o[3] * s1 + o[4] * s2
            db += 10 * log10((br * br + bi * bi) / (ar * ar + ai * ai))
        }
        return db
    }

    /** neighbouring filters overlap: find the gains that together give exactly the wanted curve */
    static func fit(_ want: [Double]) -> [Double] {
        if !want.contains(where: { abs($0) > 0.05 }) { return want.map { _ in 0 } }
        var g = want
        for _ in 0..<12 {
            let now = HearingProfile.freqs.map { response(g, $0) }
            for i in 0..<g.count { g[i] = max(-14, min(14, g[i] + 0.7 * (want[i] - now[i]))) }
        }
        return g
    }
}

/** the sample loop; raw pointers only, nothing is allocated on the audio thread */
final class HearDSP {
    /** wanted gains (dB): left bands, right bands, level – written by the main thread, every Float on its own */
    let want = UnsafeMutablePointer<Float>.allocate(capacity: 2 * HearBands.count + 1)
    /** 1 = the limiter may work (profile on, or a riser on top of the song) */
    let guardOn = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    private let total = 2 * HearBands.count + 1
    private let now = UnsafeMutablePointer<Float>.allocate(capacity: 2 * HearBands.count + 1)
    private let co = UnsafeMutablePointer<Double>.allocate(capacity: 2 * HearBands.count * 5)
    private let z = UnsafeMutablePointer<Double>.allocate(capacity: 2 * HearBands.count * 2)
    private var sr: Double = 44100
    private var level: Float = 1
    private var flat = true
    // limiter (looks 64 samples = 1.5 ms ahead)
    private static let look = 64
    private let dl = UnsafeMutablePointer<Float>.allocate(capacity: 128)
    private var dp = 0
    private var g: Float = 1, tgt: Float = 1, slope: Float = 0
    private var hold = 0

    init() {
        want.initialize(repeating: 0, count: total)
        now.initialize(repeating: 0, count: total)
        guardOn.initialize(to: 0)
        co.initialize(repeating: 0, count: 2 * HearBands.count * 5)
        z.initialize(repeating: 0, count: 2 * HearBands.count * 2)
        dl.initialize(repeating: 0, count: 128)
    }
    deinit { want.deallocate(); now.deallocate(); guardOn.deallocate(); co.deallocate(); z.deallocate(); dl.deallocate() }

    func prepare(sampleRate: Double) {
        sr = sampleRate
        now.update(from: want, count: total)
        z.update(repeating: 0, count: 2 * HearBands.count * 2)
        dl.update(repeating: 0, count: 128)
        dp = 0; g = 1; tgt = 1; slope = 0; hold = 0
        coefs()
    }

    private func coefs() {
        flat = true
        for i in 0..<(2 * HearBands.count) {
            if now[i] != 0 { flat = false }
            HearBands.coef(i % HearBands.count, Double(now[i]), sr, co + i * 5)
        }
        level = powf(10, now[total - 1] / 20)
    }

    /** gains glide to their new values (≈ 60 ms), so nothing jumps */
    private func glide(_ frames: Int) {
        var moving = false
        let k = 1 - expf(-Float(frames) / Float(0.06 * sr))
        for i in 0..<total where now[i] != want[i] {
            moving = true
            let d = want[i] - now[i]
            now[i] = abs(d) < 0.01 ? want[i] : now[i] + d * k
        }
        if moving { coefs() }
    }

    func process(_ abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard list.count > 1, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
              let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        var at = 0
        while at < frames {
            let n = min(128, frames - at)
            glide(n)
            if !flat {
                filter(l + at, n, 0)
                filter(r + at, n, 1)
            }
            if level != 1 { for i in at..<(at + n) { l[i] *= level; r[i] *= level } }
            at += n
        }
        limit(l, r, frames)
    }

    private func filter(_ p: UnsafeMutablePointer<Float>, _ n: Int, _ ch: Int) {
        for b in 0..<HearBands.count {
            let k = ch * HearBands.count + b
            let c = co + k * 5, s = z + k * 2
            let b0 = c[0], b1 = c[1], b2 = c[2], a1 = c[3], a2 = c[4]
            var z1 = s[0], z2 = s[1]
            for i in 0..<n {
                let x = Double(p[i])
                let y = b0 * x + z1
                z1 = b1 * x - a1 * y + z2
                z2 = b2 * x - a2 * y
                p[i] = Float(y)
            }
            s[0] = z1; s[1] = z2
        }
    }

    /** only turns down peaks that would clip */
    private func limit(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ frames: Int) {
        let L = HearDSP.look
        let on = guardOn.pointee > 0.5
        let ceil: Float = 0.97
        let rel = 1 - expf(-1 / Float(0.12 * sr))
        for i in 0..<frames {
            let a = max(abs(l[i]), abs(r[i]))
            if on && a > ceil {
                let need = ceil / a
                hold = L + 1
                if need < tgt { tgt = need }
                if need < g { slope = min(slope, (need - g) / Float(L)) }
            }
            if g > tgt { g = max(tgt, g + slope) }
            if g <= tgt { slope = 0 }
            if hold > 0 { hold -= 1 } else if g < 1 {
                tgt = 1
                g = g > 0.9999 ? 1 : g + (1 - g) * rel
            }
            let ol = dl[dp], or = dl[L + dp]
            dl[dp] = l[i]; dl[L + dp] = r[i]
            dp += 1; if dp == L { dp = 0 }
            l[i] = ol * g; r[i] = or * g
        }
    }
}

/** the effect node at the very end of the mix */
final class HearUnit: AUAudioUnit {
    static let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                componentSubType: 0x68656172, // "hear"
                                                componentManufacturer: 0x43686164, // "Chad"
                                                componentFlags: 0, componentFlagsMask: 0)
    private static var registered = false
    static func register() {
        if registered { return }
        registered = true
        AUAudioUnit.registerSubclass(HearUnit.self, as: desc, name: "Chad: Hearing", version: 1)
    }

    let dsp = HearDSP()
    private var inBus: AUAudioUnitBus!
    private var outBus: AUAudioUnitBus!
    private var inArr: AUAudioUnitBusArray!
    private var outArr: AUAudioUnitBusArray!

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        inBus = try AUAudioUnitBus(format: fmt)
        outBus = try AUAudioUnitBus(format: fmt)
        inBus.maximumChannelCount = 2
        outBus.maximumChannelCount = 2
        inArr = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inBus])
        outArr = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outBus])
        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inArr }
    override var outputBusses: AUAudioUnitBusArray { outArr }
    override var canProcessInPlace: Bool { true }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        dsp.prepare(sampleRate: outBus.format.sampleRate > 0 ? outBus.format.sampleRate : 44100)
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let dsp = self.dsp
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pull = pullInputBlock else { return kAudioUnitErr_NoConnection }
            var flags = AudioUnitRenderActionFlags()
            let err = pull(&flags, timestamp, frameCount, 0, outputData)
            if err != noErr { return err }
            dsp.process(outputData, frames: Int(frameCount))
            return noErr
        }
    }
}
