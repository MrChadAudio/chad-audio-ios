import Foundation
import AVFoundation
import Accelerate

// Offline analysis of a downloaded song (≈ 0.5 s per song, cached next to the audio file):
//   • tempo + beat grid + downbeats, where the sound starts / ends, the outro, the average loudness
//   • the key (chroma of real tone peaks against three key profiles – port of the desktop's songKey)
//   • the Intelligent Mixing Engine: spectral balance in 7 bands → gentle adaptive EQ + loudness-matched makeup
//   • an envelope at 10 frames/s (level, bass, centre / side presence = sung lines) – AI Transition 2.0 reads it
//     like the desktop's live telemetry, only the iPhone knows the whole song in advance
// The desktop measures most of this live while the songs play; here the whole file is on the phone.

struct SongEnvelope: Codable {
    var all: [Float]   // dB, 10 fps
    var lo: [Float]    // bass < 150 Hz (dB)
    var vm: [Float]    // centre presence 1–4 kHz (dB)
    var vs: [Float]    // side presence 1–4 kHz (dB)

    struct Stats { var allS, allL, loS, loL, voxS, voxL, vmS, vmL: Double }

    /** fast (0.4 s) and slow (≤ 10 s, from `since` on) averages at song time t – the desktop's telemetry */
    func stats(at t: Double, since: Double) -> Stats? {
        let n = all.count
        let i = Int(t * 10)
        guard i >= 1, i < n else { return nil }
        let s0 = max(0, min(i, Int(since * 10)))
        func mean(_ a: [Float], _ from: Int) -> Double {
            let lo = max(0, from)
            if lo > i { return Double(a[i]) }
            var s: Float = 0
            for k in lo...i { s += a[k] }
            return Double(s) / Double(i - lo + 1)
        }
        func vox(_ from: Int) -> Double {
            let lo = max(0, from)
            if lo > i { return Double(vm[i] - vs[i]) }
            var s: Float = 0
            for k in lo...i { s += vm[k] - vs[k] }
            return Double(s) / Double(i - lo + 1)
        }
        let f = i - 3, l = max(s0, i - 100)
        return Stats(allS: mean(all, f), allL: mean(all, l), loS: mean(lo, f), loL: mean(lo, l),
                     voxS: vox(f), voxL: vox(l), vmS: mean(vm, f), vmL: mean(vm, l))
    }
}

struct SongAnalysis: Codable {
    var dur: Double
    var bpm: Double          // 0 = no reliable beat
    var conf: Double         // comb contrast, > 1.5 is a clear beat
    var beat0: Double        // first beat (s)
    var bar0: Double         // first downbeat (s)
    var firstSound: Double
    var lastSound: Double
    var outroAt: Double      // where the outro starts (≥ 75 % of the song), = lastSound when there is none
    var lvlAvg: Double       // average level of the loud parts (dB)
    // v2
    var v: Int? = nil
    var key: Int? = nil      // 0 = C … 11 = B
    var minor: Bool? = nil
    var keyConf: Double? = nil
    var eq: [Double]? = nil  // smart EQ gains (dB) for the 7 bands at intensity 1
    var eqMakeup: Double? = nil
    var eqStyle: String? = nil
    var env: SongEnvelope? = nil

    static let version = 2

    /** stands in when a song's analysis isn't there: no beat grid, so the AI transition does a plain blend */
    static func plain(dur: Double, lvl: Double) -> SongAnalysis {
        SongAnalysis(dur: dur, bpm: 0, conf: 0, beat0: 0, bar0: 0, firstSound: 0, lastSound: dur, outroAt: dur, lvlAvg: lvl)
    }

    var beatSec: Double { bpm > 0 ? 60 / bpm : 0 }
    var hasBeat: Bool { bpm > 0 && conf >= 1.5 }
    var songKey: MusicKey? {
        guard let k = key, let m = minor, (keyConf ?? 0) > 0.02 else { return nil }
        return MusicKey(key: k, minor: m)
    }

    /** downbeat at or before t (or the first one) */
    func downbeat(atOrBefore t: Double) -> Double {
        guard hasBeat else { return t }
        let bar = beatSec * 4
        let k = floor((t - bar0) / bar)
        return max(bar0, bar0 + k * bar)
    }
    /** downbeat at or after t */
    func downbeat(atOrAfter t: Double) -> Double {
        guard hasBeat else { return t }
        let bar = beatSec * 4
        let k = ceil((t - bar0 - 0.001) / bar)
        return bar0 + max(0, k) * bar
    }
}

/** a key on the Camelot wheel (port of src/lib/theory.ts) */
struct MusicKey: Equatable {
    var key: Int
    var minor: Bool

    var camelot: (n: Int, l: Character) {
        let pc = (((minor ? key + 3 : key) % 12) + 12) % 12
        return (((pc * 7) % 12 + 7) % 12 + 1, minor ? "A" : "B")
    }
    var name: String { "\(camelot.n)\(camelot.l)" }

    enum Fit: String { case same, relative, neighbour, clash }
    static func fit(_ a: MusicKey, _ b: MusicKey) -> Fit {
        let x = a.camelot, y = b.camelot
        if x.n == y.n && x.l == y.l { return .same }
        if x.n == y.n { return .relative }
        let d = min((x.n - y.n + 12) % 12, (y.n - x.n + 12) % 12)
        if d == 1 && x.l == y.l { return .neighbour }
        return .clash
    }
}

/** Intelligent Mixing Engine bands (port of the desktop's EQ_BANDS) */
struct SmartBand {
    let lo: Double, hi: Double
    let type: AVAudioUnitEQFilterType
    let f: Float, bw: Float
    let ref: Double, tol: Double, up: Double, dn: Double
}
let SMART_BANDS: [SmartBand] = [
    SmartBand(lo: 20, hi: 60, type: .parametric, f: 45, bw: 1.5, ref: 3, tol: 4.5, up: 2.5, dn: -4),
    SmartBand(lo: 60, hi: 250, type: .parametric, f: 110, bw: 1.7, ref: 5, tol: 3.5, up: 3, dn: -4),
    SmartBand(lo: 250, hi: 500, type: .parametric, f: 340, bw: 1.4, ref: 2, tol: 3, up: 1.5, dn: -3.5),
    SmartBand(lo: 500, hi: 2000, type: .parametric, f: 1000, bw: 1.9, ref: 0, tol: 2.5, up: 1.5, dn: -2.5),
    SmartBand(lo: 2000, hi: 6000, type: .parametric, f: 3300, bw: 1.5, ref: -4, tol: 3, up: 2.5, dn: -3.5),
    SmartBand(lo: 6000, hi: 12000, type: .parametric, f: 8500, bw: 1.7, ref: -9, tol: 3.5, up: 2.5, dn: -3.5),
    SmartBand(lo: 12000, hi: 20000, type: .highShelf, f: 13000, bw: 1, ref: -17, tol: 4.5, up: 2, dn: -3),
]

final class SongAnalyzer {
    static let shared = SongAnalyzer()

    private var mem: [String: SongAnalysis] = [:]
    private var running = Set<String>()
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "chad.analyzer", qos: .utility)

    func cached(_ id: String) -> SongAnalysis? {
        if let a = lock.withLock({ mem[id] }) { return a }
        let url = Self.cacheURL(id)
        guard let data = try? Data(contentsOf: url), let a = try? JSONDecoder().decode(SongAnalysis.self, from: data),
              (a.v ?? 1) >= SongAnalysis.version else { return nil }
        lock.withLock { mem[id] = a }
        return a
    }

    /** start the analysis in the background (no-op when it is known or running) */
    func analyze(_ id: String, file: URL) {
        if cached(id) != nil { return }
        let go: Bool = lock.withLock {
            if running.contains(id) { return false }
            running.insert(id)
            return true
        }
        guard go else { return }
        queue.async {
            defer { _ = self.lock.withLock { self.running.remove(id) } }
            guard let a = Self.run(file) else { return }
            self.lock.withLock { self.mem[id] = a }
            if let data = try? JSONEncoder().encode(a) { try? data.write(to: Self.cacheURL(id), options: .atomic) }
        }
    }

    func forget(_ id: String) {
        lock.withLock { mem[id] = nil }
        try? FileManager.default.removeItem(at: Self.cacheURL(id))
    }

    static func cacheURL(_ id: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Audio", isDirectory: true).appendingPathComponent("\(id).ana.json")
    }

    // MARK: the analysis

    private static let FFT_LOG2: vDSP_Length = 13
    private static let FFT_N = 8192

    static func run(_ url: URL) -> SongAnalysis? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = f.processingFormat
        let sr = fmt.sampleRate
        let ch = Int(fmt.channelCount)
        let frames = f.length
        guard frames > Int64(sr * 5), let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536),
              let setup = vDSP_create_fftsetup(FFT_LOG2, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        // per hop (≈ 23 ms): full-band, low-band (< ~150 Hz) and centre / side presence (1–4 kHz) energy
        let hop = sr > 46000 ? 1024 + 90 : 1024
        let fps = sr / Double(hop)
        var eAll: [Float] = [], eLow: [Float] = [], eVM: [Float] = [], eVS: [Float] = []
        let cap = Int(Double(frames) / Double(hop)) + 2
        eAll.reserveCapacity(cap); eLow.reserveCapacity(cap); eVM.reserveCapacity(cap); eVS.reserveCapacity(cap)
        func pole(_ hz: Double) -> Float { Float(1 - exp(-2 * Double.pi * hz / sr)) }
        let aLow = pole(150), a1k = pole(1000), a4k = pole(4000)
        var lp: Float = 0, m1: Float = 0, m4: Float = 0, s1: Float = 0, s4: Float = 0
        var accA: Float = 0, accL: Float = 0, accM: Float = 0, accS: Float = 0, n = 0

        // spectrum every 0.5 s over the last 8192 samples (mono): smart EQ bands + chroma for the key
        let N = FFT_N
        var ring = [Float](repeating: 0, count: N)
        var ringW = 0, sinceFFT = 0, filled = 0
        let fftEvery = Int(sr * 0.5)
        var window = [Float](repeating: 0, count: N)
        vDSP_hann_window(&window, vDSP_Length(N), Int32(vDSP_HANN_NORM))
        var frame = [Float](repeating: 0, count: N)
        var re = [Float](repeating: 0, count: N / 2), im = [Float](repeating: 0, count: N / 2)
        var mags = [Float](repeating: 0, count: N / 2)
        var specT: [Double] = []            // time of each spectrum (s)
        var specBands: [[Double]] = []      // power per band per octave
        var specChroma: [[Double]] = []
        var specBass: [[Double]] = []
        let hz = sr / Double(N)

        func analyseSpectrum(at t: Double) {
            for i in 0..<N { frame[i] = ring[(ringW + i) % N] * window[i] }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: N / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(N / 2)) }
                    }
                    vDSP_fft_zrip(setup, &split, 1, FFT_LOG2, FFTDirection(FFT_FORWARD))
                    mags.withUnsafeMutableBufferPointer { mp in vDSP_zvmags(&split, 1, mp.baseAddress!, 1, vDSP_Length(N / 2)) }
                }
            }
            mags[0] = 0
            // band power per octave
            var bands: [Double] = []
            for b in SMART_BANDS {
                let i0 = max(1, Int((b.lo / hz).rounded())), i1 = min(N / 2 - 1, Int((b.hi / hz).rounded()))
                var p = 0.0
                if i1 >= i0 { for i in i0...i1 { p += Double(mags[i]) } }
                bands.append(p / log2(b.hi / b.lo))
            }
            // chroma from real tone peaks (drums, noise and reverb wash spread over all bins and don't count)
            func peaks(_ fLo: Double, _ fHi: Double) -> [Double] {
                var c = [Double](repeating: 0, count: 12)
                let k0 = max(2, Int(fLo / hz)), k1 = min(N / 2 - 2, Int(fHi / hz))
                guard k1 > k0 else { return c }
                for k in k0...k1 {
                    let m = Double(mags[k]).squareRoot()
                    let ml = Double(mags[k - 1]).squareRoot(), mr = Double(mags[k + 1]).squareRoot()
                    guard m > ml && m >= mr else { continue }
                    let h = max(3, Int((Double(k) * 0.12).rounded()))
                    var fl = 0.0, cnt = 0.0
                    for j in max(1, k - h)...min(N / 2 - 1, k + h) { fl += Double(mags[j]).squareRoot(); cnt += 1 }
                    fl /= cnt
                    guard m > 2 * fl else { continue }
                    let den = ml - 2 * m + mr
                    let d = den != 0 ? max(-0.5, min(0.5, (ml - mr) / (2 * den))) : 0
                    let fr = (Double(k) + d) * hz
                    let pc = ((Int((12 * log2(fr / 440)).rounded()) + 9) % 12 + 12) % 12
                    c[pc] += m - fl
                }
                let s = c.reduce(0, +)
                return s > 0 ? c.map { $0 / s } : c
            }
            specT.append(t)
            specBands.append(bands)
            specChroma.append(peaks(110, 2000))
            specBass.append(peaks(40, 220))
        }

        var sampleIdx = 0
        while f.framePosition < frames {
            buf.frameLength = 0
            do { try f.read(into: buf, frameCount: 65536) } catch { break }
            let len = Int(buf.frameLength)
            if len == 0 { break }
            guard let data = buf.floatChannelData else { break }
            for i in 0..<len {
                let l = data[0][i], r = ch > 1 ? data[1][i] : l
                let s = (l + r) * 0.5, side = (l - r) * 0.5
                lp += (s - lp) * aLow
                m1 += (s - m1) * a1k; m4 += (s - m4) * a4k
                s1 += (side - s1) * a1k; s4 += (side - s4) * a4k
                let bm = m4 - m1, bs = s4 - s1
                accA += s * s
                accL += lp * lp
                accM += bm * bm
                accS += bs * bs
                n += 1
                if n == hop {
                    let h = Float(hop)
                    eAll.append(accA / h); eLow.append(accL / h); eVM.append(accM / h); eVS.append(accS / h)
                    accA = 0; accL = 0; accM = 0; accS = 0; n = 0
                }
                ring[ringW] = s
                ringW = (ringW + 1) % N
                if filled < N { filled += 1 }
                sinceFFT += 1
                if sinceFFT >= fftEvery && filled == N {
                    sinceFFT = 0
                    analyseSpectrum(at: Double(sampleIdx) / sr)
                }
                sampleIdx += 1
            }
        }
        let H = eAll.count
        guard H > Int(fps * 5) else { return nil }
        let dur = Double(frames) / sr

        // levels in dB, sound start / end
        let db = eAll.map { 10 * log10(Double($0) + 1e-10) }
        let peak = db.max() ?? -100
        let floorDb = peak - 38
        let firstIdx = db.firstIndex { $0 > floorDb } ?? 0
        let lastIdx = db.lastIndex { $0 > floorDb } ?? (H - 1)
        let firstSound = Double(firstIdx) / fps
        let lastSound = Double(lastIdx + 1) / fps
        let loud = db[firstIdx...lastIdx].filter { $0 > peak - 30 }
        let lvlAvg = loud.isEmpty ? peak - 12 : loud.reduce(0, +) / Double(loud.count)

        // outro: from where (in the last part of the song) the 3 s smoothed level stays 6 dB under the average
        let win = max(1, Int(fps * 3))
        var smooth = [Double](repeating: -100, count: H)
        var acc: Double = 0
        for i in 0..<H {
            acc += db[i]
            if i >= win { acc -= db[i - win] }
            smooth[i] = acc / Double(min(i + 1, win))
        }
        var outroIdx = lastIdx
        let minIdx = Int(Double(H) * 0.75)
        var j = lastIdx
        while j > minIdx && smooth[j] < lvlAvg - 6 { j -= 1 }
        if j < lastIdx - Int(fps * 4) { outroIdx = j + 1 }
        let outroAt = Double(outroIdx) / fps

        // envelope at 10 fps for the transition controller
        var env = SongEnvelope(all: [], lo: [], vm: [], vs: [])
        let per = fps / 10
        var x = 0.0
        while Int(x + per) <= H {
            let a = Int(x), b = Int(x + per)
            var pa: Float = 0, pl: Float = 0, pm: Float = 0, ps: Float = 0
            for k in a..<b { pa += eAll[k]; pl += eLow[k]; pm += eVM[k]; ps += eVS[k] }
            let c = Float(b - a)
            func d(_ p: Float) -> Float { (10 * log10(p / c + 1e-10) * 10).rounded() / 10 }
            env.all.append(d(pa)); env.lo.append(d(pl)); env.vm.append(d(pm)); env.vs.append(d(ps))
            x += per
        }

        // tempo
        let tempo = tempoGrid(eAll: eAll, eLow: eLow, fps: fps, firstIdx: firstIdx, lastIdx: lastIdx)

        // the spectra inside the song (no silence)
        var useIdx: [Int] = []
        for (k, t) in specT.enumerated() where t > firstSound + 2 && t < lastSound - 1 {
            let hi = min(H - 1, Int(t * fps)), lo = max(0, hi - Int(fps * 0.19))
            if smooth[hi] > lvlAvg - 20 || db[lo] > lvlAvg - 20 { useIdx.append(k) }
        }
        if useIdx.isEmpty { useIdx = Array(specT.indices) }

        // key
        var chroma = [Double](repeating: 0, count: 12), bass = [Double](repeating: 0, count: 12)
        for k in useIdx { for i in 0..<12 { chroma[i] += specChroma[k][i]; bass[i] += specBass[k][i] } }
        let key = keyOfChroma(chroma, bass)

        // smart EQ: long-term balance, compared with the reference curve (same rules as the desktop)
        var bandAvg = [Double](repeating: 0, count: SMART_BANDS.count)
        for k in useIdx { for i in 0..<bandAvg.count { bandAvg[i] += specBands[k][i] } }
        // loudness range (EBU-LRA-like) from 3 s levels
        var st: [Double] = []
        var w = firstIdx
        while w + win < lastIdx { st.append(smooth[w + win]); w += win }
        st.sort()
        let lra = st.count >= 8 ? st[Int(Double(st.count) * 0.95) - 1] - st[Int(Double(st.count) * 0.1)] : 0
        let eq = smartEq(bandAvg, rhythmic: tempo.conf >= 1.5, lra: lra)

        var a = SongAnalysis(dur: dur, bpm: tempo.conf >= 1.5 ? tempo.bpm : 0, conf: tempo.conf, beat0: tempo.beat0, bar0: tempo.bar0,
                             firstSound: firstSound, lastSound: lastSound, outroAt: outroAt, lvlAvg: lvlAvg)
        a.v = SongAnalysis.version
        a.key = key.key; a.minor = key.minor; a.keyConf = key.conf
        a.eq = eq.gains; a.eqMakeup = eq.makeup; a.eqStyle = eq.style
        a.env = env
        return a
    }

    // MARK: tempo

    private static func tempoGrid(eAll: [Float], eLow: [Float], fps: Double, firstIdx: Int, lastIdx: Int) -> (bpm: Double, conf: Double, beat0: Double, bar0: Double) {
        let N = eAll.count
        // onset strength: rises of the log energy, bass weighted (kicks carry the beat)
        var onset = [Double](repeating: 0, count: N)
        var onsetLow = [Double](repeating: 0, count: N)
        for i in 1..<N {
            let dl = log(Double(eLow[i]) + 1e-9) - log(Double(eLow[i - 1]) + 1e-9)
            let da = log(Double(eAll[i]) + 1e-9) - log(Double(eAll[i - 1]) + 1e-9)
            onsetLow[i] = max(0, dl)
            onset[i] = max(0, dl) + 0.6 * max(0, da)
        }
        // remove the local mean so loud passages don't dominate
        let mw = Int(fps * 0.5)
        var od = onset
        var s2: Double = 0
        for i in 0..<N {
            s2 += onset[i]
            if i > 2 * mw { s2 -= onset[i - 2 * mw - 1] }
            let cnt = Double(min(i + 1, 2 * mw + 1))
            od[i] = max(0, onset[i] - s2 / cnt)
        }

        // tempo: comb filter over the steady middle of the song, best phase per candidate tempo
        let a0 = max(firstIdx, Int(Double(N) * 0.12)), a1 = min(lastIdx, Int(Double(N) * 0.88))
        guard a1 - a0 > Int(fps * 12) else { return (0, 0, 0, 0) }
        let mean = od[a0..<a1].reduce(0, +) / Double(a1 - a0)
        func comb(_ bpm: Double, _ lo: Int, _ hi: Int) -> (score: Double, phase: Double) {
            let P = fps * 60 / bpm
            var best = 0.0, bestPh = 0.0
            var ph = 0.0
            while ph < P {
                var sum = 0.0, cnt = 0
                var x = Double(lo) + ph
                while x < Double(hi) {
                    let k = Int(x.rounded())
                    // ±1 frame tolerance
                    sum += max(od[k], k > 0 ? od[k - 1] * 0.5 : 0, k + 1 < N ? od[k + 1] * 0.5 : 0)
                    cnt += 1
                    x += P
                }
                let sc = cnt > 0 ? sum / Double(cnt) : 0
                if sc > best { best = sc; bestPh = ph }
                ph += 1
            }
            return (best, bestPh)
        }
        var bestBpm = 0.0, bestScore = 0.0
        var b = 70.0
        while b <= 180 {
            let s = comb(b, a0, a1).score
            if s > bestScore { bestScore = s; bestBpm = b }
            b += 0.5
        }
        // refine around the peak
        var fine = bestBpm, fineScore = bestScore
        var r = bestBpm - 0.5
        while r <= bestBpm + 0.5 {
            let s = comb(r, a0, a1).score
            if s > fineScore { fineScore = s; fine = r }
            r += 0.05
        }
        bestBpm = fine

        // related tempi (½, 2×, ⅔, 3⁄2): prefer the one whose grid is sharp AND stays in phase over both halves
        func stability(_ bpm: Double) -> Double {
            let mid = (a0 + a1) / 2
            let P = fps * 60 / bpm
            let p1 = comb(bpm, a0, mid).phase, p2raw = comb(bpm, mid, a1).phase
            let shift = Double(mid - a0).truncatingRemainder(dividingBy: P)
            var d = abs((p2raw + shift).truncatingRemainder(dividingBy: P) - p1)
            d = min(d, P - d)
            return max(0, 1 - d / (P * 0.25))
        }
        func tempoScore(_ bpm: Double) -> Double { comb(bpm, a0, a1).score * (0.5 + 0.5 * stability(bpm)) }
        var pick = bestBpm, pickScore = tempoScore(bestBpm)
        for m in [0.5, 2.0, 2.0 / 3.0, 1.5] {
            let c = bestBpm * m
            guard c >= 68 && c <= 182 else { continue }
            let sc = tempoScore(c)
            // a related tempo has to be clearly better to win; inside 85…165 BPM it wins earlier (most music)
            let bias = (c >= 85 && c <= 165) && !(pick >= 85 && pick <= 165) ? 0.85 : 1.08
            if sc > pickScore * bias { pick = c; pickScore = sc }
        }
        let bpm = pick
        let (score, phase) = comb(bpm, a0, a1)
        let conf = mean > 0 ? score / mean : 0

        let P = fps * 60 / bpm
        let beatSec = 60 / bpm
        var beat0 = (Double(a0) + phase) / fps
        beat0 = beat0 - floor(beat0 / beatSec) * beatSec
        // downbeat: of the 4 positions in a bar, the one with the strongest kicks
        var dbest = 0, dscore = -1.0
        for k in 0..<4 {
            var s = 0.0
            var x = Double(a0) + phase + Double(k) * P
            while x < Double(a1) {
                let i = Int(x.rounded())
                if i < N { s += onsetLow[i] }
                x += P * 4
            }
            if s > dscore { dscore = s; dbest = k }
        }
        var bar0 = (Double(a0) + phase + Double(dbest) * P) / fps
        bar0 = bar0 - floor(bar0 / (beatSec * 4)) * beatSec * 4
        return (bpm, conf, beat0, bar0)
    }

    // MARK: key (port of keyOfChroma)

    private static let PROFILES: [([Double], [Double])] = [
        ([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88], [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]),
        ([0.748, 0.06, 0.488, 0.082, 0.67, 0.46, 0.096, 0.715, 0.104, 0.366, 0.057, 0.4], [0.712, 0.084, 0.474, 0.618, 0.049, 0.46, 0.105, 0.747, 0.404, 0.067, 0.133, 0.33]),
        ([0.238, 0.006, 0.111, 0.006, 0.137, 0.094, 0.016, 0.214, 0.009, 0.08, 0.008, 0.081], [0.22, 0.006, 0.104, 0.123, 0.019, 0.103, 0.012, 0.214, 0.062, 0.022, 0.061, 0.052]),
    ]

    static func keyOfChroma(_ chroma: [Double], _ bass: [Double]) -> (key: Int, minor: Bool, conf: Double) {
        let bmax = bass.max() ?? 0, bmean = bass.reduce(0, +) / 12
        func bonus(_ r: Int) -> Double { bmax > 0 ? 0.12 * (bass[r] - bmean) / bmax : 0 }
        func corr(_ prof: [Double], _ r: Int) -> Double {
            var mx = 0.0, my = 0.0
            for i in 0..<12 { mx += chroma[(i + r) % 12]; my += prof[i] }
            mx /= 12; my /= 12
            var sxy = 0.0, sxx = 0.0, syy = 0.0
            for i in 0..<12 { let a = chroma[(i + r) % 12] - mx, b = prof[i] - my; sxy += a * b; sxx += a * a; syy += b * b }
            let d = (sxx * syy).squareRoot()
            return d > 0 ? sxy / d : 0
        }
        var all: [(key: Int, minor: Bool, c: Double)] = []
        for r in 0..<12 {
            for minor in [false, true] {
                let c = PROFILES.reduce(0.0) { $0 + corr(minor ? $1.1 : $1.0, r) } / Double(PROFILES.count) + bonus(r)
                all.append((r, minor, c))
            }
        }
        all.sort { $0.c > $1.c }
        let best = all[0]
        func rel(_ a: (key: Int, minor: Bool, c: Double), _ b: (key: Int, minor: Bool, c: Double)) -> Bool {
            a.minor != b.minor && (a.minor ? (a.key + 3) % 12 : (a.key + 9) % 12) == b.key
        }
        let other = all.dropFirst().first { !rel(best, $0) } ?? all[1]
        return (best.key, best.minor, best.c - other.c)
    }

    // MARK: Intelligent Mixing Engine (port of analyseAndCorrect)

    private static func smartEq(_ bands: [Double], rhythmic: Bool, lra: Double) -> (gains: [Double], makeup: Double, style: String) {
        func lg(_ x: Double) -> Double { 10 * log10(max(1e-12, x)) }
        let m = bands[3] > 0 ? bands[3] : 1e-12
        let rel = bands.map { lg($0) - lg(m) }
        let raw = rel.enumerated().map { $0.element - SMART_BANDS[$0.offset].ref }
        let has = raw.map { $0 > -22 }
        let fit = raw.enumerated().filter { has[$0.offset] }.map(\.element).sorted()
        let off = fit.isEmpty ? 0 : fit[fit.count / 2]
        let dev = raw.map { $0 - off }
        let dynamic = lra > 8
        let bassMusic = rhythmic && !dynamic && dev[0] > 1 && dev[1] > -1
        let style = bassMusic ? "bass" : dynamic ? "dynamic" : rhythmic ? "rhythmic" : "calm"
        let gentle = dynamic || !rhythmic
        let strength = dynamic ? 0.2 : !rhythmic ? 0.25 : 0.4
        var gains: [Double] = []
        for (i, b) in SMART_BANDS.enumerated() {
            var tolUp = b.tol, tolDn = b.tol
            let low = i <= 1
            if low && (bassMusic || dynamic) { tolUp += 4 }
            if low && gentle { tolDn += 4 }
            var g = 0.0
            if dev[i] > tolUp { g = -(dev[i] - tolUp) * strength }
            else if dev[i] < -tolDn { g = (-dev[i] - tolDn) * strength }
            if !has[i] || dev[i] < -22 { g = 0 }
            let up = 0.75 * (gentle ? min(b.up, 1.5) : b.up)
            let dn = 0.75 * (low && gentle ? max(b.dn, -2.5) : b.dn)
            gains.append((max(dn, min(up, g)) * 10).rounded() / 10)
        }
        // makeup: as loud as the original (never louder); with boosts it comes down, with cuts up a little
        let octs = SMART_BANDS.map { log2($0.hi / $0.lo) }
        var pre = 0.0, post = 0.0
        for i in 0..<bands.count { pre += bands[i] * octs[i]; post += bands[i] * octs[i] * pow(10, gains[i] / 10) }
        let mk = post > 0 ? max(0.5, min(1.12, (pre / post).squareRoot())) : 1
        return (gains, mk, style)
    }
}
