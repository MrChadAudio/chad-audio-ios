import Foundation
import AVFoundation
import AudioToolbox
import Accelerate
import JavaScriptCore
import QuartzCore

// AI Enhance – port of the desktop's Chad Enhance (electron/preload.cjs "buildEnhance" + src/lib/enhance/core.ts).
// Per deck, right after the EQ:
//   in ─┬→ dry delay (16 ms) ──────────────────────────────────────────────────────────────────────┬→ out (crossfade)
//       └→ EQ 10 bands → 5 notches = core ─→ M/S focus + width (+ Max drop) ─┐                   │
//                                     core → bass / exciter / bandwidth harmonics ─┼→ Σ → punch → loudness match → limiter → wet
//   Σ → 4 ms look-ahead → mud / clarity / air / de-esser → kick + snare punch ─┬→ loudness match → three-stage limiter → wet;  Σ → concert hall ─┘
// The live layer (core.ts openUp, same numbers as the desktop): every hit rises further out of the music, the gaps sink, the body is fuller,
// the stereo picture is filled from the middle, a hall blooms behind the hits and the stage steps back before a drop.
// Every 50 ms the notches follow the ringing of their resonance and the Max drop detector runs (like the desktop frame).
// Every 0.5 s the sound before and after the chain is measured (same maths as the desktop frame) and fed to the
// desktop's decision engine itself (core.ts, run in JavaScriptCore, see EnhanceCore.swift); its answer sets the chain.
// Filters use WebAudio's biquad formulas, so every band sits exactly where it sits on the desktop.

private func enhCC(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }

/** WebAudio BiquadFilterNode coefficients (Audio EQ Cookbook as the Web Audio spec writes it) */
enum WABiquad {
    enum Kind { case peaking, highshelf, lowshelf, lowpass, highpass }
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
        case .lowshelf:
            let sa = 2 * A.squareRoot() * (s / 2 * 2.0.squareRoot())
            b0 = A * ((A + 1) - (A - 1) * c + sa); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - sa)
            a0 = (A + 1) + (A - 1) * c + sa; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - sa
        }
        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }
}

/** the realtime chain of one deck; raw pointers only, nothing is allocated on the audio thread.
 *  Same order as the desktop's buildEnhance (electron/preload.cjs):
 *    core = EQ 10 bands → 5 resonance notches
 *    core → M/S: mid (mud · presence · de-ess) │ side (low shelf · width shelf · presence · Max drop width) → Max drop sub shelf ─┐
 *    core → bass / warmth / exciter / bandwidth / silk harmonics                                                                            ─┼→ Σ
 *    Σ (+ layers of the highs) → dynamic bands (mud, clarity, air, de-esser) → punch per band ─┐
 *    Σ → concert hall (30 ms, HP 220, reference hall, LP 5.2k)                                          ─┴→ loudness match → body → kick clip → limiter
 *  Parameters glide like WebAudio's setTargetAtTime and are updated every 128 samples (WebAudio's render quantum). */
final class EnhDSP {
    static let ringN = 32768
    static let layN = 2048
    static let dropN = 2048
    static let eqBands: [(Double, Double, WABiquad.Kind)] = [(40, 0.9, .peaking), (85, 1.0, .peaking), (160, 1.0, .peaking), (300, 1.0, .peaking),
        (600, 0.9, .peaking), (1200, 0.9, .peaking), (2400, 0.9, .peaking), (4500, 0.9, .peaking), (8000, 0.9, .peaking), (13000, 0.7, .highshelf)]
    static let BW = -3.0103
    // filters: 0–9 EQ, 10–14 notches, 15 mid mud, 16 mid presence, 17 mid de-ess, 18 side low shelf, 19 side width shelf,
    // 20 side presence, 21 drop sub shelf, 22–25 bass (LP 120, HP 30, HP 90, LP 320), 26–28 exciter (HP exHp, HP 5k, HP 5k),
    // 29–32 bandwidth extension (HP fc/2, LP fc, HP fc, HP fc), 33 kick clip LP 400 (its input LP 150 is 66), 34–35 de-ess detector S band
    // (HP 4.5k, LP 10k), 36–37 its reference band (HP 300, LP 3k), 38 de-ess dip (peaking 6.8 kHz, gain per sample),
    // 39 drop detector LP 150, 40 punch envelope fast LP 22, 41 slow LP 4, 42–43 de-ess envelopes LP 30,
    // 44–45 hall (HP 220, LP 5.2k)
    // new chain: 40 kick shelf, 41 snap shelf, 46 rumble HP 20, 47 mud band, 48 presence band, 49 air shelf,
    // 51 kick detector LP 120, 52/53 its envelopes (22 / 4 Hz), 54 snap detector HP 2.6k, 55/56 (30 / 5 Hz),
    // 57–59 body (HP 500, LP 2.2k, env 12), 60–62 mud (170–400), 63–65 presence (2.4k–5k)
    // Ultra / Max: 67 side air shelf, 68–73 tube warmth (HP 250 × 3, LP 1.2k, HP 400, LP 4.5k), 74–76 silk (HP 5.5k, HP 10k × 2)
    // iPhone chain: 77/78 lows LP 180 (what the bass limiter may turn down: key / delayed signal), 79/80 stereo fill (HP 350, LP 9k),
    // 81 side body shelf 400, 82 body 170
    static let nF = 83
    // parameters (want = target, cur = where the chain is)
    static let NOTCH = 10 // + 3·j: f, q, gain dB
    static let MUD = 25, MID = 26, ESS = 27, SPRES = 28, SLOW = 29, WIDTH = 30, DROPLO = 31, SDROP = 32
    static let BASS = 33, EX = 34, BWE = 35, EXHP = 36, BWEFC = 37, STAGE = 38, SATG = 39, MK = 41, TOPG = 61
    static let DSAMT = 42, HALLG = 43, CLEAN = 46, LIFT = 47, AIR = 48
    static let WARM = 49, SILK = 50, SAIR = 51, GUARD = 52, MUDCUT = 53
    /** live layer: most dB a kick / a snare or hat may rise over the music around it and sink between the hits; stereo fill; side body; body
        (STAGE: quiet parts step back, drops jump; 1 = untouched) */
    static let KUP = 54, KDN = 55, SUP = 56, SDN = 57, SPREAD = 58, SBODY = 59, BODY = 60
    static let nP = 62
    /** the desktop's setTargetAtTime time constants per parameter */
    static let tau0: [Double] = {
        var t = [Double](repeating: 1.0, count: EnhDSP.nP)
        for j in 0..<5 { t[EnhDSP.NOTCH + j * 3] = 0.3; t[EnhDSP.NOTCH + 1 + j * 3] = 0.3; t[EnhDSP.NOTCH + 2 + j * 3] = 1.0 }
        for i in [EnhDSP.MUD, EnhDSP.MID, EnhDSP.ESS, EnhDSP.SPRES] { t[i] = 0.06 }
        t[EnhDSP.DROPLO] = 0.05; t[EnhDSP.SDROP] = 0.05
        t[EnhDSP.BASS] = 0.5; t[EnhDSP.EX] = 0.5; t[EnhDSP.BWE] = 0.5; t[EnhDSP.EXHP] = 0.3; t[EnhDSP.BWEFC] = 0.3
        t[EnhDSP.STAGE] = 0.05; t[EnhDSP.SATG] = 0.5; t[EnhDSP.TOPG] = 0.5; t[EnhDSP.MK] = 0.3
        t[EnhDSP.DSAMT] = 0.5; t[EnhDSP.HALLG] = 0.8
        for i in [EnhDSP.CLEAN, EnhDSP.LIFT, EnhDSP.AIR, EnhDSP.WARM, EnhDSP.SILK, EnhDSP.GUARD, EnhDSP.MUDCUT] { t[i] = 0.5 }
        for i in EnhDSP.KUP...EnhDSP.BODY { t[i] = 0.5 }
        return t
    }()

    /** written by the decision queue / main thread, read by the render thread (whole Doubles) */
    let want = UnsafeMutablePointer<Double>.allocate(capacity: nP)
    /** time constant of each parameter's glide (the queue changes some, like the desktop's per-call taus) */
    let tau = UnsafeMutablePointer<Double>.allocate(capacity: nP)
    /** where each parameter is right now (the resonance tick reads the notch frequencies) */
    let cur = UnsafeMutablePointer<Double>.allocate(capacity: nP)
    /** 1 = Enhance on (the chain runs and measures) */
    let on = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    /** 1 = bypass: the engine found nothing to do (or is still analysing) – the untouched song plays, the chain still measures */
    let byp = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    /** 1 = the finger rests on the picture of the panel: every deck plays the untouched song, the chain keeps running (A/B) */
    static let cmp: UnsafeMutablePointer<Double> = {
        let p = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        p.initialize(to: 0)
        return p
    }()
    /** length of the next dry/wet crossfade (s): on/off 0.08, bypass 0.12, new song 0.06 like the desktop */
    let fade = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    /** playback rate when the pitch moves with it (Slowed / Nightcore): the focus filters move with the pitch */
    let fr = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    private let co = UnsafeMutablePointer<Double>.allocate(capacity: nF * 5)
    private let z = UnsafeMutablePointer<Double>.allocate(capacity: nF * 4) // two TDF-II states × two channels
    /** 2× oversampling of the layers of the highs (lines 2–7: exciter, bandwidth, silk, L and R) */
    private let hb1 = (0..<8).map { _ in EnhHB() }
    /** their delay up to the look-ahead (our filters take 22.5 of the 176 samples): 8 lines of 256 samples */
    private let odl = UnsafeMutablePointer<Double>.allocate(capacity: 8 * 256)
    private var op = 0
    /** Max concert hall: the reference hall (ConvReverb's convolver) behind a 30 ms pre-delay */
    private let hall = RvDSP()
    private let hallDl = UnsafeMutablePointer<Double>.allocate(capacity: 2 * 4096)
    private var hallP = 0, hallN = 1323, hallRun = false
    /** de-ess dip: cos w0 and sin w0 / 2Q of the 6.8 kHz peaking filter */
    private var dsC = 0.0, dsA = 0.0
    /** 15.6 ms: the limiter stages (128 + 128 + 256 samples) + 4 ms look-ahead of the dynamic bands; the dry path waits the same */
    static let lat = 688, la = 176
    private let dly = UnsafeMutablePointer<Double>.allocate(capacity: 2 * EnhDSP.lat) // dry delay L, R
    private let ldl = UnsafeMutablePointer<Double>.allocate(capacity: 2 * EnhDSP.la) // look-ahead of the dynamic bands L, R
    private var lp = 0
    /** 1 only the bass gives way to the peaks it makes, 2 short and quick for single hits, 3 the safety net */
    private let limLow = EnhLimiter(128, release: 0.03, ceiling: 1, floor: 0.75)
    private let limHit = EnhLimiter(128, release: 0.02, ceiling: 0.966, floor: 0.5)
    private let limEnd = EnhLimiter(256, release: 0.08, ceiling: 0.966, floor: 0)
    /** stereo fill: four all-passes smear the middle in time only (its colour stays); in mono it cancels out */
    private let ap = [EnhAllpass(311, 0.6), EnhAllpass(149, 0.55), EnhAllpass(71, 0.5), EnhAllpass(37, 0.5)]
    /** kick and snare gain right now (dB) */
    private var kickNow = 0.0, snapNow = 0.0, duckTo = 1.0, duckNow = 1.0
    private var dp = 0
    // measurement rings (read by the decision queue): before, after (limiter out), layers (mono), drop detector (mono)
    let preL = UnsafeMutablePointer<Float>.allocate(capacity: ringN), preR = UnsafeMutablePointer<Float>.allocate(capacity: ringN)
    let postL = UnsafeMutablePointer<Float>.allocate(capacity: ringN), postR = UnsafeMutablePointer<Float>.allocate(capacity: ringN)
    let lay = UnsafeMutablePointer<Float>.allocate(capacity: 5 * layN)
    let drop = UnsafeMutablePointer<Float>.allocate(capacity: dropN)
    /** samples written so far (the reader takes the newest ones) */
    let wpos = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /** limiter gain reduction right now (dB, ≤ 0) */
    let red = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    /** how hard the limiter works, smoothed over 1.6 s (dB, ≤ 0): 0 = everything, 1 = the bass stage alone */
    let work = UnsafeMutablePointer<Double>.allocate(capacity: 2)
    private var wet = 0.0
    private var running = false
    private var sr = 44100.0

    init() {
        want.initialize(repeating: 0, count: EnhDSP.nP); cur.initialize(repeating: 0, count: EnhDSP.nP)
        tau.initialize(repeating: 1, count: EnhDSP.nP)
        for i in 0..<EnhDSP.nP { tau[i] = EnhDSP.tau0[i] }
        on.pointee = 0; byp.pointee = 1; fade.pointee = 0.08; fr.pointee = 1; red.pointee = 0; wpos.pointee = 0; work.initialize(repeating: 0, count: 2)
        co.initialize(repeating: 0, count: EnhDSP.nF * 5); z.initialize(repeating: 0, count: EnhDSP.nF * 4)
        dly.initialize(repeating: 0, count: 2 * EnhDSP.lat)
        hallDl.initialize(repeating: 0, count: 2 * 4096)
        odl.initialize(repeating: 0, count: 8 * 256)
        ldl.initialize(repeating: 0, count: 2 * EnhDSP.la)
        for p in [preL, preR, postL, postR] { p.initialize(repeating: 0, count: EnhDSP.ringN) }
        lay.initialize(repeating: 0, count: 5 * EnhDSP.layN)
        drop.initialize(repeating: 0, count: EnhDSP.dropN)
        neutral()
        prepare(sampleRate: 44100)
    }

    deinit {
        for p in [want, tau, cur, on, byp, fade, fr, co, z, dly, ldl, red, work, hallDl, odl] { p.deallocate() }
        for p in [preL, preR, postL, postR, lay, drop] { p.deallocate() }
        wpos.deallocate()
    }

    /** the parameters of core.ts's NEUTRAL (+ loudness match 1, no Max) */
    func neutral() {
        for i in 0..<10 { want[i] = 0 }
        for j in 0..<5 { want[EnhDSP.NOTCH + j * 3] = 1000; want[EnhDSP.NOTCH + 1 + j * 3] = 6; want[EnhDSP.NOTCH + 2 + j * 3] = 0 }
        for i in [EnhDSP.MUD, EnhDSP.MID, EnhDSP.ESS, EnhDSP.SPRES, EnhDSP.SLOW, EnhDSP.WIDTH, EnhDSP.DROPLO] { want[i] = 0 }
        want[EnhDSP.SDROP] = 1
        want[EnhDSP.BASS] = 0; want[EnhDSP.EX] = 0; want[EnhDSP.BWE] = 0; want[EnhDSP.EXHP] = 3200; want[EnhDSP.BWEFC] = 16000
        want[EnhDSP.STAGE] = 1; want[EnhDSP.SATG] = 0; want[EnhDSP.TOPG] = 0; want[EnhDSP.MK] = 1
        want[EnhDSP.DSAMT] = 0.6; want[EnhDSP.HALLG] = 0
        want[EnhDSP.CLEAN] = 0; want[EnhDSP.LIFT] = 0; want[EnhDSP.AIR] = 0
        want[EnhDSP.WARM] = 0; want[EnhDSP.SILK] = 0; want[EnhDSP.SAIR] = 0; want[EnhDSP.GUARD] = 0; want[EnhDSP.MUDCUT] = 0
        for i in EnhDSP.KUP...EnhDSP.BODY { want[i] = 0 }
    }

    func prepare(sampleRate: Double) {
        sr = sampleRate
        for i in 0..<EnhDSP.nP { cur[i] = want[i] }
        let B = EnhDSP.BW
        setF(22, .lowpass, 120, B, 0); setF(23, .highpass, 30, B, 0); setF(24, .highpass, 90, B, 0); setF(25, .lowpass, 320, B, 0)
        setF(27, .highpass, 5000, B, 0); setF(28, .highpass, 5000, B, 0)
        setF(33, .lowpass, 400, B, 0); setF(66, .lowpass, 150, B, 0); setF(34, .highpass, 4500, B, 0); setF(35, .lowpass, 10000, B, 0)
        setF(36, .highpass, 300, B, 0); setF(37, .lowpass, 3000, B, 0); setF(38, .peaking, 6800, 1.1, 0)
        setF(39, .lowpass, 150, B, 0)
        setF(46, .highpass, 20, B, 0)
        setF(51, .lowpass, 120, B, 0); setF(52, .lowpass, 24, B, 0); setF(53, .lowpass, 3.5, B, 0)
        setF(54, .highpass, 2600, B, 0); setF(55, .lowpass, 40, B, 0); setF(56, .lowpass, 5, B, 0)
        setF(57, .highpass, 500, B, 0); setF(58, .lowpass, 2200, B, 0); setF(59, .lowpass, 3, B, 0)
        setF(60, .highpass, 170, B, 0); setF(61, .lowpass, 400, B, 0); setF(62, .lowpass, 3, B, 0)
        setF(63, .highpass, 2400, B, 0); setF(64, .lowpass, 5000, B, 0); setF(65, .lowpass, 3, B, 0) // slow: they judge the sound, not the single hit
        setF(77, .lowpass, 190, B, 0); setF(78, .lowpass, 190, B, 0)
        setF(79, .highpass, 350, B, 0); setF(80, .lowpass, 9000, B, 0)
        limLow.prepare(sampleRate); limHit.prepare(sampleRate); limEnd.prepare(sampleRate)
        setF(42, .lowpass, 14, B, 0); setF(43, .lowpass, 14, B, 0) // an S lasts 80 ms and is caught, a hi-hat is over before
        setF(44, .highpass, 220, 0.6, 0); setF(45, .lowpass, 5200, 0.6, 0)
        setF(68, .highpass, 250, -5.7201, 0); setF(69, .highpass, 250, B, 0); setF(70, .highpass, 250, 5.7201, 0)
        setF(71, .lowpass, 1200, B, 0); setF(72, .highpass, 400, B, 0); setF(73, .lowpass, 4500, B, 0)
        setF(74, .highpass, 5500, B, 0); setF(75, .highpass, 10000, B, 0); setF(76, .highpass, 10000, B, 0)
        let w0 = Double.pi * 6800 / (sampleRate / 2)
        dsC = cos(w0); dsA = sin(w0) / (2 * 1.1)
        hallN = max(1, min(4095, Int((0.03 * sampleRate).rounded())))
        hall.prepare(sampleRate: sampleRate)
        coefs()
    }

    private func setF(_ i: Int, _ k: WABiquad.Kind, _ f: Double, _ q: Double, _ g: Double) {
        let c = WABiquad.coefs(k, f: f, q: q, gain: g, sr: sr)
        co[i * 5] = c.0; co[i * 5 + 1] = c.1; co[i * 5 + 2] = c.2; co[i * 5 + 3] = c.3; co[i * 5 + 4] = c.4
    }

    /** the filters that follow the parameters (once per 128 samples) */
    private func coefs() {
        for (i, b) in EnhDSP.eqBands.enumerated() { setF(i, b.2, b.0, b.1, cur[i]) }
        for j in 0..<5 { setF(10 + j, .peaking, cur[EnhDSP.NOTCH + j * 3], cur[EnhDSP.NOTCH + 1 + j * 3], cur[EnhDSP.NOTCH + 2 + j * 3]) }
        let k = max(0.04, min(4, fr.pointee))
        setF(15, .peaking, 320 * k, 1.0, cur[EnhDSP.MUD])
        setF(16, .peaking, 3000 * k, 0.9, cur[EnhDSP.MID])
        setF(17, .peaking, 7000 * k, 1.6, cur[EnhDSP.ESS])
        setF(18, .lowshelf, 110, 0.7071, cur[EnhDSP.SLOW])
        setF(19, .highshelf, 2000, 0.7, cur[EnhDSP.WIDTH])
        setF(20, .peaking, 2500 * k, 0.8, cur[EnhDSP.SPRES])
        setF(21, .lowshelf, 90, 0.7071, cur[EnhDSP.DROPLO])
        setF(67, .highshelf, 8000, 0.7071, cur[EnhDSP.SAIR])
        setF(81, .highshelf, 400, 0.7071, cur[EnhDSP.SBODY])
        setF(82, .peaking, 170, 0.7, cur[EnhDSP.BODY])
        setF(26, .highpass, cur[EnhDSP.EXHP], EnhDSP.BW, 0)
        let fc = cur[EnhDSP.BWEFC]
        setF(29, .highpass, fc / 2, EnhDSP.BW, 0); setF(30, .lowpass, fc, EnhDSP.BW, 0)
        setF(31, .highpass, fc, EnhDSP.BW, 0); setF(32, .highpass, fc, EnhDSP.BW, 0)
    }

    @inline(__always) private func bq(_ f: Int, _ ch: Int, _ x: Double) -> Double {
        let c = co + f * 5, s = z + f * 4 + ch * 2
        let y = c[0] * x + s[0]
        s[0] = c[1] * x - c[3] * y + s[1]
        s[1] = c[2] * x - c[4] * y
        return y
    }

    @inline(__always) private func late(_ r: Int, _ x: Double, _ d: Int) -> Double {
        let q = odl + r * 256
        q[op] = x
        return q[(op - d) & 255]
    }

    /** WebAudio's |x| wave shaper (curve clamps at ±1). The bass layer uses it as it is: its input is low-passed, so there
        is nothing to alias, and it stays exactly on the kick */
    @inline(__always) private static func soft(_ v: Double) -> Double {
        let u = max(-1, min(1, v))
        return (u * u + 0.0036).squareRoot() - 0.06
    }

    /** the layers of the highs (exciter, bandwidth, silk): 2× oversampled with real anti-alias filters up and down, and exactly as late as the look-ahead (176 samples),
        so new sparkle sits on the hit that made it */
    @inline(__always) private func sparkle(_ r: Int, _ x: Double) -> Double {
        let (a, b) = hb1[r].up(late(r, x, 153))
        return hb1[r].down(EnhDSP.soft(a), EnhDSP.soft(b))
    }

    /** tube warmth: even and a few odd harmonics of the voice and instrument body; the bass is kept out of the curve
        (it would modulate the voice), and the band is low enough to need no oversampling */
    @inline(__always) private func tube(_ ch: Int, _ x: Double) -> Double {
        let h: Double = bq(70, ch, bq(69, ch, bq(68, ch, x)))
        let u: Double = max(-1, min(1, bq(71, ch, h)))
        let y: Double = 0.6 * EnhDSP.soft(u) + 0.4 * u * abs(u)
        return bq(73, ch, bq(72, ch, y))
    }

    /** the lows never take the whole room: their peaks (LP 150) are rounded off smoothly, and what that adds stays under 400 Hz;
        voice and highs never touch the curve. → what to add */
    @inline(__always) private func kickClip(_ ch: Int, _ x: Double) -> Double {
        let u: Double = max(-3, min(3, bq(66, ch, x)))
        let a: Double = abs(u)
        var y = 0.0
        if a > 0.7 {
            let c: Double = 0.7 + 0.25 * tanh((a - 0.7) / 0.25)
            y = u < 0 ? a - c : c - a
        }
        return bq(33, ch, y)
    }

    /** the gain the lows alone would need so that this sample fits under the ceiling (1 = nothing, or the lows are not to blame) */
    @inline(__always) private func lowNeed(_ x: Double, _ lo: Double) -> Double {
        let a: Double = abs(x)
        if a <= 0.966 || x * lo <= 0 { return 1 }
        return min(1, max(0.05, 1 - (a - 0.966) / abs(lo)))
    }

    /** how far a hit stands over the music around it (dB) */
    @inline(__always) private func hitOver(_ f: Double, _ s: Double) -> Double {
        8.686 * log((max(0, f) + 0.002) / (max(0, s) + 0.002))
    }
    /** → its gain: up on the hit, a little down between the hits */
    @inline(__always) private func hitGain(_ d: Double, _ rise: Double, _ top: Double, _ low: Double) -> Double {
        d > 0 ? min(1, max(0, d - 0.6) * rise) * top : max(-1, d * 0.1) * low
    }
    /** the hall makes way for a hit and blooms in the gap behind it */
    @inline(__always) private func hallMove(_ d: Double) -> Double { d > 0 ? -0.35 * min(1, d / 5) : 0.3 * min(1, -d / 5) }
    /** quick up, soft back: the gain must not tremble with the bass wave itself */
    @inline(__always) private func hitGlide(_ y: Double, _ x: Double) -> Double { y + (x - y) * (x > y ? 0.1 : 0.005) }

    /** the de-esser's gain computer (desktop dsK curve): S band envelope − 0.6 × reference envelope → dB ≤ 0 */
    @inline(__always) private func dsCurve(_ d: Double) -> Double { -min(10, max(0, min(1, d)) * 140) }

    /** the 6.8 kHz dip with this sample's gain (WebAudio computes an a-rate biquad gain per sample too) */
    @inline(__always) private func dsSet(_ gdb: Double) {
        let A = pow(10, gdb / 40)
        let a0 = 1 + dsA / A
        let c = co + 38 * 5
        c[0] = (1 + dsA * A) / a0; c[1] = -2 * dsC / a0; c[2] = (1 - dsA * A) / a0; c[3] = -2 * dsC / a0; c[4] = (1 - dsA / A) / a0
    }

    /** detector envelope: band of the core → |x| → low-pass, both channels averaged (WebAudio mixes them down for a gain) */
    @inline(__always) private func det(_ a: Int, _ b: Int, _ e: Int, _ l: Double, _ r: Double) -> Double {
        var x = bq(a, 0, l), y = bq(a, 1, r)
        x = bq(b, 0, x); y = bq(b, 1, y)
        return (bq(e, 0, min(abs(x), 1)) + bq(e, 1, min(abs(y), 1))) * 0.5
    }
    @inline(__always) private func up(_ x: Double, _ k: Double, _ top: Double) -> Double { min(top, max(0, x) * k) }

    /** what the clipper takes away (the desktop's topSh) */
    @inline(__always) private func topClip(_ x: Double) -> Double {
        let a = abs(x)
        if a <= 0.7 { return 0 }
        let y: Double = 0.7 + 0.28 * tanh((a - 0.7) / 0.28)
        return x < 0 ? a - y : y - a
    }

    /** in place on the (non-interleaved float) buffers */
    func process(_ abl: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard list.count > 0, let pl = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let pr = list.count > 1 ? (list[1].mData?.assumingMemoryBound(to: Float.self) ?? pl) : pl
        let enabled = on.pointee > 0.5
        let L = EnhDSP.lat
        if !enabled && wet == 0 {
            // off: only the dry delay runs (the latency never changes, switching on never jumps)
            running = false
            var w = wpos.pointee
            for i in 0..<frames {
                let k = w & (EnhDSP.ringN - 1); w &+= 1
                preL[k] = pl[i]; preR[k] = pr[i]; postL[k] = pl[i]; postR[k] = pr[i]
                let a = dly[dp], b = dly[L + dp]
                dly[dp] = Double(pl[i]); dly[L + dp] = Double(pr[i])
                pl[i] = Float(a); pr[i] = Float(b)
                dp += 1; if dp == L { dp = 0 }
            }
            wpos.pointee = w
            red.pointee = 0; work[0] = 0; work[1] = 0
            return
        }
        if !running {
            // switching on: no stale filter state from the last time
            running = true
            z.update(repeating: 0, count: EnhDSP.nF * 4)
            for h in hb1 { h.reset() }
            hallRun = false
            odl.update(repeating: 0, count: 8 * 256)
            ldl.update(repeating: 0, count: 2 * EnhDSP.la); lp = 0
            limLow.reset(); limHit.reset(); limEnd.reset()
            for a in ap { a.reset() }
            kickNow = 0; snapNow = 0; duckTo = 1; duckNow = 1
            for i in 0..<EnhDSP.nP { cur[i] = want[i] }
        }
        let held = EnhDSP.cmp.pointee > 0.5
        let tgt = enabled && byp.pointee < 0.5 && !held ? 1.0 : 0.0
        let wStep = 1 / (max(0.01, held ? 0.05 : fade.pointee) * sr)
        let LA = EnhDSP.la
        var w = wpos.pointee
        var gSum = 0.0, lowSum = 0.0, workSum = 0.0
        let N = EnhDSP.ringN, LN = EnhDSP.layN, DN = EnhDSP.dropN
        var start = 0
        while start < frames {
            let n = min(128, frames - start)
            let dt = Double(n) / sr
            for i in 0..<EnhDSP.nP { cur[i] += (want[i] - cur[i]) * (1 - exp(-dt / max(1e-4, tau[i]))) }
            coefs()
            let bassG = cur[EnhDSP.BASS], exG = cur[EnhDSP.EX], bweG = cur[EnhDSP.BWE]
            let topG = cur[EnhDSP.TOPG], satG = cur[EnhDSP.SATG], stage = cur[EnhDSP.STAGE], dsAmt = cur[EnhDSP.DSAMT], hallG = cur[EnhDSP.HALLG]
            let sDrop = cur[EnhDSP.SDROP]
            let mk = cur[EnhDSP.MK]
            let clean = cur[EnhDSP.CLEAN], lift = cur[EnhDSP.LIFT], airAmt = cur[EnhDSP.AIR]
            let warmG = cur[EnhDSP.WARM], silkG = cur[EnhDSP.SILK], guardAmt = cur[EnhDSP.GUARD], mudCut = cur[EnhDSP.MUDCUT]
            let kUp = cur[EnhDSP.KUP], kDn = cur[EnhDSP.KDN], sUp = cur[EnhDSP.SUP], sDn = cur[EnhDSP.SDN], spread = cur[EnhDSP.SPREAD]
            // Ultra / Max: 1 = the peaks of the lows are rounded off, 0 = Lite; it glides, so a mode change never clicks
            let mix: Double = min(1, satG * 0.5)
            let hallOn = hallG > 1e-5 && hall.isReady
            if hallOn && !hallRun { hall.reset(); hallDl.update(repeating: 0, count: 2 * 4096); hallRun = true }
            if !hallOn { hallRun = false }
            for i in start..<(start + n) {
                let xl = Double(pl[i]), xr = Double(pr[i])
                op = (op + 1) & 255
                let dl = dly[dp], dr = dly[L + dp]
                dly[dp] = xl; dly[L + dp] = xr
                var l = bq(46, 0, xl), r = bq(46, 1, xr)
                for f in 0..<15 { l = bq(f, 0, l); r = bq(f, 1, r) }
                // M/S: M = (L+R)/2, S = (L−R)/2 → back: L = M+S, R = M−S; then the Max drop sub shelf on both channels
                let mid = bq(17, 0, bq(16, 0, bq(15, 0, (l + r) * 0.5)))
                let side0: Double = bq(67, 0, bq(20, 0, bq(19, 0, bq(18, 0, (l - r) * 0.5)))) * sDrop
                // stereo fill: a time-smeared copy of the middle (350 Hz – 9 kHz) goes left and, turned over, right
                var fill: Double = bq(80, 0, bq(79, 0, mid))
                fill = ap[0].step(fill); fill = ap[1].step(fill); fill = ap[2].step(fill); fill = ap[3].step(fill)
                let side: Double = bq(81, 0, side0) + fill * spread
                var oL = bq(21, 0, mid + side), oR = bq(21, 1, mid - side)
                // harmonic layers from the core
                // a silent layer costs nothing (its gain ramps up from 0, so the skipped state never clicks)
                var bL = 0.0, bR = 0.0, eL = 0.0, eR = 0.0, wL = 0.0, wR = 0.0
                var tuL = 0.0, tuR = 0.0, siL = 0.0, siR = 0.0
                if bassG > 1e-5 {
                    bL = bq(25, 0, bq(24, 0, EnhDSP.soft(bq(23, 0, bq(22, 0, l))))) * bassG
                    bR = bq(25, 1, bq(24, 1, EnhDSP.soft(bq(23, 1, bq(22, 1, r))))) * bassG
                }
                if exG > 1e-5 {
                    eL = bq(28, 0, bq(27, 0, sparkle(2, bq(26, 0, l)))) * exG
                    eR = bq(28, 1, bq(27, 1, sparkle(3, bq(26, 1, r)))) * exG
                }
                if bweG > 1e-5 {
                    wL = bq(32, 0, bq(31, 0, sparkle(4, bq(30, 0, bq(29, 0, l))))) * bweG
                    wR = bq(32, 1, bq(31, 1, sparkle(5, bq(30, 1, bq(29, 1, r))))) * bweG
                }
                if warmG > 1e-5 { tuL = tube(0, l) * warmG; tuR = tube(1, r) * warmG }
                if silkG > 1e-5 {
                    siL = bq(76, 0, bq(75, 0, sparkle(6, bq(74, 0, l)))) * silkG
                    siR = bq(76, 1, bq(75, 1, sparkle(7, bq(74, 1, r)))) * silkG
                }
                // Ultra Max · drop detector: bass of the core (before any boost), mono like the analyser
                let dv = (bq(39, 0, l) + bq(39, 1, r)) * 0.5
                // detectors on the core (they run 4 ms ahead of the sound they move)
                let k0L = min(abs(bq(51, 0, l)), 1), k0R = min(abs(bq(51, 1, r)), 1)
                let kF: Double = (bq(52, 0, k0L) + bq(52, 1, k0R)) * 0.5, kS: Double = (bq(53, 0, k0L) + bq(53, 1, k0R)) * 0.5
                let n0L = min(abs(bq(54, 0, l)), 1), n0R = min(abs(bq(54, 1, r)), 1)
                let nF1: Double = (bq(55, 0, n0L) + bq(55, 1, n0R)) * 0.5, nS1: Double = (bq(56, 0, n0L) + bq(56, 1, n0R)) * 0.5
                let body = det(57, 58, 59, l, r), mudE = det(60, 61, 62, l, r), presE = det(63, 64, 65, l, r)
                // Σ
                let sL: Double = oL + bL + tuL, sR: Double = oR + bR + tuR
                let hiL: Double = eL + wL + siL, hiR: Double = eR + wR + siR // already as late as the look-ahead
                var tL = sL, tR = sR
                // de-esser: acts only while the 4.5–10 kHz band of the core is louder than 0.6 × its 300 Hz–3 kHz band
                let sbL: Double = bq(35, 0, bq(34, 0, l)), sbR: Double = bq(35, 1, bq(34, 1, r))
                let rbL: Double = bq(37, 0, bq(36, 0, l)), rbR: Double = bq(37, 1, bq(36, 1, r))
                let seL: Double = bq(42, 0, min(abs(sbL), 1)), seR: Double = bq(42, 1, min(abs(sbR), 1))
                let reL: Double = bq(43, 0, min(abs(rbL), 1)), reR: Double = bq(43, 1, min(abs(rbR), 1))
                let sib: Double = (seL + seR) * 0.5, ref: Double = (reL + reR) * 0.5
                dsSet(dsCurve(sib - 0.6 * ref) * dsAmt)
                // the bands move at the control rate of 16 samples (0.4 ms), far faster than their envelopes
                if i & 15 == 0 {
                    setF(47, .peaking, 260, 0.9, -up(mudE - 1.2 * body, 160, 4) * mudCut)
                    let dip: Double = -up(presE - 0.55 * body, 150, 5) * clean
                    setF(48, .peaking, 3400, 1.0, dip + up(0.3 * body - presE, 110, 3) * lift)
                    // black background: almost no highs in the source (pauses, tails, hiss) → the top octave gives back up to 4 dB
                    let quiet: Double = max(0, min(1, (0.015 - (nF1 + nS1) * 0.5) / 0.011))
                    let airDb: Double = up(0.2 * ref - sib, 110, 3) * airAmt - 4 * quiet * guardAmt
                    setF(49, .highshelf, 10500, 0.7071, airDb)
                    let kOver: Double = hitOver(kF, kS), sOver: Double = hitOver(nF1, nS1)
                    kickNow = hitGlide(kickNow, hitGain(kOver, 0.2, kUp, kDn))
                    snapNow = hitGlide(snapNow, hitGain(sOver, 0.16, sUp, sDn))
                    duckTo = 1 + hallMove(kOver) + hallMove(sOver)
                    setF(40, .lowshelf, 170, 0.7071, kickNow)
                    setF(41, .highshelf, 2000, 0.7071, snapNow)
                }
                let qL: Double = ldl[lp] + hiL, qR: Double = ldl[LA + lp] + hiR
                ldl[lp] = tL; ldl[LA + lp] = tR
                lp += 1; if lp == LA { lp = 0 }
                tL = bq(41, 0, bq(40, 0, bq(38, 0, bq(49, 0, bq(48, 0, bq(47, 0, qL))))))
                tR = bq(41, 1, bq(40, 1, bq(38, 1, bq(49, 1, bq(48, 1, bq(47, 1, qR))))))
                // concert hall from Σ, added after the hits so nothing chops its tail; its sides are stronger than its middle:
                // the stage stays in front, the room goes around you
                var hL = 0.0, hR = 0.0
                if hallOn {
                    let j = hallP, k0 = (hallP - hallN) & 4095
                    hallDl[j] = sL; hallDl[4096 + j] = sR
                    let pl0 = bq(44, 0, hallDl[k0]), pr0 = bq(44, 1, hallDl[4096 + k0])
                    hallP = (hallP + 1) & 4095
                    let (yl0, yr0) = hall.step(Float(pl0), Float(pr0))
                    duckNow += (duckTo - duckNow) * 0.004
                    let wl: Double = bq(45, 0, Double(yl0)) * hallG * duckNow, wr: Double = bq(45, 1, Double(yr0)) * hallG * duckNow
                    hL = 1.15 * wl - 0.35 * wr; hR = 1.15 * wr - 0.35 * wl
                }
                oL = bq(82, 0, (tL + hL) * mk) * stage
                oR = bq(82, 1, (tR + hR) * mk) * stage
                oL += kickClip(0, oL) * mix; oR += kickClip(1, oR) * mix
                // look-ahead limiter, three stages: whatever the bass pushes over the top, the bass alone gives back …
                let needL: Double = lowNeed(oL, bq(77, 0, oL)), needR: Double = lowNeed(oR, bq(77, 1, oR))
                let g0: Double = limLow.step(oL, oR, key: 1 / min(needL, needR))
                let aL: Double = limLow.outL, aR: Double = limLow.outR
                let cL: Double = aL + bq(78, 0, aL) * (g0 - 1), cR: Double = aR + bq(78, 1, aR) * (g0 - 1)
                // … the tips above 0.7 are rounded off softly (mastering clipper), so the limiter need not turn the whole song down …
                let mL: Double = cL + topClip(cL) * topG, mR: Double = cR + topClip(cR) * topG
                // … a single hit is over in a few ms, so the music behind it stays loud, and the last stage catches the rest
                let g1: Double = limHit.step(mL, mR, key: max(abs(mL), abs(mR)))
                let nL: Double = limHit.outL * g1, nR: Double = limHit.outR * g1
                let g2: Double = limEnd.step(nL, nR, key: max(abs(nL), abs(nR)))
                let yl = limEnd.outL * g2, yr = limEnd.outR * g2
                gSum += g2; lowSum += g0
                workSum += g1 * g2 * (1 - 0.4 * (1 - g0))
                dp += 1; if dp == L { dp = 0 }
                // measurement rings
                let k = w & (N - 1)
                preL[k] = Float(xl); preR[k] = Float(xr); postL[k] = Float(yl); postR[k] = Float(yr)
                let kl2 = w & (LN - 1)
                lay[kl2] = Float((bL + bR) * 0.5); lay[LN + kl2] = Float((eL + eR) * 0.5); lay[2 * LN + kl2] = Float((wL + wR) * 0.5)
                lay[3 * LN + kl2] = Float((tuL + tuR) * 0.5); lay[4 * LN + kl2] = Float((siL + siR) * 0.5)
                drop[w & (DN - 1)] = Float(dv)
                w &+= 1
                wet = tgt > wet ? min(tgt, wet + wStep) : max(tgt, wet - wStep)
                pl[i] = Float(dl * (1 - wet) + yl * wet)
                pr[i] = Float(dr * (1 - wet) + yr * wet)
            }
            start += n
        }
        wpos.pointee = w
        // average reduction, like the desktop's analyser
        let now = 20 * log10(max(1e-3, gSum / Double(max(1, frames))))
        red.pointee += (now - red.pointee) * min(1, Double(frames) / (0.1 * sr))
        let al: Double = 1 - exp(-Double(frames) / sr / 1.64), cnt = Double(max(1, frames))
        work[0] += (20 * log10(max(1e-3, workSum / cnt)) - work[0]) * al
        work[1] += (20 * log10(max(1e-3, lowSum / cnt)) - work[1]) * al
    }
}

/** One look-ahead stage: the highest key of the next H samples is known before it plays, and exactly the gain that keeps it
 *  under the ceiling is held; nothing else is squashed. A Hann window of H taps smooths the gain. */
final class EnhLimiter {
    static let R = 4096
    private let H: Int, release: Double, ceiling: Double, floor: Double
    private let mx = (0..<12).map { _ in UnsafeMutablePointer<Double>.allocate(capacity: EnhLimiter.R) }
    private let gain: UnsafeMutablePointer<Double>, win: UnsafeMutablePointer<Double>, dl: UnsafeMutablePointer<Double>
    private var p = 0, q = 0
    private var fade = [Double](repeating: 1, count: 12)
    private(set) var outL = 0.0, outR = 0.0

    /** H: look-ahead (a power of two); floor: the least gain of this stage */
    init(_ h: Int, release: Double, ceiling: Double, floor: Double) {
        H = h; self.release = release; self.ceiling = ceiling; self.floor = floor
        gain = .allocate(capacity: 2 * h); win = .allocate(capacity: h); dl = .allocate(capacity: 2 * h)
        for i in 0..<h { win[i] = (1 - cos(2 * Double.pi * (Double(i) + 0.5) / Double(h))) / Double(h) }
        for m in mx { m.initialize(repeating: 0, count: EnhLimiter.R) }
        gain.initialize(repeating: 0, count: 2 * h); dl.initialize(repeating: 0, count: 2 * h)
    }
    deinit { for m in mx { m.deallocate() }; gain.deallocate(); win.deallocate(); dl.deallocate() }

    /** the first steps hold the peak for the whole look-ahead, the longer ones fade (the release) */
    func prepare(_ sr: Double) { for k in 0..<12 { fade[k] = (1 << k) < 4 * H ? 1 : exp(-Double(1 << k) / (release * sr)) } }
    func reset() {
        for m in mx { m.update(repeating: 0, count: EnhLimiter.R) }
        gain.update(repeating: 0, count: 2 * H); dl.update(repeating: 0, count: 2 * H)
        p = 0; q = 0; outL = 0; outR = 0
    }

    /** key: the level to keep under the ceiling → gain for the sample now at outL / outR (H samples late) */
    @inline(__always) func step(_ l: Double, _ r: Double, key: Double) -> Double {
        let M = EnhLimiter.R - 1
        var m = key
        // running maximum: each step doubles the window
        fade.withUnsafeBufferPointer { f in
            for k in 0..<12 {
                let b = mx[k]
                b[p] = m
                m = max(m, b[(p - (1 << k)) & M] * f[k])
            }
        }
        p = (p + 1) & M
        let d = min(1, ceiling / max(1e-6, m))
        gain[q] = max(floor, d) - 1; gain[q + H] = gain[q]
        var s = 0.0
        // the window is symmetric, so its direction does not matter
        vDSP_dotprD(gain + q + 1 - (q == H - 1 ? H : 0), 1, win, 1, &s, vDSP_Length(H))
        outL = dl[q]; outR = dl[H + q]
        dl[q] = l; dl[H + q] = r
        q = (q + 1) & (H - 1)
        return 1 + s
    }
}

/** Schroeder all-pass: every frequency stays as loud as it was, only its timing moves */
final class EnhAllpass {
    private let n: Int, g: Double
    private let b: UnsafeMutablePointer<Double>
    private var i = 0
    init(_ n: Int, _ g: Double) { self.n = n; self.g = g; b = .allocate(capacity: n); b.initialize(repeating: 0, count: n) }
    deinit { b.deallocate() }
    func reset() { b.update(repeating: 0, count: n); i = 0 }
    @inline(__always) func step(_ x: Double) -> Double {
        let y: Double = b[i] - g * x
        b[i] = x + g * y
        i += 1; if i == n { i = 0 }
        return y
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
    /** Ultra Max: extra dB per EQ band at full strength (desktop index.ts MAX_TILT) */
    static let maxTilt: [Double] = [0.4, 0.4, 0, 0, 0, 0.2, 0, -0.2, 0, 0.8]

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
    /** live layer, per deck: level taken back when the limiter works too hard; how much extra bass fits this song (0–1); the kick's rise,
        the stage's lift and the loudness on top (dB); what the stage gain is now; the file's own overs */
    private var ease = [1.0, 1.0], lows = [1.0, 1.0], kUpNow = [0.0, 0.0], liftNow = [0.0, 0.0], loudNow = [0.0, 0.0]
    private var stageNow = [1.0, 1.0], pkNow = [1.0, 1.0]
    /** song memory: the settled analysis (JSON) of the last 300 songs, so a known song is enhanced from its first second */
    private var memory = UserDefaults.standard.dictionary(forKey: "enhSongs1") as? [String: String] ?? [:]
    private var memOrder = UserDefaults.standard.stringArray(forKey: "enhSongs1Order") ?? []
    private var savedAt = [0.0, 0.0]
    /** Ultra Max (drop boost, punch, saturation, concert hall) */
    private var maxOn = false
    // per deck: what enhApply keeps for the 50 ms ticks
    private var bypass = [true, true]
    private var notchMax = [[Double]](repeating: [Double](repeating: 0, count: 5), count: 2)
    private var notchEx = [[Double]](repeating: [Double](repeating: 8, count: 5), count: 2)
    private var dropAmt = [0.0, 0.0]
    private var dropS = [-100.0, -100.0], dropL = [-100.0, -100.0], dropNow = [0.0, 0.0]
    private var fastW = [0, 0]
    private var fastTimer: DispatchSourceTimer?
    // scratch
    private var bufL = [Float](repeating: 0, count: EnhDSP.ringN), bufR = [Float](repeating: 0, count: EnhDSP.ringN)
    private let win: [Float]
    private let fft: FFTSetup?
    /** the resonance analyser (desktop rz: fftSize 4096 on the source, Blackman, no smoothing) */
    private let winRz: [Float]
    private let fftRz: FFTSetup?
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
        winRz = (0..<4096).map { n in
            let x = 2 * Double.pi * Double(n) / 4096
            return Float(0.42 - 0.5 * cos(x) + 0.08 * cos(2 * x))
        }
        fftRz = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))
    }

    func configure(on: Bool, ultra u: Bool, max mx: Bool, strength s: Double) {
        q.async { [self] in
            let reset = on != enabled || u != ultra
            let wasOn = enabled
            enabled = on; ultra = u; maxOn = u && mx; strength = max(0, min(1, s))
            if reset { _ = js?.evaluateScript("rst()") }
            for (n, d) in dsps.enumerated() {
                d.fade.pointee = 0.08
                if on && !wasOn { newSong(n) } // the engine starts over: the untouched song until it has decided
                d.on.pointee = on ? 1 : 0
            }
            if on && fastTimer == nil {
                let t = DispatchSource.makeTimerSource(queue: q)
                t.schedule(deadline: .now() + 0.05, repeating: 0.05)
                t.setEventHandler { [weak self] in self?.fastTick() }
                t.resume()
                fastTimer = t
            } else if !on, let t = fastTimer {
                t.cancel(); fastTimer = nil
            }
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
        let want = live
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
            ids[n] = id; stabW[n] = 0
            newSong(n)
        }
    }

    /** the desktop's enhNewSong: the untouched song (fade 60 ms) until the engine has decided, loudness match back to 1 */
    private func newSong(_ n: Int) {
        song[n] += 1; mkEst[n] = 0; mkN[n] = 0; tickN[n] = 0; lt[n] = nil; mk[n] = 1; dropL[n] = -100; dropNow[n] = 0; savedAt[n] = 0
        ease[n] = 1; lows[n] = 1; kUpNow[n] = 0; liftNow[n] = 0; loudNow[n] = 0; stageNow[n] = 1; pkNow[n] = 1
        if let m = memory[ids[n]] { _ = js?.objectForKeyedSubscript("seed")?.call(withArguments: [n, song[n], m]) }
        bypass[n] = true
        guard n < dsps.count else { return }
        let d = dsps[n]
        d.fade.pointee = 0.06; d.byp.pointee = 1
        for i in [EnhDSP.MUD, EnhDSP.MID, EnhDSP.ESS, EnhDSP.SPRES] { d.want[i] = 0 }
        d.want[EnhDSP.STAGE] = 1
        d.tau[EnhDSP.MK] = 0.08; d.want[EnhDSP.MK] = 1
    }

    private func copyRing(_ src: UnsafeMutablePointer<Float>, _ dst: inout [Float], end: Int) {
        let N = EnhDSP.ringN
        dst.withUnsafeMutableBufferPointer { d in
            for i in 0..<N { d[i] = src[(end - N + i) & (N - 1)] }
        }
    }

    private struct Side { var bark: [Double]; var ms, raw, pk, tp, corr, corrLo, sm, smH: Double; var clip: Int; var pow: [Double] }

    private func side(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, end: Int) -> Side {
        copyRing(l, &bufL, end: end); copyRing(r, &bufR, end: end)
        let N = EnhDSP.ringN, sr = 44100.0
        let nWin = min(N, Int((sr * 0.5).rounded())), nK = min(N, Int((sr * 0.4).rounded())), from = N - nWin
        var pk = 0.0, sL = 0.0, sR = 0.0, sLR = 0.0, mm = 0.0, ss = 0.0
        var lL = 0.0, lR = 0.0, l2L = 0.0, l2R = 0.0, cL = 0.0, cR = 0.0, cLR = 0.0
        var hm = 0.0, hs = 0.0, m1 = 0.0, m2 = 0.0, s1 = 0.0, s2 = 0.0
        let a = exp(-2 * Double.pi * 150 / sr)
        for i in from..<N {
            let l = Double(bufL[i]), r = Double(bufR[i])
            pk = max(pk, abs(l), abs(r))
            sL += l * l; sR += r * r; sLR += l * r
            let m = (l + r) * 0.5, s = (l - r) * 0.5
            mm += m * m; ss += s * s
            // second difference = the highs (≈ 8 – 16 kHz)
            let dm: Double = m - 2 * m1 + m2, ds: Double = s - 2 * s1 + s2
            m2 = m1; m1 = m; s2 = s1; s1 = s
            if i > from + 1 { hm += dm * dm; hs += ds * ds }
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
        let smH = ((10 * log10((hs + 1e-12) / (hm + 1e-12))) * 10).rounded() / 10
        return Side(bark: bark, ms: ms, raw: (mm + ss) / Double(nWin), pk: pk, tp: tp, corr: corr, corrLo: corrLo, sm: sm, smH: smH, clip: clip, pow: pow)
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
        var layers = [Double](repeating: 0, count: 5)
        let LN = EnhDSP.layN
        for j in 0..<5 {
            var s = 0.0
            for i in 0..<LN { let v = Double(d.lay[j * LN + i]); s += v * v }
            layers[j] = s / Double(LN)
        }
        // loudness match on the same 400 ms block before and after (only blocks above −50 LUFS count)
        if pre.ms > 1e-5 && post.ms > 1e-9 {
            // the hits need air above the music: while the limiter works more than 0.7 dB, the level gives way instead of the hits
            // (slowly, at most 1.4 dB; a file that is nothing but wall, up to 4.4 dB). A song with air left gets louder.
            let push: Double = min(1, loudNow[n] / 2.4)
            // the stronger Enhance is set, the more the limiter may work before the level gives way: it gets louder with the slider
            let rd: Double = d.work[0] + 0.8 * push, e0 = ease[n]
            let step: Double = rd < -2.6 ? 0.98 : e0 < 0.85 ? (rd > -2 ? 1.01 : 1) : rd < -0.7 ? 0.99 : rd > -0.5 ? 1.006 : 1
            ease[n] = max(rd < -2.6 || e0 < 0.85 ? 0.6 : 0.85 + 0.07 * push, min(1, e0 * step))
            // a file that goes over full scale itself is clipped by every device: a part of its overs is given back at once
            pkNow[n] = max(1, max(pre.pk, pkNow[n] * 0.995))
            // more bass must not push the voice down: where the middle sank further than the loudness says, half of it comes back
            let mid0: Double = pre.bark[4..<19].reduce(1e-12, +), mid1: Double = post.bark[4..<19].reduce(1e-12, +)
            let loud: Double = 10 * log10(pre.ms / post.ms), sunk: Double = 10 * log10(mid0 / mid1) - loud
            let back: Double = pow(10, 0.5 * max(0, min(4, sunk)) / 20)
            let extra: Double = pow(10, loudNow[n] / 20) * stageNow[n] / pow(pkNow[n], 0.15) // what the stage gain did is not taken back
            let ratio: Double = (pre.ms / post.ms).squareRoot() * back * ease[n] * extra
            let want = mk[n] * max(0.8, min(1.2, ratio))
            mkN[n] += 1
            mkEst[n] = mkEst[n] != 0 ? mkEst[n] + (want - mkEst[n]) * (mkN[n] < 6 ? 0.5 : 0.15) : want
            let m = max(0.3, min(1.6, mkEst[n]))
            if abs(m - mk[n]) > 0.002 { mk[n] = m; d.tau[EnhDSP.MK] = 0.3 }
            d.want[EnhDSP.MK] = m
        }
        func sd(_ s: Side) -> [String: Any] {
            ["bark": s.bark, "ms": s.ms, "raw": s.raw, "pk": s.pk, "tp": s.tp, "corr": s.corr, "corrLo": s.corrLo, "sm": s.sm, "smH": s.smH, "clip": s.clip]
        }
        var m: [String: Any] = ["deck": n, "t": 0, "song": song[n], "pre": sd(pre), "post": sd(post),
                                "layers": ["bass": layers[0], "ex": layers[1], "bwe": layers[2], "warm": layers[3], "silk": layers[4]],
                                "mk": mk[n], "red": (d.red.pointee * 10).rounded() / 10, "low": (d.work[1] * 100).rounded() / 100]
        if tickN[n] % 4 == 0, let l = lt[n] {
            let hz = 44100.0 / Double(EnhanceBrain.fftN)
            m["fine"] = ["cutoff": EnhanceBrain.cutoff(l, hz: hz), "res": res(l, hz: hz)] as [String: Any]
        }
        let opt: [String: Any] = ["mode": ultra ? "ultra" : "realtime", "strength": strength, "bpmConf": bpmConf[n],
                                  "maxMode": false, "boost": maxOn, "stem": NSNull()]
        guard let mj = try? JSONSerialization.data(withJSONObject: m), let oj = try? JSONSerialization.data(withJSONObject: opt),
              let ms = String(data: mj, encoding: .utf8), let os = String(data: oj, encoding: .utf8),
              let out = js?.objectForKeyedSubscript("upd")?.call(withArguments: [n, ms, os])?.toString(),
              let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
              let p = obj["p"] as? [String: Any] else { return }
        apply(p, to: d, n)
        func dbl(_ k: String) -> Double { (obj[k] as? NSNumber)?.doubleValue ?? 0 }
        let ready = obj["ready"] as? Bool ?? false
        let c = dbl("c"), b = (obj["b"] as? NSNumber)?.doubleValue ?? 1
        var r = Report()
        r.ready = ready
        r.lock = ready ? Int((c * (0.6 + 0.4 * b) * 100).rounded()) : 0
        r.seconds = dbl("s"); r.lufsOut = dbl("lo"); r.tpOut = dbl("tp"); r.cutoff = dbl("cut")
        if let eq = p["eq"] as? [Any] { r.eq = (0..<10).map { $0 < eq.count ? ((eq[$0] as? NSNumber)?.doubleValue ?? 0) : 0 } }
        if ready, c > 0.8, r.seconds > savedAt[n] + 30, !ids[n].isEmpty,
           let kept = js?.objectForKeyedSubscript("save")?.call(withArguments: [n])?.toString(), kept.hasPrefix("{") {
            savedAt[n] = r.seconds
            memory[ids[n]] = kept
            memOrder.removeAll { $0 == ids[n] }; memOrder.append(ids[n])
            while memOrder.count > 300 { memory[memOrder.removeFirst()] = nil }
            UserDefaults.standard.set(memory, forKey: "enhSongs1"); UserDefaults.standard.set(memOrder, forKey: "enhSongs1Order")
        }
        // stability counts only played time (rendered samples), from the moment the analysis is ready
        let dt = stabW[n] > 0 ? Double(end - stabW[n]) / 44100 : 0
        stabW[n] = end
        if ready { r.stab = stab[n].update(song: song[n], grip: Double(r.lock), dt: dt) } else { r.stab = stab[n].value }
        onReport?(n, r)
    }

    /** the desktop frame's enhApply: the same limits and glide times */
    private func apply(_ p: [String: Any], to d: EnhDSP, _ n: Int) {
        func num(_ x: Any?, _ a: Double, _ b: Double, _ def: Double) -> Double {
            guard let v = (x as? Double) ?? (x as? NSNumber)?.doubleValue, v.isFinite else { return def }
            return max(a, min(b, v))
        }
        func set(_ i: Int, _ v: Double, _ t: Double) { d.tau[i] = t; d.want[i] = v }
        let byp = (p["bypass"] as? Bool) ?? false
        if byp != bypass[n] {
            bypass[n] = byp
            d.fade.pointee = 0.12; d.byp.pointee = byp ? 1 : 0
        }
        // Ultra Max (desktop index.ts onMeas): scaled by the strength, more weight, nothing added to the highs
        let s = maxOn && !byp ? strength : 0
        func pv(_ k: String) -> Double { num(p[k], -1e9, 1e9, 0) }
        if let eq = p["eq"] as? [Any] {
            for i in 0..<10 {
                let g: Double? = i < eq.count ? num(eq[i], -1e9, 1e9, 0) + EnhanceBrain.maxTilt[i] * s : nil
                set(i, num(g, -12, 12, 0), 1.0)
            }
        }
        if let no = p["notch"] as? [Any] {
            for j in 0..<5 {
                let k = EnhDSP.NOTCH + j * 3
                if j < no.count, let o = no[j] as? [String: Any] {
                    set(k, num(o["f"], 100, 10000, 1000), 0.3); set(k + 1, num(o["q"], 1, 16, 6), 0.3)
                    notchMax[n][j] = num(o["g"], -8, 0, 0); notchEx[n][j] = num(o["ex"], 2, 30, 8)
                } else {
                    notchMax[n][j] = 0; set(k + 2, 0, 1.0)
                }
            }
        }
        let bass: Double = pv("bass")
        let ex: Double = pv("ex")
        let bwe: Double = pv("bwe")
        let wd: Double = s > 0 ? min(4, pv("width") + 0.8 * s) : pv("width")
        set(EnhDSP.BASS, num(bass, 0, 2, 0), 0.5)
        set(EnhDSP.EX, num(ex, 0, 2, 0), 0.5)
        set(EnhDSP.BWE, num(bwe, 0, 2, 0), 0.5)
        set(EnhDSP.WARM, num(p["warm"], 0, 2, 0), 0.5)
        set(EnhDSP.SILK, num(p["silk"], 0, 2, 0), 0.5)
        set(EnhDSP.SAIR, num(p["sideAir"], -6, 4, 0), 1.0)
        set(EnhDSP.GUARD, num(p["clean"], 0, 1, 0), 0.5)
        set(EnhDSP.EXHP, num(p["exHp"], 1000, 8000, 3200), 0.3)
        set(EnhDSP.BWEFC, num(p["bweFc"], 6000, 20000, 16000), 0.3)
        set(EnhDSP.WIDTH, num(wd, -6, 6, 0), 1.0)
        set(EnhDSP.SLOW, num(p["sideLowDb"], -4, 0, 0), 1.0)
        // the live layer (core.ts openUp): hits, body, stereo fill, concert hall and the arc of the song, all from one number
        let lv = p["live"] as? [String: Any] ?? [:]
        kUpNow[n] = num(lv["kUp"], 0, 10, 0); lows[n] = num(lv["lo"], 0, 1, 1)
        liftNow[n] = num(lv["lift"], 0, 4, 0); loudNow[n] = num(lv["loud"], 0, 3, 0)
        set(EnhDSP.KDN, num(lv["kDn"], 0, 8, 0), 0.5)
        set(EnhDSP.SUP, num(lv["sUp"], 0, 10, 0), 0.5); set(EnhDSP.SDN, num(lv["sDn"], 0, 6, 0), 0.5)
        set(EnhDSP.BODY, num(lv["body"], 0, 4, 0), 0.5); set(EnhDSP.SBODY, num(lv["sBody"], 0, 4, 0), 0.5)
        set(EnhDSP.SPREAD, num(lv["spread"], 0, 0.6, 0), 0.5)
        let rich = num(p["warm"], 0, 2, 0) > 0 // Ultra / Max are working (not Lite, not a song left alone)
        let cl: Double = min(1, num(p["clean"], 0, 1, 0) + 0.15 * s)
        set(EnhDSP.CLEAN, cl, 0.5); set(EnhDSP.MUDCUT, rich ? cl * 0.5 : cl, 0.5)
        set(EnhDSP.LIFT, num(p["lift"], 0, 1, 0) * (1 - 0.6 * s), 0.5); set(EnhDSP.AIR, num(p["air"], 0, 1.7, 0), 0.5)
        set(EnhDSP.DSAMT, 0.6 + 0.25 * s, 0.5)
        let clip: Double = max(0, min(1, (kUpNow[n] - 0.5) / 2))
        set(EnhDSP.TOPG, min(1, loudNow[n] / 0.7), 0.5)
        set(EnhDSP.SATG, 2 * clip, 0.5) // the peaks of the lows are rounded off
        let room: Double = num(lv["hall"], 0, 0.25, 0)
        set(EnhDSP.HALLG, room > 0.004 ? room : 0, 0.8) // Lite: the hall does not run
        dropAmt[n] = s
        dropSet(n)
        let f = p["focus"] as? [String: Any] ?? [:]
        set(EnhDSP.MID, num(f["mid"], 0, 3, 0), 0.06); set(EnhDSP.SPRES, num(f["side"], -1, 0, 0), 0.06)
        set(EnhDSP.MUD, num(f["mud"], -3.2, 0, 0), 0.06); set(EnhDSP.ESS, num(f["ess"], -1.8, 0, 0), 0.06)
    }

    /** the desktop's resonance detection itself (preload.cjs enhRes, run in JavaScriptCore) */
    private func res(_ pow: [Double], hz: Double) -> Any {
        guard let pj = try? JSONSerialization.data(withJSONObject: pow), let ps = String(data: pj, encoding: .utf8),
              let out = js?.objectForKeyedSubscript("res")?.call(withArguments: [ps, hz])?.toString(),
              let r = try? JSONSerialization.jsonObject(with: Data(out.utf8)) else { return [Any]() }
        return r
    }

    // ── every 50 ms (desktop enhDropTick + enhRingTick) ──
    private var fastMove = [0.0, 0.0]

    private func fastTick() {
        guard enabled else { return }
        let now = CACurrentMediaTime()
        for n in 0..<dsps.count {
            let d = dsps[n], end = d.wpos.pointee
            let moved = end != fastW[n] && end >= EnhDSP.ringN
            fastW[n] = end
            if moved { fastMove[n] = now }
            // paused / stopped (nothing rendered for a while): the drop boost lets go, like the desktop's paused video
            let playing = now - fastMove[n] < 0.25
            if !moved {
                if !playing && (dropNow[n] != 0 || stageNow[n] != 1) { dropNow[n] = 0; dropS[n] = dropL[n]; dropSet(n) }
                continue
            }
            dropTick(n)
            ringTick(n)
        }
    }

    /** Ultra Max · drop boost: bass level over ~0.3 s against the last ~12 s */
    private func dropTick(_ n: Int) {
        if bypass[n] || !(kUpNow[n] > 0) {
            if dropNow[n] != 0 || stageNow[n] != 1 { dropNow[n] = 0; dropS[n] = dropL[n]; dropSet(n) }
            return
        }
        let d = dsps[n], N = EnhDSP.dropN
        var e = 0.0
        for i in 0..<N { let v = Double(d.drop[i]); e += v * v }
        let db = 10 * log10(e / Double(N) + 1e-12)
        if dropL[n] < -90 { dropL[n] = db; dropS[n] = db }
        dropS[n] += (db - dropS[n]) * 0.16
        dropL[n] += (db - dropL[n]) * 0.004
        let want = max(0, min(1, (dropS[n] - dropL[n] - 1.5) / 4))
        dropNow[n] += (want - dropNow[n]) * (want > dropNow[n] ? 0.35 : 0.03)
        dropSet(n)
    }

    /** steady Max sub (up to +0.4 dB) plus up to +1.5 dB, 1.5× side and a little more punch on a drop */
    private func dropSet(_ n: Int) {
        let d = dsps[n], ma = dropAmt[n], x = dropNow[n] * ma
        d.tau[EnhDSP.DROPLO] = 0.05; d.want[EnhDSP.DROPLO] = (0.4 * ma + 1.5 * x) * lows[n]
        d.tau[EnhDSP.SDROP] = 0.05; d.want[EnhDSP.SDROP] = 1 + 0.5 * x
        d.tau[EnhDSP.KUP] = 0.05; d.want[EnhDSP.KUP] = kUpNow[n] * (1 + 0.25 * x)
        // the arc of a concert: a part without its bass (intro, break) steps back, and the drop that follows jumps out of it
        let calm: Double = max(0, min(1, (dropL[n] - dropS[n] - 2) / 8))
        let st: Double = pow(10, liftNow[n] * (0.3 * dropNow[n] - 0.75 * calm) / 20)
        d.tau[EnhDSP.STAGE] = st > stageNow[n] ? 0.04 : 0.6
        stageNow[n] = st; d.want[EnhDSP.STAGE] = st
    }

    /** resonances are cut while they ring: the short spectrum (4096) at each notch against its surroundings */
    private func ringTick(_ n: Int) {
        guard !bypass[n], notchMax[n].contains(where: { $0 < 0 }), let fftRz else { return }
        let d = dsps[n], end = d.wpos.pointee, M = 4096, H = M / 2, R = EnhDSP.ringN
        var x = [Float](repeating: 0, count: M)
        for i in 0..<M {
            let k = (end - M + i) & (R - 1)
            x[i] = (d.preL[k] + d.preR[k]) * 0.5 * winRz[i]
        }
        var re = [Float](repeating: 0, count: H), im = [Float](repeating: 0, count: H)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                x.withUnsafeBufferPointer { xp in
                    xp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: H) { vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(H)) }
                }
                vDSP_fft_zrip(fftRz, &sc, 1, 12, FFTDirection(FFT_FORWARD))
            }
        }
        // only ratios are used, so the scale does not matter
        var pw = [Double](repeating: 0, count: H)
        for k in 1..<H { pw[k] = Double(re[k]) * Double(re[k]) + Double(im[k]) * Double(im[k]) }
        let hz = 44100.0 / Double(M)
        for j in 0..<5 where notchMax[n][j] < 0 {
            let kf = EnhDSP.NOTCH + j * 3
            let fc = d.cur[kf], q = max(1e-4, d.cur[kf + 1])
            let w = max(hz, fc / (2 * q))
            let a = max(1, Int(floor(fc * 0.63 / hz))), b = min(H - 1, Int(ceil(fc * 1.59 / hz)))
            if a > b { continue }
            var nar = 0.0, nn = 0, bro = 0.0, bn = 0
            for i in a...b {
                let dist = abs(Double(i) * hz - fc)
                if dist <= w { nar += pw[i]; nn += 1 } else if dist > 2 * w { bro += pw[i]; bn += 1 }
            }
            if nn == 0 || bn == 0 { continue }
            let exS = 10 * log10((nar / Double(nn) + 1e-30) / (bro / Double(bn) + 1e-30))
            let span = max(1.5, 0.8 * notchEx[n][j] - 1)
            let amt = max(0, min(1, (exS - 1) / span))
            let g = notchMax[n][j] * (0.3 + 0.7 * amt)
            d.tau[kf + 2] = g < d.cur[kf + 2] ? 0.015 : 0.12
            d.want[kf + 2] = g
        }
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
