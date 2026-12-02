import Foundation
import AVFoundation
import AudioToolbox

// The distortion switch: the "TikTok" sound, rebuilt from a real distorted clip (same as the desktop app).
//   full-band soft clip per channel: tanh(+15 dB · x), 4× oversampled (97-tap Kaiser FIR up and down,
//   cut-off 18.5 kHz), then +3 dB air above 7 kHz (RBJ high shelf); a slow make-up gain (≈1.5 s RMS) holds it at the
//   loudness of the undistorted song, so it is dense like the clip but not louder (TikTok turned it down too).
// On / off crossfades dry ↔ distorted over ~20 ms. The dry path is delayed by the wet path's latency
// (24 samples, 0.5 ms), so the crossfade never combs.
// It runs as an in-process AUAudioUnit (registered once), so AVAudioEngine can use it like any effect node.

private func fourCC(_ s: String) -> FourCharCode {
    s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
}

/** the sample loop and its state; raw pointers only, nothing is allocated on the audio thread */
final class TikDistDSP {
    static let taps = 97
    static let latency = 24 // (taps − 1) / 2 at 4× for the up and the down filter = 2 · 12 base samples
    static let drive: Float = powf(10, 15 / 20)

    /** 0 = off, 1 = on – written by the main thread, read by the render thread (a whole Float) */
    let target = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    private let h = UnsafeMutablePointer<Float>.allocate(capacity: TikDistDSP.taps)
    private let upLen = (TikDistDSP.taps + 3) / 4 // 25 input samples feed one up-sampled sample
    // per channel (2): input history (doubled for contiguous reads), 4×-rate history (doubled), dry delay
    private let xh: UnsafeMutablePointer<Float>
    private let sh: UnsafeMutablePointer<Float>
    private let dl: UnsafeMutablePointer<Float>
    // read positions per channel: input history 0–1, 4× history 2–3, dry delay 4–5
    private let pos = UnsafeMutablePointer<Int>.allocate(capacity: 6)
    // high shelf: coefficients + state (x1, x2, y1, y2 per channel)
    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private let bq = UnsafeMutablePointer<Float>.allocate(capacity: 8)
    private var g: Float = 0
    private var gStep: Float = 0.001
    // loudness match: slow RMS of the input and of the distorted signal (both channels), make-up gain = their ratio
    private var envIn: Float = 0, envWet: Float = 0, mk: Float = 0.5, mkTarget: Float = 0.5
    private var sr: Float = 44100

    init() {
        target.pointee = 0
        pos.initialize(repeating: 0, count: 6)
        bq.initialize(repeating: 0, count: 8)
        xh = .allocate(capacity: 2 * 2 * upLen); xh.initialize(repeating: 0, count: 2 * 2 * upLen)
        sh = .allocate(capacity: 2 * 2 * TikDistDSP.taps); sh.initialize(repeating: 0, count: 2 * 2 * TikDistDSP.taps)
        dl = .allocate(capacity: 2 * TikDistDSP.latency); dl.initialize(repeating: 0, count: 2 * TikDistDSP.latency)
        // windowed sinc (Kaiser β 8), cut-off 0.105 cycles per sample at the 4× rate, DC gain 1
        let n = TikDistDSP.taps, m = Double(n - 1) / 2, fc = 0.105, beta = 8.0
        func i0(_ x: Double) -> Double {
            var s = 1.0, t = 1.0, k = 1.0
            while t > 1e-12 * s { t *= (x / (2 * k)) * (x / (2 * k)); s += t; k += 1 }
            return s
        }
        var sum = 0.0
        var tmp = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let d = Double(i) - m
            let sinc = d == 0 ? 2 * fc : sin(2 * .pi * fc * d) / (.pi * d)
            let r = Double(i) / Double(n - 1) * 2 - 1
            tmp[i] = sinc * i0(beta * (1 - r * r).squareRoot()) / i0(beta)
            sum += tmp[i]
        }
        for i in 0..<n { h[i] = Float(tmp[i] / sum) }
        prepare(sampleRate: 44100)
    }

    deinit {
        target.deallocate(); pos.deallocate(); bq.deallocate(); h.deallocate(); xh.deallocate(); sh.deallocate(); dl.deallocate()
    }

    func prepare(sampleRate sr: Double) {
        // RBJ high shelf, 7 kHz, +3 dB, slope 1
        let A = pow(10, 3.0 / 40), w = 2 * Double.pi * 7000 / sr, c = cos(w)
        let al = sin(w) / 2 * 2.0.squareRoot(), sA = 2 * A.squareRoot() * al
        let a0 = (A + 1) - (A - 1) * c + sA
        b0 = Float(A * ((A + 1) + (A - 1) * c + sA) / a0)
        b1 = Float(-2 * A * ((A - 1) + (A + 1) * c) / a0)
        b2 = Float(A * ((A + 1) + (A - 1) * c - sA) / a0)
        a1 = Float(2 * ((A - 1) - (A + 1) * c) / a0)
        a2 = Float(((A + 1) - (A - 1) * c - sA) / a0)
        gStep = Float(1 - exp(-1 / (0.02 * sr)))
        self.sr = Float(sr)
        reset()
    }

    func reset() {
        xh.update(repeating: 0, count: 2 * 2 * upLen)
        sh.update(repeating: 0, count: 2 * 2 * TikDistDSP.taps)
        dl.update(repeating: 0, count: 2 * TikDistDSP.latency)
        pos.update(repeating: 0, count: 6)
        bq.update(repeating: 0, count: 8)
    }

    /** in place on the (non-interleaved float) buffers */
    func process(_ abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        let chans = min(2, list.count)
        let tgt = target.pointee > 0.5 ? Float(1) : 0
        // off and settled: only the dry delay and the input history run, so switching on never jumps
        let wetOn = !(tgt == 0 && g < 1e-5)
        if !wetOn { g = 0 }
        if wetOn && g == 0 {
            // switching on: no stale distorted samples from the last time, the level match starts fresh
            sh.update(repeating: 0, count: 2 * 2 * TikDistDSP.taps)
            bq.update(repeating: 0, count: 8)
            envIn = 0; envWet = 0; mk = 0.5; mkTarget = 0.5
        }
        var sumIn: Float = 0, sumWet: Float = 0
        let mkStep = Float(1 - exp(-1 / (0.1 * Double(sr)))) // the gain itself glides (0.1 s)
        var mkEnd = mk
        let N = TikDistDSP.taps, U = upLen, L = TikDistDSP.latency
        let drive = TikDistDSP.drive
        var gEnd = g
        for c in 0..<chans {
            guard let p = list[c].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let xb = xh + c * 2 * U, sb = sh + c * 2 * N, db = dl + c * L
            var xp = pos[c], sp = pos[2 + c], dp = pos[4 + c]
            var x1 = bq[c * 4], x2 = bq[c * 4 + 1], y1 = bq[c * 4 + 2], y2 = bq[c * 4 + 3]
            var gg = g
            var m = mk
            for i in 0..<frames {
                let x = p[i]
                // input history, newest first: write at xp and xp + U, read xb[xp ..< xp + U]
                xp = xp == 0 ? U - 1 : xp - 1
                xb[xp] = x; xb[xp + U] = x
                // dry, delayed to line up with the wet path
                let dry = db[dp]
                db[dp] = x
                dp += 1; if dp == L { dp = 0 }
                if !wetOn { p[i] = dry; continue }
                var v: Float = 0
                for ph in 0..<4 {
                    // up-sampled sample of phase ph: Σ h[4j + ph] · 4 · x[m − j]
                    var u: Float = 0
                    var j = 0, k = ph
                    while k < N { u += h[k] * xb[xp + j]; j += 1; k += 4 }
                    let s = tanhf(u * 4 * drive)
                    sp = sp == 0 ? N - 1 : sp - 1
                    sb[sp] = s; sb[sp + N] = s
                    if ph == 0 {
                        // down: Σ h[k] · s[n − k] at the phase-0 instant (keeps the latency a whole 24 samples)
                        var acc: Float = 0
                        for k2 in 0..<N { acc += h[k2] * sb[sp + k2] }
                        v = acc
                    }
                }
                // air shelf
                let y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = v; y2 = y1; y1 = y
                sumIn += x * x
                sumWet += y * y
                m += (mkTarget - m) * mkStep
                gg += (tgt - gg) * gStep
                p[i] = dry * (1 - gg) + y * m * gg
            }
            mkEnd = m
            pos[c] = xp; pos[2 + c] = sp; pos[4 + c] = dp
            bq[c * 4] = x1; bq[c * 4 + 1] = x2; bq[c * 4 + 2] = y1; bq[c * 4 + 3] = y2
            gEnd = gg
        }
        g = gEnd
        mk = mkEnd
        // level match, once per block: slow RMS (≈1.5 s) of input and distorted signal → make-up gain
        if wetOn && frames > 0 && sumWet > 1e-9 * Float(frames) {
            let n = Float(frames * max(1, chans))
            let ei = sumIn / n, ew = sumWet / n
            if envWet == 0 { envIn = ei; envWet = ew } else {
                let k = 1 - expf(-Float(frames) / (1.5 * sr))
                envIn += (ei - envIn) * k
                envWet += (ew - envWet) * k
            }
            mkTarget = max(0.05, min(2, (envIn / envWet).squareRoot()))
        }
    }
}

/** the effect node: AVAudioEngine pulls the song through `TikDistDSP.process` */
final class TikDistUnit: AUAudioUnit {
    static let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                componentSubType: fourCC("tkds"),
                                                componentManufacturer: fourCC("Chad"),
                                                componentFlags: 0, componentFlagsMask: 0)
    private static var registered = false
    static func register() {
        if registered { return }
        registered = true
        AUAudioUnit.registerSubclass(TikDistUnit.self, as: desc, name: "Chad: Distortion", version: 1)
    }

    let dsp = TikDistDSP()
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
            // in place: the input lands in the output buffers (or they point at the input's), then we shape it
            let err = pull(&flags, timestamp, frameCount, 0, outputData)
            if err != noErr { return err }
            dsp.process(outputData, frames: Int(frameCount))
            return noErr
        }
    }
}
