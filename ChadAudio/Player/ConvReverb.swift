import Foundation
import AVFoundation
import Accelerate

// The reverb of Slowed + Reverb, 1:1 like the desktop: the measured reference hall (reverb-ir.bin, true stereo,
// ≈ 3 s, no filters) convolved with the song. Partitioned FFT convolution in two sizes so it stays cheap:
//   • the first 256 samples of the hall are silent (its pre-delay) → they are left out and pay for the 256-sample
//     block, so the hall comes exactly on time (no latency on the wet path)
//   • head (the next 4096 samples): blocks of 256 · tail (the rest, ≈ 3 s): blocks of 2048, delayed into place
// File: 'CRIR' | u32 rate | u32 n | f32 scale | i16 LL, LR, RL, RR (LR = left in → right out)

private func rvCC(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }

/** one uniformly partitioned overlap-save convolver (block B, FFT 2B) over all four paths */
private final class RvSeg {
    let B: Int
    let P: Int
    /** where its output lands, counted from the input block */
    let delay: Int
    private let fwd: vDSP_DFT_Setup
    private let inv: vDSP_DFT_Setup
    // spectra (packed real FFT: [0] holds DC (re) and Nyquist (im)), B values each
    private let hr: UnsafeMutablePointer<Float>, hi: UnsafeMutablePointer<Float>  // 4 paths × P
    private let xr: UnsafeMutablePointer<Float>, xi: UnsafeMutablePointer<Float>  // 2 inputs × P (delay line)
    private let fe: UnsafeMutablePointer<Float>, fo: UnsafeMutablePointer<Float>  // time frame, even / odd samples
    private let ar: UnsafeMutablePointer<Float>, ai: UnsafeMutablePointer<Float>
    private var head = 0
    private var norm: Float = 1

    /** ir: 4 paths, each `len` samples; this segment takes [from, from + P·B) */
    init?(B: Int, from: Int, count: Int, delay: Int, ir: [[Float]]) {
        guard count > 0,
              let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(2 * B), .FORWARD),
              let i = vDSP_DFT_zrop_CreateSetup(f, vDSP_Length(2 * B), .INVERSE) else { return nil }
        self.B = B
        self.P = (count + B - 1) / B
        self.delay = delay
        fwd = f
        inv = i
        let hN = 4 * P * B
        let xN = 2 * P * B
        hr = .allocate(capacity: hN); hi = .allocate(capacity: hN)
        xr = .allocate(capacity: xN); xi = .allocate(capacity: xN)
        fe = .allocate(capacity: B); fo = .allocate(capacity: B)
        ar = .allocate(capacity: B); ai = .allocate(capacity: B)
        hr.initialize(repeating: 0, count: hN); hi.initialize(repeating: 0, count: hN)
        xr.initialize(repeating: 0, count: xN); xi.initialize(repeating: 0, count: xN)
        fe.initialize(repeating: 0, count: B); fo.initialize(repeating: 0, count: B)
        ar.initialize(repeating: 0, count: B); ai.initialize(repeating: 0, count: B)
        // the FFT pair's own scale: a unit impulse through forward · forward · inverse
        fe[0] = 1
        vDSP_DFT_Execute(fwd, fe, fo, ar, ai)
        let dc: Float = ar[0] * ar[0]
        let ny: Float = ai[0] * ai[0]
        for k in 0..<B {
            let re: Float = ar[k] * ar[k] - ai[k] * ai[k]
            let im: Float = 2 * ar[k] * ai[k]
            ar[k] = re; ai[k] = im
        }
        ar[0] = dc; ai[0] = ny
        vDSP_DFT_Execute(inv, ar, ai, fe, fo)
        let k0: Float = fe[0]
        norm = abs(k0) > 1e-12 ? 1 / k0 : 0
        // the hall's partitions: [B samples, B zeros] → spectrum
        for p in 0..<4 {
            let h = ir[p]
            for j in 0..<P {
                for m in 0..<B { fe[m] = 0; fo[m] = 0 }
                for n in 0..<B {
                    let s = from + j * B + n
                    let v: Float = s < from + count && s < h.count ? h[s] : 0
                    if n & 1 == 0 { fe[n >> 1] = v } else { fo[n >> 1] = v }
                }
                let o = (p * P + j) * B
                vDSP_DFT_Execute(fwd, fe, fo, hr + o, hi + o)
            }
        }
    }

    deinit {
        vDSP_DFT_DestroySetup(fwd); vDSP_DFT_DestroySetup(inv)
        for p in [hr, hi, xr, xi, fe, fo, ar, ai] { p.deallocate() }
    }

    func clear() {
        let xN = 2 * P * B
        xr.update(repeating: 0, count: xN); xi.update(repeating: 0, count: xN)
        head = 0
    }

    /** the block that ends at input sample t: adds its output into the rings at [t − B + delay, t + delay) */
    func run(t: Int, inL: UnsafeMutablePointer<Float>, inR: UnsafeMutablePointer<Float>, imask: Int,
             outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>, omask: Int) {
        // 1. the last 2B input samples of each channel → spectrum in the delay line
        for c in 0..<2 {
            let src = c == 0 ? inL : inR
            let base = t - 2 * B
            for m in 0..<B {
                fe[m] = src[(base + 2 * m) & imask]
                fo[m] = src[(base + 2 * m + 1) & imask]
            }
            let o = (c * P + head) * B
            vDSP_DFT_Execute(fwd, fe, fo, xr + o, xi + o)
        }
        // 2. per output: Σ partitions Σ inputs X · H, back to time, the second half is the valid part
        for out in 0..<2 {
            ar.update(repeating: 0, count: B); ai.update(repeating: 0, count: B)
            var dc: Float = 0
            var ny: Float = 0
            var acc = DSPSplitComplex(realp: ar, imagp: ai)
            for j in 0..<P {
                let slot = (head - j + P) % P
                for c in 0..<2 {
                    // ConvolverNode order: 0 L→L, 1 L→R, 2 R→L, 3 R→R
                    let path = c == 0 ? (out == 0 ? 0 : 1) : (out == 0 ? 2 : 3)
                    let xo = (c * P + slot) * B
                    let ho = (path * P + j) * B
                    var x = DSPSplitComplex(realp: xr + xo, imagp: xi + xo)
                    var h = DSPSplitComplex(realp: hr + ho, imagp: hi + ho)
                    dc += xr[xo] * hr[ho]
                    ny += xi[xo] * hi[ho]
                    vDSP_zvma(&x, 1, &h, 1, &acc, 1, &acc, 1, vDSP_Length(B))
                }
            }
            ar[0] = dc; ai[0] = ny
            vDSP_DFT_Execute(inv, ar, ai, fe, fo)
            let dst = out == 0 ? outL : outR
            let start = t - B + delay
            for n in B..<(2 * B) {
                let v: Float = (n & 1 == 0 ? fe[n >> 1] : fo[n >> 1]) * norm
                dst[(start + n - B) & omask] += v
            }
        }
        head = (head + 1) % P
    }
}

final class RvDSP {
    static let B1 = 256, B2 = 2048, S = 4096
    /** 1 = running (set from the main thread; off → silence and a clean start next time) */
    let on = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var head: RvSeg?
    private var tail: RvSeg?
    private var ready = false
    private var wasOn = false
    private var t = 0
    private static let IN = 8192, OUT = 16384
    private let inL = UnsafeMutablePointer<Float>.allocate(capacity: RvDSP.IN)
    private let inR = UnsafeMutablePointer<Float>.allocate(capacity: RvDSP.IN)
    private let outL = UnsafeMutablePointer<Float>.allocate(capacity: RvDSP.OUT)
    private let outR = UnsafeMutablePointer<Float>.allocate(capacity: RvDSP.OUT)

    init() {
        on.initialize(to: 0)
        inL.initialize(repeating: 0, count: RvDSP.IN); inR.initialize(repeating: 0, count: RvDSP.IN)
        outL.initialize(repeating: 0, count: RvDSP.OUT); outR.initialize(repeating: 0, count: RvDSP.OUT)
    }

    /** loads the hall for this sample rate (the decks run at 44.1 kHz, the hall was measured there) */
    func prepare(sampleRate: Double) {
        if ready { return }
        guard let url = Bundle.main.url(forResource: "reverb-ir", withExtension: "bin"),
              let d = try? Data(contentsOf: url), d.count > 16 else { return }
        let rate = d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
        let n = Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) })
        let scale = d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: Float32.self) }
        guard abs(Double(rate) - sampleRate) < 1, d.count >= 16 + n * 8 else { return }
        var ir: [[Float]] = []
        d.withUnsafeBytes { raw in
            for p in 0..<4 {
                var a = [Float](repeating: 0, count: n)
                for i in 0..<n {
                    let v = raw.loadUnaligned(fromByteOffset: 16 + (p * n + i) * 2, as: Int16.self)
                    a[i] = Float(v) * scale
                }
                ir.append(a)
            }
        }
        let b1 = RvDSP.B1, s = RvDSP.S
        head = RvSeg(B: b1, from: b1, count: min(s, n - b1), delay: b1, ir: ir)
        tail = RvSeg(B: RvDSP.B2, from: b1 + s, count: n - b1 - s, delay: b1 + s, ir: ir)
        ready = head != nil && tail != nil
    }

    var isReady: Bool { ready }

    func reset() {
        inL.update(repeating: 0, count: RvDSP.IN); inR.update(repeating: 0, count: RvDSP.IN)
        outL.update(repeating: 0, count: RvDSP.OUT); outR.update(repeating: 0, count: RvDSP.OUT)
        head?.clear(); tail?.clear()
        t = 0
    }

    /** one sample through the hall (AI Enhance's Max concert hall); reset() first after a pause */
    @inline(__always) func step(_ xl: Float, _ xr: Float) -> (Float, Float) {
        guard let hs = head, let ts = tail else { return (0, 0) }
        let im = RvDSP.IN - 1, om = RvDSP.OUT - 1
        if t > 0 && t % RvDSP.B1 == 0 { hs.run(t: t, inL: inL, inR: inR, imask: im, outL: outL, outR: outR, omask: om) }
        if t > 0 && t % RvDSP.B2 == 0 { ts.run(t: t, inL: inL, inR: inR, imask: im, outL: outL, outR: outR, omask: om) }
        let k = t & om
        let yl = outL[k], yr = outR[k]
        outL[k] = 0; outR[k] = 0
        inL[t & im] = xl; inR[t & im] = xr
        t += 1
        return (yl, yr)
    }

    func process(_ abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard list.count > 0, let pl = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let pr = list.count > 1 ? (list[1].mData?.assumingMemoryBound(to: Float.self) ?? pl) : pl
        let running = on.pointee > 0.5 && ready
        if !running {
            wasOn = false
            for i in 0..<frames { pl[i] = 0; pr[i] = 0 }
            return
        }
        if !wasOn { reset(); wasOn = true }
        guard let hs = head, let ts = tail else { return }
        let im = RvDSP.IN - 1, om = RvDSP.OUT - 1
        for i in 0..<frames {
            if t > 0 && t % RvDSP.B1 == 0 { hs.run(t: t, inL: inL, inR: inR, imask: im, outL: outL, outR: outR, omask: om) }
            if t > 0 && t % RvDSP.B2 == 0 { ts.run(t: t, inL: inL, inR: inR, imask: im, outL: outL, outR: outR, omask: om) }
            let k = t & om
            let yl = outL[k], yr = outR[k]
            outL[k] = 0; outR[k] = 0
            inL[t & im] = pl[i]; inR[t & im] = pr[i]
            pl[i] = yl; pr[i] = yr
            t += 1
        }
    }
}

final class RvUnit: AUAudioUnit {
    static let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: rvCC("rvb1"),
                                                componentManufacturer: rvCC("Chad"), componentFlags: 0, componentFlagsMask: 0)
    private static var registered = false
    static func register() {
        if registered { return }
        registered = true
        AUAudioUnit.registerSubclass(RvUnit.self, as: desc, name: "Chad: Reverb", version: 1)
    }

    let dsp = RvDSP()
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
