import Foundation
import AVFoundation
import AudioToolbox
import Accelerate
import JavaScriptCore

// AI Enhance – port of the desktop's Chad Enhance (electron/preload.cjs "buildEnhance" + src/lib/enhance/core.ts).
// Per deck, right after the EQ:
//   in ─┬→ dry delay (6 ms) ───────────────────────────────────────────────────────────────┬→ out (crossfade 80 ms)
//       └→ EQ 10 bands → 3 notches = core ─→ M/S (side: HP + high shelf "width") ─┐        │
//                                     core → bass harmonics (|x| of 30–120 Hz)  ───┼→ Σ → loudness match → limiter → wet
//                                     core → exciter (|x| above 3.2 kHz)        ───┤
//                                     core → bandwidth extension (|x| of fc/2–fc) ─┘
// Every 0.5 s the sound before and after the chain is measured (same maths as the desktop frame) and fed to the
// desktop's decision engine itself (core.ts, run in JavaScriptCore, see EnhanceCore.swift); its answer sets the chain.
// Filters use WebAudio's biquad formulas, so every band sits exactly where it sits on the desktop.

private func enhCC(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }

/** WebAudio BiquadFilterNode coefficients (Audio EQ Cookbook as the Web Audio spec writes it) */
enum WABiquad {
    enum Kind { case peaking, highshelf, lowpass, highpass }
    /** → b0, b1, b2, a1, a2 (normalised); q: linear for peaking, dB for low/high-pass, unused for the shelf (S = 1) */
    static func coefs(_ k: Kind, f: Double, q: Double, gain: Double, sr: Double) -> (Double, Double, Double, Double, Double) {
        let w0 = Double.pi * max(1e-6, min(f, sr / 2 * 0.9999)) / (sr / 2)
        let c = cos(w0), s = sin(w0), A = pow(10, gain / 40)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch k {
        case .lowpass, .highpass:
            let al = s / (2 * pow(10, q / 20))
            if k == .lowpass { b0 = (1 - c) / 2; b1 = 1 - c } else { b0 = (1 + c) / 2; b1 = -(1 + c) }
            b2 = b0; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .peaking:
            let al = s / (2 * max(q, 1e-4))
            b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * c; a2 = 1 - al / A
        case .highshelf:
            let sa = 2 * A.squareRoot() * (s / 2 * 2.0.squareRoot())
            b0 = A * ((A + 1) + (A - 1) * c + sa); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - sa)
            a0 = (A + 1) - (A - 1) * c + sa; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - sa
        }
        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }
}

/** the realtime chain of one deck; raw pointers only, nothing is allocated on the audio thread */
final class EnhDSP {
    static let ringN = 32768
    static let layN = 2048
    static let eqBands: [(Double, Double, WABiquad.Kind)] = [(40, 0.9, .peaking), (85, 1.0, .peaking), (160, 1.0, .peaking), (300, 1.0, .peaking),
        (600, 0.9, .peaking), (1200, 0.9, .peaking), (2400, 0.9, .peaking), (4500, 0.9, .peaking), (8000, 0.9, .peaking), (13000, 0.7, .highshelf)]
    static let BW = -3.0103
    // filters: 0–9 EQ, 10–12 notches, 13 side HP, 14 side shelf, 15–18 bass (LP 120, HP 30, HP 90, LP 320),
    // 19–21 exciter (HP exHp, HP 5k, HP 5k), 22–25 bandwidth extension (HP fc/2, LP fc, HP fc, HP fc)
    static let nF = 26
    // parameters (want = target from the decision engine, cur = where the chain is): 0–9 EQ dB, 10–18 notch f/q/g ×3,
    // 19 bass, 20 ex, 21 bwe, 22 exHp, 23 bweFc, 24 width, 25 side HP Hz, 26 loudness match
    static let nP = 27
    private static let tau: [Double] = Array(repeating: 1.0, count: 10) + [0.3, 0.3, 1.0, 0.3, 0.3, 1.0, 0.3, 0.3, 1.0] + [0.5, 0.5, 0.5, 0.3, 0.3, 1.0, 1.0, 0.3]

    /** written by the decision queue / main thread, read by the render thread (whole Doubles) */
    let want = UnsafeMutablePointer<Double>.allocate(capacity: nP)
    /** 1 = enhanced, 0 = the untouched song (after an 80 ms crossfade) */
    let on = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    private let cur = UnsafeMutablePointer<Double>.allocate(capacity: nP)
    private let co = UnsafeMutablePointer<Double>.allocate(capacity: nF * 5)
    private let z = UnsafeMutablePointer<Double>.allocate(capacity: nF * 4) // two TDF-II states × two channels
    /** the rectifiers' oversampling (WebAudio WaveShaper.oversample): stage 1 = 2×, stage 2 = the extra 2× of Ultra's 4× */
    private let hb1 = (0..<6).map { _ in EnhHB() }, hb2 = (0..<6).map { _ in EnhHB() }
    /** 2 or 4, from the decision engine's `os` (Lite 2×, Ultra 4×, as on the desktop) */
    let os = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    private var os4 = false
    static let lat = 265 // 6 ms at 44.1 kHz: the limiter's look-ahead, the dry path waits the same
    private let dly = UnsafeMutablePointer<Double>.allocate(capacity: 2 * EnhDSP.lat) // dry delay L, R
    private let ldl = UnsafeMutablePointer<Double>.allocate(capacity: 2 * EnhDSP.lat) // limiter look-ahead L, R
    private var dp = 0
    // measurement rings (read by the decision queue): before, after (limiter out), layers (mono)
    let preL = UnsafeMutablePointer<Float>.allocate(capacity: ringN), preR = UnsafeMutablePointer<Float>.allocate(capacity: ringN)
    let postL = UnsafeMutablePointer<Float>.allocate(capacity: ringN), postR = UnsafeMutablePointer<Float>.allocate(capacity: ringN)
    let lay = UnsafeMutablePointer<Float>.allocate(capacity: 3 * layN)
    /** samples written so far (the reader takes the newest ones) */
    let wpos = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /** limiter gain reduction right now (dB, ≤ 0) */
    let red = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    private var wet = 0.0
    private var env = 0.0
    private var sr = 44100.0

    init() {
        want.initialize(repeating: 0, count: EnhDSP.nP); cur.initialize(repeating: 0, count: EnhDSP.nP)
        on.pointee = 0; red.pointee = 0; wpos.pointee = 0
        co.initialize(repeating: 0, count: EnhDSP.nF * 5); z.initialize(repeating: 0, count: EnhDSP.nF * 4)
        os.pointee = 2
        dly.initialize(repeating: 0, count: 2 * EnhDSP.lat)
        ldl.initialize(repeating: 0, count: 2 * EnhDSP.lat)
        for p in [preL, preR, postL, postR] { p.initialize(repeating: 0, count: EnhDSP.ringN) }
        lay.initialize(repeating: 0, count: 3 * EnhDSP.layN)
        neutral()
        prepare(sampleRate: 44100)
    }

    deinit {
        for p in [want, on, cur, co, z, dly, ldl, red] { p.deallocate() }
        os.deallocate()
        for p in [preL, preR, postL, postR, lay] { p.deallocate() }
        wpos.deallocate()
    }

    /** the parameters of core.ts's NEUTRAL (+ loudness match 1) */
    func neutral() {
        for i in 0..<10 { want[i] = 0 }
        for j in 0..<3 { want[10 + j * 3] = 1000; want[11 + j * 3] = 6; want[12 + j * 3] = 0 }
        want[19] = 0; want[20] = 0; want[21] = 0; want[22] = 3200; want[23] = 16000; want[24] = 0; want[25] = 10; want[26] = 1
    }

    func prepare(sampleRate: Double) {
        sr = sampleRate
        for i in 0..<EnhDSP.nP { cur[i] = want[i] }
        setF(15, .lowpass, 120, EnhDSP.BW, 0); setF(16, .highpass, 30, EnhDSP.BW, 0)
        setF(17, .highpass, 90, EnhDSP.BW, 0); setF(18, .lowpass, 320, EnhDSP.BW, 0)
        setF(20, .highpass, 5000, EnhDSP.BW, 0); setF(21, .highpass, 5000, EnhDSP.BW, 0)
        coefs()
    }

    private func setF(_ i: Int, _ k: WABiquad.Kind, _ f: Double, _ q: Double, _ g: Double) {
        let c = WABiquad.coefs(k, f: f, q: q, gain: g, sr: sr)
        co[i * 5] = c.0; co[i * 5 + 1] = c.1; co[i * 5 + 2] = c.2; co[i * 5 + 3] = c.3; co[i * 5 + 4] = c.4
    }

    /** the filters that follow the parameters (once per render block) */
    private func coefs() {
        for (i, b) in EnhDSP.eqBands.enumerated() { setF(i, b.2, b.0, b.1, cur[i]) }
        for j in 0..<3 { setF(10 + j, .peaking, cur[10 + j * 3], cur[11 + j * 3], cur[12 + j * 3]) }
        setF(13, .highpass, cur[25], EnhDSP.BW, 0)
        setF(14, .highshelf, 2000, 0.7, cur[24])
        setF(19, .highpass, cur[22], EnhDSP.BW, 0)
        let fc = cur[23]
        setF(22, .highpass, fc / 2, EnhDSP.BW, 0); setF(23, .lowpass, fc, EnhDSP.BW, 0)
        setF(24, .highpass, fc, EnhDSP.BW, 0); setF(25, .highpass, fc, EnhDSP.BW, 0)
    }

    @inline(__always) private func bq(_ f: Int, _ ch: Int, _ x: Double) -> Double {
        let c = co + f * 5, s = z + f * 4 + ch * 2
        let y = c[0] * x + s[0]
        s[0] = c[1] * x - c[3] * y + s[1]
        s[1] = c[2] * x - c[4] * y
        return y
    }

    /** WebAudio's |x| wave shaper (curve clamps at ±1), oversampled like the desktop: 2× (Lite) or 4× (Ultra),
        with real anti-alias filters up and down, so the new harmonics stay clean up to the top octave */
    @inline(__always) private func rectify(_ r: Int, _ x: Double) -> Double {
        func f(_ v: Double) -> Double { min(abs(v), 1) }
        let (a, b) = hb1[r].up(x)
        if !os4 { return hb1[r].down(f(a), f(b)) }
        let h = hb2[r]
        let (a0, a1) = h.up(a), (b0, b1) = h.up(b)
        let A = h.down(f(a0), f(a1)), B = h.down(f(b0), f(b1))
        return hb1[r].down(A, B)
    }

    /** in place on the (non-interleaved float) buffers */
    func process(_ abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard list.count > 0, let pl = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let pr = list.count > 1 ? (list[1].mData?.assumingMemoryBound(to: Float.self) ?? pl) : pl
        let tgt = on.pointee > 0.5 ? 1.0 : 0.0
        let L = EnhDSP.lat
        if tgt == 0 && wet == 0 {
            // off: only the dry delay runs (the latency never changes, switching on never jumps)
            for i in 0..<frames {
                let a = dly[dp], b = dly[L + dp]
                dly[dp] = Double(pl[i]); dly[L + dp] = Double(pr[i])
                pl[i] = Float(a); pr[i] = Float(b)
                dp += 1; if dp == L { dp = 0 }
            }
            red.pointee = 0
            return
        }
        if wet == 0 {
            // switching on: no stale filter state from the last time
            z.update(repeating: 0, count: EnhDSP.nF * 4)
            for h in hb1 { h.reset() }
            for h in hb2 { h.reset() }
            ldl.update(repeating: 0, count: 2 * L); env = 0
            for i in 0..<EnhDSP.nP { cur[i] = want[i] }
        } else {
            let dt = Double(frames) / sr
            for i in 0..<EnhDSP.nP { cur[i] += (want[i] - cur[i]) * (1 - exp(-dt / EnhDSP.tau[i])) }
        }
        coefs()
        let want4 = os.pointee == 4
        if want4 != os4 { os4 = want4; for h in hb2 { h.reset() } }
        let bassG = cur[19], exG = cur[20], bweG = cur[21], mk = cur[26]
        let wStep = 1 / (0.08 * sr)
        // limiter: WebAudio DynamicsCompressor as the desktop sets it (−2 dB, ratio 20, knee 0, 1 ms / 100 ms) + its make-up
        let thr = -2.0, slope = 1 - 1.0 / 20, makeup = pow(10, 1.14 / 20)
        let kA = 1 - exp(-1 / (0.001 * sr)), kR = 1 - exp(-1 / (0.1 * sr))
        var w = wpos.pointee
        var gMin = 0.0
        let N = EnhDSP.ringN, LN = EnhDSP.layN
        for i in 0..<frames {
            let xl = Double(pl[i]), xr = Double(pr[i])
            let dl = dly[dp], dr = dly[L + dp]
            dly[dp] = xl; dly[L + dp] = xr
            var l = xl, r = xr
            for f in 0..<13 { l = bq(f, 0, l); r = bq(f, 1, r) }
            // M/S: only the side is touched (width shelf + its low cut)
            let m = (l + r) * 0.5
            let s = bq(14, 0, bq(13, 0, (l - r) * 0.5))
            var oL = m + s, oR = m - s
            // harmonic layers from the core
            // a silent layer costs nothing (its gain ramps up from 0, so the skipped state never clicks)
            var bL = 0.0, bR = 0.0, eL = 0.0, eR = 0.0, wL = 0.0, wR = 0.0
            if bassG > 1e-5 {
                bL = bq(18, 0, bq(17, 0, rectify(0, bq(16, 0, bq(15, 0, l))))) * bassG
                bR = bq(18, 1, bq(17, 1, rectify(1, bq(16, 1, bq(15, 1, r))))) * bassG
            }
            if exG > 1e-5 {
                eL = bq(21, 0, bq(20, 0, rectify(2, bq(19, 0, l)))) * exG
                eR = bq(21, 1, bq(20, 1, rectify(3, bq(19, 1, r)))) * exG
            }
            if bweG > 1e-5 {
                wL = bq(25, 0, bq(24, 0, rectify(4, bq(23, 0, bq(22, 0, l))))) * bweG
                wR = bq(25, 1, bq(24, 1, rectify(5, bq(23, 1, bq(22, 1, r))))) * bweG
            }
            oL = (oL + bL + eL + wL) * mk
            oR = (oR + bR + eR + wR) * mk
            // look-ahead peak limiter
            let pk = max(abs(oL), abs(oR))
            env += (pk - env) * (pk > env ? kA : kR)
            var g = 1.0
            if env > 0.7943 { // −2 dBFS
                let over = 20 * log10(env) - thr
                let gdb = -over * slope
                if gdb < gMin { gMin = gdb }
                g = pow(10, gdb / 20)
            }
            let yl = ldl[dp] * g * makeup, yr = ldl[L + dp] * g * makeup
            ldl[dp] = oL; ldl[L + dp] = oR
            dp += 1; if dp == L { dp = 0 }
            // measurement rings
            let k = w & (N - 1)
            preL[k] = Float(xl); preR[k] = Float(xr); postL[k] = Float(yl); postR[k] = Float(yr)
            let kl = w & (LN - 1)
            lay[kl] = Float((bL + bR) * 0.5); lay[LN + kl] = Float((eL + eR) * 0.5); lay[2 * LN + kl] = Float((wL + wR) * 0.5)
            w &+= 1
            wet = tgt > wet ? min(tgt, wet + wStep) : max(tgt, wet - wStep)
            pl[i] = Float(dl * (1 - wet) + yl * wet)
            pr[i] = Float(dr * (1 - wet) + yr * wet)
        }
        wpos.pointee = w
        red.pointee = gMin
    }
}

/** the effect node: AVAudioEngine pulls the deck through `EnhDSP.process` */
final class EnhUnit: AUAudioUnit {
    static let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: enhCC("enhc"),
                                                componentManufacturer: enhCC("Chad"), componentFlags: 0, componentFlagsMask: 0)
    private static var registered = false
    static func register() {
        if registered { return }
        registered = true
        AUAudioUnit.registerSubclass(EnhUnit.self, as: desc, name: "Chad: Enhance", version: 1)
    }

    let dsp = EnhDSP()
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

/** measures both decks every 0.5 s and runs the desktop's decision engine (on its own queue, never the audio thread) */
final class EnhanceBrain {
    static let edges: [Double] = [20, 60, 100, 200, 300, 400, 510, 630, 770, 920, 1080, 1270, 1480, 1720, 2000, 2320, 2700, 3150, 3700, 4400, 5300, 6400, 7700, 9500, 12000, 15500, 20000]
    static let fftN = 16384

    private let q = DispatchQueue(label: "chad.enhance", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private let dsps: [EnhDSP]
    private var js: JSContext?
    // settings (set on the queue)
    private var enabled = false
    private var ultra = false
    private var strength = 0.6
    private var bpmConf = [0.0, 0.0]
    // per deck, like the desktop frame
    private var song = [0, 0]
    private var ids = ["", ""]
    private var mk = [1.0, 1.0], mkEst = [0.0, 0.0], mkN = [0, 0], tickN = [0, 0]
    private var lt: [[Double]?] = [nil, nil]
    private var lastW = [0, 0]
    // scratch
    private var bufL = [Float](repeating: 0, count: EnhDSP.ringN), bufR = [Float](repeating: 0, count: EnhDSP.ringN)
    private let win: [Float]
    private let fft: FFTSetup?
    /** what the panel shows of one deck (desktop EnhReport + stability), every 0.5 s */
    struct Report: Equatable {
        var ready = false
        /** grip 0–100: confidence minus what quality control took back (desktop gripOf) */
        var lock = 0
        var seconds = 0.0
        var lufsOut = 0.0, tpOut = 0.0, cutoff = 0.0
        var eq: [Double] = Array(repeating: 0, count: 10)
        /** stability on this song 0–100 (desktop stability.ts) */
        var stab = 0
    }
    var onReport: ((Int, Report) -> Void)?
    /** live spectrum before / after (dB, 56 log bands 30 Hz – 18 kHz), 10× a second while the panel is open */
    var onSpec: ((Int, [Double], [Double]) -> Void)?
    private var stab = [EnhStability(), EnhStability()]
    private var stabW = [0, 0]
    private var live = false
    private var specTimer: DispatchSourceTimer?
    private var specW = [0, 0]

    init(_ dsps: [EnhDSP]) {
        self.dsps = dsps
        let N = EnhanceBrain.fftN
        // WebAudio AnalyserNode: Blackman window (α 0.16)
        win = (0..<N).map { n in
            let x = 2 * Double.pi * Double(n) / Double(N)
            return Float(0.42 - 0.5 * cos(x) + 0.08 * cos(2 * x))
        }
        fft = vDSP_create_fftsetup(14, FFTRadix(kFFTRadix2))
    }

    func configure(on: Bool, ultra u: Bool, strength s: Double) {
        q.async { [self] in
            let reset = on != enabled || u != ultra
            enabled = on; ultra = u; strength = max(0, min(1, s))
            if reset { _ = js?.evaluateScript("rst()") }
            for d in dsps { d.on.pointee = on ? 1 : 0 }
            if on && timer == nil {
                if js == nil {
                    let c = JSContext()
                    c?.exceptionHandler = { _, e in NSLog("[ChadAudio] enhance js: \(e?.toString() ?? "")") }
                    _ = c?.evaluateScript(EnhanceCoreJS.source)
                    js = c
                }
                let t = DispatchSource.makeTimerSource(queue: q)
                t.schedule(deadline: .now() + 0.5, repeating: 0.5)
                t.setEventHandler { [weak self] in self?.tick() }
                t.resume()
                timer = t
            } else if !on, let t = timer {
                t.cancel(); timer = nil
                for d in dsps { d.neutral() }
            }
            updateSpecTimer()
        }
    }

    /** the panel is open: send the live spectrum (desktop wantLive) */
    func setLive(_ on: Bool) {
        q.async { [self] in live = on; updateSpecTimer() }
    }

    private func updateSpecTimer() {
        let want = live && enabled
        if want && specTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler { [weak self] in self?.specTick() }
            t.resume()
            specTimer = t
        } else if !want, let t = specTimer {
            t.cancel(); specTimer = nil
        }
    }

    /** the desktop frame's 100 ms spectrum: power average per log band, in dB */
    private func specTick() {
        for n in 0..<dsps.count {
            let d = dsps[n], end = d.wpos.pointee
            guard end - specW[n] >= 2205, end >= EnhDSP.ringN else { specW[n] = end; continue } // paused: nothing new
            specW[n] = end
            copyRing(d.preL, &bufL, end: end); copyRing(d.preR, &bufR, end: end)
            let pre = EnhanceBrain.bands56(spectrum())
            copyRing(d.postL, &bufL, end: end); copyRing(d.postR, &bufR, end: end)
            let post = EnhanceBrain.bands56(spectrum())
            onSpec?(n, pre, post)
        }
    }

    static func bands56(_ pow: [Double]) -> [Double] {
        let hz = 44100.0 / Double(fftN), B = 56
        var o = [Double](repeating: -120, count: B)
        for b in 0..<B {
            let f0 = 30 * Foundation.pow(18000.0 / 30, Double(b) / Double(B)), f1 = 30 * Foundation.pow(18000.0 / 30, Double(b + 1) / Double(B))
            let i0 = max(1, Int(floor(f0 / hz))), i1 = min(pow.count - 1, max(i0, Int(floor(f1 / hz))))
            var s = 0.0
            for i in i0...i1 { s += pow[i] }
            o[b] = (max(-120, 10 * log10(s / Double(i1 - i0 + 1) + 1e-30)) * 10).rounded() / 10
        }
        return o
    }

    /** which song deck n plays (a new one: the decision engine starts over for it) and whether it has a clear beat */
    func track(_ n: Int, id: String, bpmConf c: Double) {
        q.async { [self] in
            bpmConf[n] = c
            if id == ids[n] { return }
            ids[n] = id; song[n] += 1; mkEst[n] = 0; mkN[n] = 0; tickN[n] = 0; lt[n] = nil; stabW[n] = 0
        }
    }

    private func copyRing(_ src: UnsafeMutablePointer<Float>, _ dst: inout [Float], end: Int) {
        let N = EnhDSP.ringN
        dst.withUnsafeMutableBufferPointer { d in
            for i in 0..<N { d[i] = src[(end - N + i) & (N - 1)] }
        }
    }

    private struct Side { var bark: [Double]; var ms, raw, pk, tp, corr, corrLo, sm: Double; var clip: Int; var pow: [Double] }

    private func side(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, end: Int) -> Side {
        copyRing(l, &bufL, end: end); copyRing(r, &bufR, end: end)
        let N = EnhDSP.ringN, sr = 44100.0
        let nWin = min(N, Int((sr * 0.5).rounded())), nK = min(N, Int((sr * 0.4).rounded())), from = N - nWin
        var pk = 0.0, sL = 0.0, sR = 0.0, sLR = 0.0, mm = 0.0, ss = 0.0, lL = 0.0, lR = 0.0, l2L = 0.0, l2R = 0.0, cL = 0.0, cR = 0.0, cLR = 0.0
        let a = exp(-2 * Double.pi * 150 / sr)
        for i in from..<N {
            let l = Double(bufL[i]), r = Double(bufR[i])
            pk = max(pk, abs(l), abs(r))
            sL += l * l; sR += r * r; sLR += l * r
            let m = (l + r) * 0.5, s = (l - r) * 0.5
            mm += m * m; ss += s * s
            lL = a * lL + (1 - a) * l; lR = a * lR + (1 - a) * r
            l2L = a * l2L + (1 - a) * lL; l2R = a * l2R + (1 - a) * lR
            cL += l2L * l2L; cR += l2R * l2R; cLR += l2L * l2R
        }
        let corr = sL > 1e-12 && sR > 1e-12 ? sLR / (sL * sR).squareRoot() : 1
        let corrLo = cL > 1e-10 && cR > 1e-10 ? cLR / (cL * cR).squareRoot() : 1
        let tp = max(EnhanceBrain.truePeak(bufL, from, N), EnhanceBrain.truePeak(bufR, from, N))
        let clip = EnhanceBrain.clipRuns(bufL, from, N) + EnhanceBrain.clipRuns(bufR, from, N)
        // BS.1770 K-weighting over the whole ring (it settles long before the last 400 ms)
        let ks = WABiquad.coefs(.highshelf, f: 1681.97, q: 0.7071, gain: 3.99984, sr: sr)
        let kh = WABiquad.coefs(.highpass, f: 38.1355, q: -6.0153, gain: 0, sr: sr)
        var ms = 0.0
        for buf in [bufL, bufR] {
            var s1 = 0.0, s2 = 0.0, h1 = 0.0, h2 = 0.0, acc = 0.0
            for i in 0..<N {
                let x = Double(buf[i])
                let y = ks.0 * x + s1; s1 = ks.1 * x - ks.3 * y + s2; s2 = ks.2 * x - ks.4 * y
                let v = kh.0 * y + h1; h1 = kh.1 * y - kh.3 * v + h2; h2 = kh.2 * y - kh.4 * v
                if i >= N - nK { acc += v * v }
            }
            ms += acc / Double(nK)
        }
        let pow = spectrum()
        let bark = EnhanceBrain.bands(pow, hz: sr / Double(EnhanceBrain.fftN))
        let sm = ((10 * log10((ss + 1e-12) / (mm + 1e-12))) * 10).rounded() / 10
        return Side(bark: bark, ms: ms, raw: mm / Double(nWin), pk: pk, tp: tp, corr: corr, corrLo: corrLo, sm: sm, clip: clip, pow: pow)
    }

    /** WebAudio AnalyserNode (fftSize 16384, no smoothing) of the newest samples in bufL/bufR, as power (|X| / N)² */
    private func spectrum() -> [Double] {
        let N = EnhanceBrain.fftN, H = N / 2, off = EnhDSP.ringN - N
        var x = [Float](repeating: 0, count: N)
        for i in 0..<N { x[i] = (bufL[off + i] + bufR[off + i]) * 0.5 * win[i] }
        var re = [Float](repeating: 0, count: H), im = [Float](repeating: 0, count: H)
        var out = [Double](repeating: 0, count: H)
        guard let fft else { return out }
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBufferPointer { xp in
                    xp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: H) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(H)) }
                }
                vDSP_fft_zrip(fft, &sc, 1, 14, FFTDirection(FFT_FORWARD))
            }
        }
        // zrip gives 2·X[k]; bin 0 holds DC (real) and Nyquist (imag)
        let s = 1 / (4 * Double(N) * Double(N))
        out[0] = Double(re[0]) * Double(re[0]) * s
        for k in 1..<H { out[k] = (Double(re[k]) * Double(re[k]) + Double(im[k]) * Double(im[k])) * s }
        return out
    }

    private func tick() {
        guard enabled else { return }
        for n in 0..<dsps.count { measure(n) }
    }

    private func measure(_ n: Int) {
        let d = dsps[n]
        let end = d.wpos.pointee
        // nothing new rendered (paused / stopped / off): no measurement, like the desktop's paused video
        guard end - lastW[n] >= 11025, end >= EnhDSP.ringN else { lastW[n] = end; return }
        lastW[n] = end
        let pre = side(d.preL, d.preR, end: end)
        if pre.raw < 1e-10 { return } // silence (a cue's lead-in, a gap)
        tickN[n] += 1
        let k = tickN[n] < 8 ? 0.3 : 0.05
        if lt[n] == nil { lt[n] = [Double](repeating: 0, count: pre.pow.count) }
        for i in 0..<pre.pow.count { lt[n]![i] += (pre.pow[i] - lt[n]![i]) * k }
        let post = side(d.postL, d.postR, end: end)
        var layers = [Double](repeating: 0, count: 3)
        let LN = EnhDSP.layN
        for j in 0..<3 {
            var s = 0.0
            for i in 0..<LN { let v = Double(d.lay[j * LN + i]); s += v * v }
            layers[j] = s / Double(LN)
        }
        // loudness match on the same 400 ms block before and after (only blocks above −50 LUFS count)
        if pre.ms > 1e-5 && post.ms > 1e-9 {
            let want = mk[n] * (pre.ms / post.ms).squareRoot()
            mkN[n] += 1
            mkEst[n] = mkEst[n] != 0 ? mkEst[n] + (want - mkEst[n]) * (mkN[n] < 6 ? 0.5 : 0.15) : want
            let m = max(0.25, min(2, mkEst[n]))
            if abs(m - mk[n]) > 0.002 { mk[n] = m; d.want[26] = m }
        }
        func sd(_ s: Side) -> [String: Any] {
            ["bark": s.bark, "ms": s.ms, "raw": s.raw, "pk": s.pk, "tp": s.tp, "corr": s.corr, "corrLo": s.corrLo, "sm": s.sm, "clip": s.clip]
        }
        var m: [String: Any] = ["deck": n, "t": 0, "song": song[n], "pre": sd(pre), "post": sd(post),
                                "layers": ["bass": layers[0], "ex": layers[1], "bwe": layers[2]],
                                "mk": mk[n], "red": (d.red.pointee * 10).rounded() / 10]
        if tickN[n] % 4 == 0, let l = lt[n] {
            let hz = 44100.0 / Double(EnhanceBrain.fftN)
            m["fine"] = ["cutoff": EnhanceBrain.cutoff(l, hz: hz), "res": EnhanceBrain.res(l, hz: hz).map { ["f": $0.f, "ex": $0.ex] }] as [String: Any]
        }
        let opt: [String: Any] = ["mode": ultra ? "ultra" : "realtime", "strength": strength, "bpmConf": bpmConf[n], "stem": NSNull()]
        guard let mj = try? JSONSerialization.data(withJSONObject: m), let oj = try? JSONSerialization.data(withJSONObject: opt),
              let ms = String(data: mj, encoding: .utf8), let os = String(data: oj, encoding: .utf8),
              let res = js?.objectForKeyedSubscript("upd")?.call(withArguments: [n, ms, os])?.toString(),
              let obj = (try? JSONSerialization.jsonObject(with: Data(res.utf8))) as? [String: Any],
              let p = obj["p"] as? [String: Any] else { return }
        apply(p, to: d)
        func dbl(_ k: String) -> Double { (obj[k] as? NSNumber)?.doubleValue ?? 0 }
        let ready = obj["ready"] as? Bool ?? false
        let c = dbl("c"), b = (obj["b"] as? NSNumber)?.doubleValue ?? 1
        var r = Report()
        r.ready = ready
        r.lock = ready ? Int((c * (0.6 + 0.4 * b) * 100).rounded()) : 0
        r.seconds = dbl("s"); r.lufsOut = dbl("lo"); r.tpOut = dbl("tp"); r.cutoff = dbl("cut")
        if let eq = p["eq"] as? [Any] { r.eq = (0..<10).map { $0 < eq.count ? ((eq[$0] as? NSNumber)?.doubleValue ?? 0) : 0 } }
        // stability counts only played time (rendered samples), from the moment the analysis is ready
        let dt = stabW[n] > 0 ? Double(end - stabW[n]) / 44100 : 0
        stabW[n] = end
        if ready { r.stab = stab[n].update(song: song[n], grip: Double(r.lock), dt: dt) } else { r.stab = stab[n].value }
        onReport?(n, r)
    }

    /** the desktop frame's enhApply: the same limits */
    private func apply(_ p: [String: Any], to d: EnhDSP) {
        func num(_ x: Any?, _ a: Double, _ b: Double, _ def: Double) -> Double {
            guard let v = (x as? NSNumber)?.doubleValue, v.isFinite else { return def }
            return max(a, min(b, v))
        }
        if let eq = p["eq"] as? [Any] { for i in 0..<10 { d.want[i] = num(i < eq.count ? eq[i] : nil, -12, 12, 0) } }
        if let no = p["notch"] as? [Any] {
            for j in 0..<3 {
                if j < no.count, let o = no[j] as? [String: Any] {
                    d.want[10 + j * 3] = num(o["f"], 100, 10000, 1000); d.want[11 + j * 3] = num(o["q"], 1, 12, 6); d.want[12 + j * 3] = num(o["g"], -8, 0, 0)
                } else { d.want[12 + j * 3] = 0 }
            }
        }
        d.want[19] = num(p["bass"], 0, 2, 0); d.want[20] = num(p["ex"], 0, 2, 0); d.want[21] = num(p["bwe"], 0, 2, 0)
        d.want[22] = num(p["exHp"], 1000, 8000, 3200)
        d.want[23] = num(p["bweFc"], 6000, 20000, 16000)
        d.want[24] = num(p["width"], -6, 6, 0)
        let mono = num(p["monoHz"], 0, 200, 0)
        d.want[25] = mono > 0 ? mono : 10
        d.os.pointee = (p["os"] as? String) == "4x" ? 4 : 2
    }

    // ── the frame's pure helpers (electron/preload.cjs, <enh-core>) ──

    private static let tpTaps: [[Double]] = (0..<4).map { p in
        let taps = 12
        let row = (0..<taps).map { k -> Double in
            let x = Double(k) - Double(taps) / 2 + 1 - Double(p) / 4
            let s = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
            return s * (0.5 + 0.5 * cos(Double.pi * x / (Double(taps) / 2 + 1)))
        }
        let sum = row.reduce(0, +)
        return row.map { $0 / sum }
    }

    static func truePeak(_ x: [Float], _ from: Int, _ to: Int) -> Double {
        var pk = 0.0
        let taps = 12, half = taps / 2 - 1
        var i = max(from, half)
        while i < min(to, x.count - taps / 2) {
            pk = max(pk, abs(Double(x[i])))
            for p in 1..<4 {
                let h = tpTaps[p]
                var s = 0.0
                for k in 0..<taps { s += h[k] * Double(x[i - half + k]) }
                pk = max(pk, abs(s))
            }
            i += 1
        }
        return pk
    }

    static func clipRuns(_ x: [Float], _ from: Int, _ to: Int) -> Int {
        var runs = 0, n = 0
        for i in (from + 1)..<to {
            if abs(x[i]) > 0.89 && abs(x[i] - x[i - 1]) < 1e-4 { n += 1; if n == 2 { runs += 1 } } else { n = 0 }
        }
        return runs
    }

    static func bands(_ pow: [Double], hz: Double) -> [Double] {
        let e = edges
        var out = [Double](repeating: 0, count: e.count - 1)
        var b = 0
        for i in 1..<pow.count {
            let f = Double(i) * hz
            if f < e[0] { continue }
            while b < out.count && f >= e[b + 1] { b += 1 }
            if b >= out.count { break }
            out[b] += pow[i]
        }
        return out
    }

    static func cutoff(_ pow: [Double], hz: Double) -> Double {
        let n = pow.count
        func lv(_ f0: Double, _ f1: Double) -> Double {
            let a = max(1, Int((f0 / hz).rounded())), b = min(n - 1, Int((f1 / hz).rounded()))
            var s = 0.0
            if a <= b { for i in a...b { s += pow[i] } }
            return 10 * log10(s / Double(max(1, b - a + 1)) + 1e-30)
        }
        let ref = lv(2000, 8000), top = min(20500, Double(n - 1) * hz - 700)
        var best = 0.0, at = 0.0
        var f = 9000.0
        while f <= top {
            let d = lv(f - 600, f) - lv(f, f + 600)
            if d > best { best = d; at = f }
            f += 100
        }
        if best > 18 && lv(at + 300, min(top + 600, at + 3000)) < ref - 40 { return at }
        return 0
    }

    static func res(_ pow: [Double], hz: Double) -> [(f: Double, ex: Double)] {
        let n = pow.count
        var cum = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { cum[i + 1] = cum[i] + pow[i] }
        func avg(_ f: Double, _ oct: Double) -> Double {
            let a = max(1, Int(floor(f * Foundation.pow(2, -oct / 2) / hz))), b = min(n - 1, Int(ceil(f * Foundation.pow(2, oct / 2) / hz)))
            return (cum[b + 1] - cum[a]) / Double(b - a + 1)
        }
        var out: [(f: Double, ex: Double)] = []
        var prev = -1e9, prevF = 0.0, rising = false
        var f = 200.0
        while f <= 6000 {
            let ex = 10 * log10((avg(f, 1.0 / 12) + 1e-30) / (avg(f, 0.5) + 1e-30))
            if ex < prev && rising && prev > 6 { out.append((f: prevF.rounded(), ex: (prev * 10).rounded() / 10)) }
            rising = ex > prev; prev = ex; prevF = f
            f *= Foundation.pow(2, 1.0 / 48)
        }
        return Array(out.sorted { $0.ex > $1.ex }.prefix(3))
    }
}

/** Chad Enhance: how steadily the engine holds a song (port of the desktop's src/lib/enhance/stability.ts).
 *  A dropout is the grip falling 20+ points below its recent high; stability = 100 − 25 per dropout a minute,
 *  earned over the first 40 s of a song. */
final class EnhStability {
    private var song = -1
    private var hi = 0.0
    private var down = false
    private var sec = 0.0
    private(set) var dropouts = 0
    private(set) var value = 0

    func update(song s: Int, grip: Double, dt: Double) -> Int {
        if s != song { song = s; hi = grip; down = false; dropouts = 0; sec = 0; value = 0 }
        sec += max(0, min(2, dt))
        hi = max(grip, hi - max(0, dt) * 2) // the high sinks 2 points/s: a slow drift is no dropout
        if !down && grip <= hi - 20 { down = true; dropouts += 1 } else if down && grip >= hi - 8 { down = false }
        value = Int(max(0, min(100 - 25 * Double(dropouts) / max(1, sec / 60), 100 * sec / 40)).rounded())
        return value
    }
}

/** one 2× half-band stage (47-tap Kaiser-windowed sinc, ~90 dB stop band) for one signal stream:
 *  up = 1 sample → 2, down = 2 samples → 1. Polyphase: half the taps are zero, the centre tap is ½. */
final class EnhHB {
    static let n = 24, R = 32
    /** the non-zero side taps h[2j] of the 47-tap filter; they sum to ½ */
    static let he: UnsafeMutablePointer<Double> = {
        let N = 47, c = 23, beta = 8.6
        func i0(_ x: Double) -> Double { var s = 1.0, t = 1.0; for k in 1..<30 { t *= (x / 2) / Double(k); s += t * t }; return s }
        var h = [Double](repeating: 0, count: N)
        for k in 0..<N {
            let m = Double(k - c)
            let sinc = m == 0 ? 1 : sin(Double.pi * m / 2) / (Double.pi * m / 2)
            let r = m / Double(c)
            h[k] = 0.5 * sinc * i0(beta * (1 - r * r).squareRoot()) / i0(beta)
        }
        let p = UnsafeMutablePointer<Double>.allocate(capacity: n)
        var sum = 0.0
        for j in 0..<n { p[j] = h[2 * j]; sum += p[j] }
        for j in 0..<n { p[j] *= 0.5 / sum }
        return p
    }()

    private let ux = UnsafeMutablePointer<Double>.allocate(capacity: 2 * R)
    private let da = UnsafeMutablePointer<Double>.allocate(capacity: 2 * R)
    private let db = UnsafeMutablePointer<Double>.allocate(capacity: 2 * R)
    private var ui = 0, di = 0

    init() { reset() }
    deinit { ux.deallocate(); da.deallocate(); db.deallocate() }

    func reset() {
        ux.initialize(repeating: 0, count: 2 * EnhHB.R); da.initialize(repeating: 0, count: 2 * EnhHB.R); db.initialize(repeating: 0, count: 2 * EnhHB.R)
        ui = 0; di = 0
    }

    /** each ring is written twice (i and i + R), so the last R samples always lie in one piece */
    @inline(__always) func up(_ x: Double) -> (Double, Double) {
        ui = (ui + 1) & (EnhHB.R - 1)
        ux[ui] = x; ux[ui + EnhHB.R] = x
        let base = ux + ui + EnhHB.R, h = EnhHB.he
        var s = 0.0
        for j in 0..<EnhHB.n { s += h[j] * base[-j] }
        return (2 * s, base[-11])
    }

    @inline(__always) func down(_ a: Double, _ b: Double) -> Double {
        di = (di + 1) & (EnhHB.R - 1)
        da[di] = a; da[di + EnhHB.R] = a; db[di] = b; db[di + EnhHB.R] = b
        let bb = db + di + EnhHB.R, h = EnhHB.he
        var s = 0.0
        for j in 0..<EnhHB.n { s += h[j] * bb[-j] }
        return s + 0.5 * (da + di + EnhHB.R)[-11]
    }
}
