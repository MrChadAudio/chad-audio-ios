import Foundation
import AVFoundation

// AI Transition 3.0 – the map of one song, measured from the whole downloaded file. The same measurement as the
// desktop app (src/lib/mix3/analyze.ts + the tempo / key DSP of the stem remix), line by line, so both apps plan the
// same transition for the same two songs. Runs on a background queue, never on the audio thread.
//   • beat grid (tempo family + straight-line grid), checked bar by bar (`stab`: does the grid still sit on the onsets)
//   • felt tempo: 70 or 140 – decided by where the snare sits against the kick
//   • downbeat (kick, chord changes, snare on 2 + 4, section changes), bars of four felt beats
//   • per bar: loudness (≈ LUFS), bass, highs, vocal activity, novelty, phrase starts, peaks, pickups, first hit
// Each estimate carries its own confidence; the planner weighs uncertain ones less.

let MIX3_SR = 44100.0
let MIX3_SLOTS = 16
private let FPS = 100.0
private let HOPN = 441

struct SongMap: Codable {
    static let VER = 1
    var ver: Int
    var dur: Double
    var bpm: Double
    var beat: Double
    var bar: Double
    var gridBpm: Double
    var bpmConf: Double
    var feltConf: Double
    var alt: Double
    var t0: Double
    var barConf: Double
    var nBars: Int
    var loud: [Double]
    var lo: [Double]
    var hi: [Double]
    var vox: [Double]
    var beatOn: [Double]
    var stab: [Double]
    var resid: [Double]
    var nov: [Double]
    var phrase: [Double]
    var peak: [Double]
    var pick: [Double]
    var hit: [Double]
    var voxSlots: [Double]
    var eSlots: [Double]
    var key: Int
    var minor: Bool
    var keyConf: Double
    var voxConf: Double
    var musicStart: Int
    var musicEnd: Int
    var lufs: Double
    var ms: Double
}

// MARK: - DSP (port of src/lib/stems/dsp.ts)

enum Mix3DSP {
    private static var tables: [Int: (rev: [Int], cos: [Double], sin: [Double])] = [:]
    private static let lock = NSLock()

    private static func table(_ n: Int) -> (rev: [Int], cos: [Double], sin: [Double]) {
        lock.lock(); defer { lock.unlock() }
        if let t = tables[n] { return t }
        let bits = Int(log2(Double(n)))
        var rev = [Int](repeating: 0, count: n), c = [Double](repeating: 0, count: n / 2), s = [Double](repeating: 0, count: n / 2)
        for i in 0..<n {
            var r = 0
            for b in 0..<bits { r = (r << 1) | ((i >> b) & 1) }
            rev[i] = r
        }
        for i in 0..<(n / 2) { c[i] = cos(2 * Double.pi * Double(i) / Double(n)); s[i] = sin(2 * Double.pi * Double(i) / Double(n)) }
        let t = (rev, c, s)
        tables[n] = t
        return t
    }

    /** in-place radix-2 FFT (same twiddle convention as the desktop) */
    static func fft(_ re: UnsafeMutablePointer<Double>, _ im: UnsafeMutablePointer<Double>, _ n: Int) {
        let t = table(n)
        t.rev.withUnsafeBufferPointer { rev in
            for i in 0..<n {
                let j = rev[i]
                if j > i { let tr = re[i]; re[i] = re[j]; re[j] = tr; let ti = im[i]; im[i] = im[j]; im[j] = ti }
            }
        }
        t.cos.withUnsafeBufferPointer { cs in
            t.sin.withUnsafeBufferPointer { sn in
                var size = 2
                while size <= n {
                    let half = size >> 1, step = n / size
                    var i = 0
                    while i < n {
                        var k = 0
                        for j in 0..<half {
                            let c = cs[k], s = -sn[k], a = i + j, b = a + half
                            let tr = re[b] * c - im[b] * s, ti = re[b] * s + im[b] * c
                            re[b] = re[a] - tr; im[b] = im[a] - ti; re[a] += tr; im[a] += ti
                            k += step
                        }
                        i += size
                    }
                    size <<= 1
                }
            }
        }
    }

    private static func foldSharp(_ env: [Float], _ P: Double, _ mean: Double) -> Double {
        let B = max(8, Int((P / 3).rounded()))
        var h = [Double](repeating: 0, count: B), c = [Double](repeating: 0, count: B)
        env.withUnsafeBufferPointer { e in
            for i in 0..<e.count {
                let q = Int((Double(i).truncatingRemainder(dividingBy: P) / P * Double(B)).rounded(.down))
                let qq = min(B - 1, max(0, q))
                h[qq] += Double(e[i]); c[qq] += 1
            }
        }
        var pk = 0.0
        for q in 0..<B where c[q] > 0 { pk = max(pk, h[q] / c[q]) }
        return pk / (mean != 0 ? mean : 1)
    }

    /** normalised autocorrelation at a fractional lag (see tempoFamily on the desktop) */
    private static func ac(_ e: UnsafeBufferPointer<Float>, _ mu: Double, _ s0: Double, _ L: Double) -> Double {
        let i0 = Int(L.rounded(.down)), f = L - Double(i0)
        var s = 0.0
        if i0 + 1 < e.count {
            for i in (i0 + 1)..<e.count {
                s += (Double(e[i]) - mu) * ((Double(e[i - i0]) - mu) * (1 - f) + (Double(e[i - i0 - 1]) - mu) * f)
            }
        }
        return s / (s0 != 0 ? s0 : 1)
    }

    /** the tempo family (BPM): which beat the onsets really repeat on (octaves count as one family) */
    static func tempoFamily(_ env: [Float]) -> Double {
        if Double(env.count) < 30 * FPS { return 0 }
        var mean = 0.0
        for v in env { mean += Double(v) }
        mean /= Double(env.count)
        var vr = 0.0
        for v in env { vr += (Double(v) - mean) * (Double(v) - mean) }
        let sharp = { (bpm: Double) in foldSharp(env, 60 * FPS / bpm, mean) }
        func bars(_ bpm: Double) -> Double {
            let P = 60 * FPS / bpm
            return env.withUnsafeBufferPointer { e in (ac(e, mean, vr, 4 * P) + ac(e, mean, vr, 8 * P) + ac(e, mean, vr, 16 * P)) / 3 }
        }
        func comb(_ bpm: Double) -> Double {
            let P = 60 * FPS / bpm
            return env.withUnsafeBufferPointer { e in
                var s = 0.0, n = 0
                var k = 1
                while k <= 16 && Double(k) * P < Double(e.count) / 2 { s += ac(e, mean, vr, Double(k) * P); n += 1; k += 1 }
                return n > 0 ? s / Double(n) : 0
            }
        }
        var scan: [(Double, Double)] = []
        var bpm = 60.0
        while bpm <= 200 { scan.append((bpm, sharp(bpm))); bpm += 0.1 }
        var peaks: [(Double, Double)] = []
        for i in 1..<(scan.count - 1) where scan[i].1 >= scan[i - 1].1 && scan[i].1 >= scan[i + 1].1 { peaks.append(scan[i]) }
        peaks.sort { $0.1 > $1.1 }
        var fam: [(Double, Double)] = []
        func sameFam(_ a: Double, _ b: Double) -> Bool { let o = log2(a / b); return abs(o - o.rounded()) < 0.02 }
        for (b, s) in peaks {
            if fam.contains(where: { sameFam($0.0, b) }) { continue }
            fam.append((b, s))
            if fam.count >= 4 { break }
        }
        var best = 0.0, bestS = -1.0
        for (b0, _) in fam {
            var b = b0, s = -1.0
            var x = b0 - 0.1
            while x <= b0 + 0.1 { let v = sharp(x); if v > s { s = v; b = x }; x += 0.005 }
            let bb = b * pow(2, (log2(100 / b)).rounded())
            let score = s * (0.5 + max(0, bars(bb))) * pow(0.5 + max(0, comb(bb)), 2)
            if score > bestS { bestS = score; best = b }
        }
        return best
    }

    struct Grid { var period: Double; var phase: Double; var bpm: Double; var conf: Double }

    /** tempo + straight beat grid of a whole song (the family picks the beat, the rest only its octave) */
    static func beatGrid(_ env: [Float], family: Double) -> Grid {
        let n = env.count
        let lo = Int((FPS * 60 / 200).rounded()), hi = Int((FPS * 60 / 60).rounded())
        let top = 2 * hi + 2
        var acv = [Double](repeating: 0, count: top + 1)
        var e0 = 0.0
        env.withUnsafeBufferPointer { e in
            for i in 0..<n { e0 += Double(e[i]) * Double(e[i]) }
            var L = lo / 2 - 1
            while L <= top {
                var s = 0.0
                if L < n { for i in L..<n { s += Double(e[i]) * Double(e[i - L]) } }
                acv[L] = s
                L += 1
            }
        }
        let centre = 115.0
        func at(_ x: Double) -> Double { let i = Int(x.rounded(.down)), f = x - Double(i); return i + 1 <= top && i >= 0 ? acv[i] * (1 - f) + acv[i + 1] * f : 0 }
        let fam = family
        func inFam(_ bpm: Double) -> Bool { if fam == 0 { return true }; let o = log2(bpm / fam); return abs(o - o.rounded()) < 0.03 }
        var best = lo, bestS = -Double.infinity
        for L in lo...hi {
            if !(acv[L] >= acv[L - 1] && acv[L] >= acv[L + 1]) { continue }
            let bpm = FPS * 60 / Double(L)
            if !inFam(bpm) { continue }
            let oct = log2(bpm / centre)
            let s = (acv[L] + 0.5 * at(2 * Double(L)) + 0.25 * at(Double(L) / 2)) * exp(-0.5 * pow(oct / 0.7, 2))
            if s > bestS { bestS = s; best = L }
        }
        var P0: Double
        if bestS == -Double.infinity && fam != 0 {
            var bpm = fam * pow(2, (log2(centre / fam)).rounded())
            while bpm > 200 { bpm /= 2 }
            while bpm < 60 { bpm *= 2 }
            P0 = FPS * 60 / bpm
            best = Int(P0.rounded())
        } else {
            let a = acv[best - 1], b = acv[best], c = acv[best + 1]
            let den = 2 * (a - 2 * b + c)
            P0 = Double(best) + (a - c) / (den != 0 ? den : 1)
            if fam != 0 {
                let fb = fam * pow(2, (log2(FPS * 60 / P0 / fam)).rounded())
                let fP = FPS * 60 / fb
                if abs(fP / P0 - 1) < 0.01 { P0 = fP }
            }
        }
        // phase (comb)
        var phase = 0.0, ps = -1.0
        env.withUnsafeBufferPointer { e in
            for p in 0..<Int(P0.rounded(.up)) {
                var s = 0.0
                var t = Double(p)
                while t < Double(n) { let i = Int(t.rounded()); if i < n { s += Double(e[i]) }; t += P0 }
                if s > ps { ps = s; phase = Double(p) }
            }
        }
        // refine: a straight line through the beats found near the grid
        var P = P0, ph = phase
        env.withUnsafeBufferPointer { e in
            for pass in 0..<4 {
                var ks: [Double] = [], ts: [Double] = [], ws: [Double] = []
                let win = P * (pass == 0 ? 0.18 : 0.1)
                var k = 0
                while ph + Double(k) * P < Double(n - 2) {
                    let t0 = ph + Double(k) * P
                    var bi = -1, bv: Float = 0
                    let i0 = max(1, Int((t0 - win).rounded())), i1 = min(n - 2, Int((t0 + win).rounded()))
                    if i0 <= i1 { for i in i0...i1 where e[i] > bv { bv = e[i]; bi = i } }
                    if bi >= 0 && bv > 0 {
                        let y0 = Double(e[bi - 1]), y1 = Double(e[bi]), y2 = Double(e[bi + 1])
                        let den = 2 * (y0 - 2 * y1 + y2)
                        let d = (y0 - y2) / (den != 0 ? den : 1)
                        ks.append(Double(k)); ts.append(Double(bi) + max(-0.5, min(0.5, d))); ws.append(Double(bv))
                    }
                    k += 1
                }
                if ks.count < 8 { break }
                if pass == 3 {
                    let res = ks.indices.map { abs(ts[$0] - (ph + ks[$0] * P)) }
                    let mad = res.sorted()[res.count >> 1]
                    let lim = max(1, 3 * mad)
                    for i in ks.indices where res[i] > lim { ws[i] = 0 }
                }
                var sw = 0.0, sk = 0.0, st = 0.0, skk = 0.0, skt = 0.0
                for i in ks.indices { let w = ws[i]; sw += w; sk += w * ks[i]; st += w * ts[i]; skk += w * ks[i] * ks[i]; skt += w * ks[i] * ts[i] }
                let den = sw * skk - sk * sk
                if den == 0 { break }
                let nP = (sw * skt - sk * st) / den, nPh = (st - nP * sk) / sw
                if !(nP > P * 0.97 && nP < P * 1.03) { break }
                P = nP; ph = nPh
            }
        }
        ph = (ph.truncatingRemainder(dividingBy: P) + P).truncatingRemainder(dividingBy: P)
        let conf = e0 != 0 ? acv[best] / e0 : 0
        return Grid(period: P / FPS, phase: ph / FPS, bpm: 60 * FPS / P, conf: conf)
    }

    private static let PROFILES: [([Double], [Double])] = [
        ([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88], [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]),
        ([0.748, 0.06, 0.488, 0.082, 0.67, 0.46, 0.096, 0.715, 0.104, 0.366, 0.057, 0.4], [0.712, 0.084, 0.474, 0.618, 0.049, 0.46, 0.105, 0.747, 0.404, 0.067, 0.133, 0.33]),
        ([0.238, 0.006, 0.111, 0.006, 0.137, 0.094, 0.016, 0.214, 0.009, 0.08, 0.008, 0.081], [0.22, 0.006, 0.104, 0.123, 0.019, 0.103, 0.012, 0.214, 0.062, 0.022, 0.061, 0.052]),
    ]

    static func keyOfChroma(_ chroma: [Double], _ bass: [Double]) -> (key: Int, minor: Bool, conf: Double) {
        var bmax = 0.0, bmean = 0.0
        for i in 0..<12 { bmax = max(bmax, bass[i]); bmean += bass[i] / 12 }
        func bonus(_ r: Int) -> Double { bmax > 0 ? 0.12 * (bass[r] - bmean) / bmax : 0 }
        func corr(_ prof: [Double], _ r: Int) -> Double {
            var mx = 0.0, my = 0.0
            for i in 0..<12 { mx += chroma[(i + r) % 12]; my += prof[i] }
            mx /= 12; my /= 12
            var sxy = 0.0, sxx = 0.0, syy = 0.0
            for i in 0..<12 { let a = chroma[(i + r) % 12] - mx, b = prof[i] - my; sxy += a * b; sxx += a * a; syy += b * b }
            let d = sxx * syy
            return sxy / sqrt(d != 0 ? d : 1)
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

    /** key of a song: tuning first, then the tone peaks of every frame, bass notes for the tonic */
    static func songKey(_ x: [Float]) -> (key: Int, minor: Bool, conf: Double) {
        let N = 8192
        var w = [Double](repeating: 0, count: N)
        for i in 0..<N { w[i] = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(N)) }
        let k0 = Int((60 / MIX3_SR * Double(N)).rounded(.up)), k1 = Int((2500 / MIX3_SR * Double(N)).rounded(.down))
        let re = UnsafeMutablePointer<Double>.allocate(capacity: N), im = UnsafeMutablePointer<Double>.allocate(capacity: N)
        defer { re.deallocate(); im.deallocate() }
        var mag = [Double](repeating: 0, count: N / 2 + 1)
        var frames: [(f: [Double], a: [Double])] = []
        var pre = [Double](repeating: 0, count: k1 + 2)
        var o = 0
        while o + N <= x.count {
            for i in 0..<N { re[i] = Double(x[o + i]) * w[i]; im[i] = 0 }
            fft(re, im, N)
            for k in 0...(k1 + 1) { mag[k] = hypot(re[k], im[k]) }
            // tone peaks: bins that stand out above their surroundings (± 2 semitones)
            for k in 1...(k1 + 1) { pre[k] = pre[k - 1] + mag[k - 1] }
            var pf: [Double] = [], pa: [Double] = []
            for k in k0...k1 {
                let m = mag[k]
                if !(m > mag[k - 1] && m >= mag[k + 1]) { continue }
                let h = max(3, Int((Double(k) * 0.12).rounded()))
                let lo = max(1, k - h), hi = min(k1, k + h)
                let fl = (pre[hi + 1] - pre[lo]) / Double(hi + 1 - lo)
                if !(m > 2 * fl) { continue }
                let den = 2 * (mag[k - 1] - 2 * m + mag[k + 1])
                let d = (mag[k - 1] - mag[k + 1]) / (den != 0 ? den : 1)
                pf.append((Double(k) + max(-0.5, min(0.5, d))) * MIX3_SR / Double(N))
                pa.append(m - fl)
            }
            frames.append((pf, pa))
            o += N / 2
        }
        var cs = 0.0, sn = 0.0
        for fr in frames {
            for i in fr.f.indices where fr.f[i] >= 150 {
                let ang = 2 * Double.pi * 12 * log2(fr.f[i] / 440)
                let wt = sqrt(fr.a[i])
                cs += wt * cos(ang); sn += wt * sin(ang)
            }
        }
        let tune = (cs != 0 || sn != 0) ? atan2(sn, cs) / (2 * Double.pi) : 0
        var chroma = [Double](repeating: 0, count: 12), bass = [Double](repeating: 0, count: 12)
        func pc(_ f: Double) -> Int { let v = Int((12 * log2(f / 261.6256) - tune).rounded()) % 12; return (v + 12) % 12 }
        for fr in frames {
            var fc = [Double](repeating: 0, count: 12)
            var tot = 0.0, bf = 0.0, ba = 0.0
            for i in fr.f.indices {
                let f = fr.f[i], a = sqrt(fr.a[i])
                if f >= 100 { fc[pc(f)] += a; tot += a }
                if f <= 250 && a > ba { ba = a; bf = f }
            }
            if tot > 1e-6 { for p in 0..<12 { chroma[p] += fc[p] / tot } }
            if ba > 0 { bass[pc(bf)] += 1 }
        }
        return keyOfChroma(chroma, bass)
    }
}

// MARK: - the song map (port of analyzeSong)

enum Mix3Analyzer {
    private static func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { x < a ? a : x > b ? b : x }
    private static func dbp(_ p: Double) -> Double { 10 * log10(p + 1e-12) }
    private static func pct(_ a: [Float], _ q: Double, _ step: Int = 1) -> Double {
        var v: [Double] = []
        var i = 0
        while i < a.count { if a[i].isFinite { v.append(Double(a[i])) }; i += step }
        if v.isEmpty { return 0 }
        v.sort()
        return v[min(v.count - 1, max(0, Int((q * Double(v.count - 1)).rounded())))]
    }
    private static func smooth(_ x: [Float], _ w: Int) -> [Float] {
        let n = x.count
        var pre = [Double](repeating: 0, count: n + 1), out = [Float](repeating: 0, count: n)
        for i in 0..<n { pre[i + 1] = pre[i] + Double(x[i]) }
        for i in 0..<n { let a = max(0, i - w), b = min(n, i + w + 1); out[i] = Float((pre[b] - pre[a]) / Double(b - a)) }
        return out
    }
    private static func mean(_ x: [Double]) -> Double { x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count) }
    private static func meanF(_ x: [Float]) -> Double { x.isEmpty ? 0 : x.reduce(0.0) { $0 + Double($1) } / Double(x.count) }

    /** decode a song file to 44.1 kHz stereo floats */
    static func decode(_ url: URL) -> ([Float], [Float])? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let src = f.processingFormat
        guard let dst = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: MIX3_SR, channels: 2, interleaved: false),
              let conv = AVAudioConverter(from: src, to: dst) else { return nil }
        var L: [Float] = [], R: [Float] = []
        let total = Int(Double(f.length) * MIX3_SR / src.sampleRate) + 4096
        L.reserveCapacity(total); R.reserveCapacity(total)
        let inCap: AVAudioFrameCount = 32768
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: inCap),
              let outBuf = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: AVAudioFrameCount(Double(inCap) * MIX3_SR / src.sampleRate) + 1024) else { return nil }
        var done = false
        while true {
            var err: NSError?
            let st = conv.convert(to: outBuf, error: &err) { _, status in
                if done { status.pointee = .endOfStream; return nil }
                do {
                    try f.read(into: inBuf, frameCount: inCap)
                } catch { done = true; status.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { done = true; status.pointee = .endOfStream; return nil }
                status.pointee = .haveData
                return inBuf
            }
            if st == .error { return nil }
            let n = Int(outBuf.frameLength)
            if n > 0, let ch = outBuf.floatChannelData {
                L.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: n))
                R.append(contentsOf: UnsafeBufferPointer(start: ch[1], count: n))
            }
            if st == .endOfStream || (done && n == 0) { break }
        }
        return L.count > Int(MIX3_SR * 20) ? (L, R) : nil
    }

    static func analyze(_ Lin: [Float], _ Rin: [Float]) -> SongMap {
        let t0ms = Date()
        let N = 2048
        let len = min(Lin.count, Rin.count), dur = Double(len) / MIX3_SR
        let F = max(0, (len - N) / HOPN)
        var w = [Double](repeating: 0, count: N)
        for i in 0..<N { w[i] = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(N)) }
        func bin(_ hz: Double) -> Int { max(1, min(N / 2 - 1, Int((hz / MIX3_SR * Double(N)).rounded()))) }
        let b30 = bin(30), b150 = bin(150), b300 = bin(300), b1200 = bin(1200), b3400 = bin(3400), b5000 = bin(5000), b8000 = bin(8000), b11k = bin(11000)
        var kw = [Double](repeating: 0, count: N / 2)
        for k in 1..<(N / 2) {
            let f = Double(k) * MIX3_SR / Double(N), hp = pow(f, 4) / (pow(f, 4) + pow(60, 4)), hs = 1 + (pow(10, 0.4) - 1) * (f * f) / (f * f + 1500 * 1500)
            kw[k] = hp * hs
        }
        let msNorm = 2 / (Double(N) * (3 * Double(N) / 8))
        var pc = [Int](repeating: -1, count: N / 2)
        for k in bin(150)...bin(2000) {
            let f = Double(k) * MIX3_SR / Double(N)
            pc[k] = ((Int((12 * log2(f / 440)).rounded()) % 12) + 12 + 9) % 12
        }

        var env = [Float](repeating: 0, count: F), fLo = env, fSn = env
        var eLo = env, eHi = env, eK = env, vM = env, vS = env, eAll = env
        var chroma = [Float](repeating: 0, count: F * 12)
        let reM = UnsafeMutablePointer<Double>.allocate(capacity: N), imM = UnsafeMutablePointer<Double>.allocate(capacity: N)
        let reS = UnsafeMutablePointer<Double>.allocate(capacity: N), imS = UnsafeMutablePointer<Double>.allocate(capacity: N)
        defer { reM.deallocate(); imM.deallocate(); reS.deallocate(); imS.deallocate() }
        var prev = [Double](repeating: 0, count: b8000 + 1), cur = prev
        Lin.withUnsafeBufferPointer { L in
            Rin.withUnsafeBufferPointer { R in
                for f in 0..<F {
                    let o = f * HOPN
                    for i in 0..<N {
                        let l = Double(L[o + i]), r = Double(R[o + i])
                        reM[i] = 0.5 * (l + r) * w[i]; imM[i] = 0
                        reS[i] = 0.5 * (l - r) * w[i]; imS[i] = 0
                    }
                    Mix3DSP.fft(reM, imM, N)
                    Mix3DSP.fft(reS, imS, N)
                    var flux = 0.0, flo = 0.0, fsn = 0.0, lo = 0.0, hi = 0.0, kk = 0.0, vm = 0.0, vs = 0.0, all = 0.0
                    for k in 1..<(N / 2) {
                        let p = reM[k] * reM[k] + imM[k] * imM[k]
                        all += p
                        kk += p * kw[k]
                        if k <= b8000 {
                            let m = log1p(100 * sqrt(p))
                            cur[k] = m
                            let d = m - prev[k]
                            if d > 0 {
                                flux += d
                                if k >= b30 && k <= b150 { flo += d } else if k >= b1200 && k <= b5000 { fsn += d }
                            }
                        }
                        if k >= b30 && k <= b150 { lo += p } else if k >= b5000 && k <= b11k { hi += p }
                        if k >= b300 && k <= b3400 { vm += p; vs += reS[k] * reS[k] + imS[k] * imS[k] }
                        let c = pc[k]
                        if c >= 0 { chroma[f * 12 + c] += Float(sqrt(p)) }
                    }
                    swap(&prev, &cur)
                    env[f] = Float(flux); fLo[f] = Float(flo); fSn[f] = Float(fsn)
                    eLo[f] = Float(lo * msNorm); eHi[f] = Float(hi * msNorm); eK[f] = Float(kk * msNorm); vM[f] = Float(vm * msNorm); vS[f] = Float(vs * msNorm); eAll[f] = Float(all * msNorm)
                }
            }
        }
        var envT = [Float](repeating: 0, count: F)
        do { let m = smooth(env, 25); for i in 0..<F { envT[i] = max(0, env[i] - m[i]) } }
        var loT = [Float](repeating: 0, count: F), snT = loT
        do { let a = smooth(fLo, 25), b = smooth(fSn, 25); for i in 0..<F { loT[i] = max(0, fLo[i] - a[i]); snT[i] = max(0, fSn[i] - b[i]) } }
        let OFF = 0.037
        func tf(_ s: Double) -> Double { (s - OFF) * FPS }
        func peakNear(_ x: [Float], _ s: Double, _ win: Double) -> Double {
            let c = tf(s), a = max(0, Int((c - win).rounded(.down))), b = min(F - 1, Int((c + win).rounded(.up)))
            var v: Float = 0
            if a <= b { for i in a...b where x[i] > v { v = x[i] } }
            return Double(v)
        }

        // ── tempo + grid ──
        let fam = Double(F) > 30 * FPS ? Mix3DSP.tempoFamily(envT) : 0
        let g = Mix3DSP.beatGrid(envT, family: fam)
        let gridBpm = g.bpm
        let gP = g.period, gPh = g.phase + OFF
        let meanEnv = F > 0 ? meanF(envT) : 0
        let bpmConf = clamp(g.conf * 2.2)

        // ── felt tempo ──
        let fastP = gridBpm >= 110 ? gP : gP / 2
        let nFast = max(0, Int(((dur - gPh) / fastP).rounded(.down)))
        var profS = [0.0, 0, 0, 0], profK = [0.0, 0, 0, 0], cnt = [0.0, 0, 0, 0]
        for i in 0..<nFast {
            let s = gPh + Double(i) * fastP, p = i & 3
            profS[p] += peakNear(snT, s, 2); profK[p] += peakNear(loT, s, 2); cnt[p] += 1
        }
        for p in 0..<4 { profS[p] /= cnt[p] != 0 ? cnt[p] : 1; profK[p] /= cnt[p] != 0 ? cnt[p] : 1 }
        func dft(_ q: [Double]) -> (a1: Double, a2: Double) { (hypot(q[0] - q[2], q[1] - q[3]), abs(q[0] - q[1] + q[2] - q[3])) }
        let ds = dft(profS), dk = dft(profK)
        let halfQ = (ds.a1 + 0.5 * dk.a1) / (ds.a2 + 0.5 * dk.a2 + 1e-9)
        var half: Bool, feltConf: Double
        if halfQ > 0.6 { half = true; feltConf = clamp((halfQ - 0.6) / 0.6 + 0.4) }
        else if halfQ < 0.3 { half = false; feltConf = clamp((0.3 - halfQ) / 0.3 * 0.6 + 0.4) }
        else { half = abs(log2(60 / fastP / 2 / 110)) < abs(log2(60 / fastP / 110)); feltConf = 0.2 }
        if half && 60 / fastP / 2 < 66 { half = false; feltConf = min(feltConf, 0.3) }
        else if !half && 60 / fastP > 165 { half = true; feltConf = min(feltConf, 0.3) }
        let beat = half ? fastP * 2 : fastP
        let bpm = 60 / beat, alt = half ? bpm * 2 : bpm / 2
        var ph = gPh
        if half {
            var bestP = 0
            for p in 1..<4 where profS[p] + 0.6 * profK[p] > profS[bestP] + 0.6 * profK[bestP] { bestP = p }
            ph = gPh + Double(bestP & 1) * fastP
        }
        ph = ph - (ph / beat).rounded(.down) * beat
        let nBeats = max(0, Int(((dur - ph) / beat).rounded(.down)))

        var bK = [Double](repeating: 0, count: nBeats), bS = bK, bL = bK, bLo = bK
        var bCh = [Double](repeating: 0, count: nBeats * 12)
        for i in 0..<nBeats {
            let s = ph + Double(i) * beat
            bK[i] = peakNear(loT, s, 2); bS[i] = peakNear(snT, s, 2)
            let a = max(0, Int(tf(s).rounded(.down))), b = min(F, Int(tf(s + beat).rounded(.down)))
            var e = 0.0, el = 0.0
            if a < b {
                for f in a..<b { e += Double(eK[f]); el += Double(eLo[f]); for c in 0..<12 { bCh[i * 12 + c] += Double(chroma[f * 12 + c]) } }
            }
            bL[i] = dbp(e / Double(max(1, b - a)))
            bLo[i] = dbp(el / Double(max(1, b - a)))
            var nn = 0.0
            for c in 0..<12 { nn += bCh[i * 12 + c] * bCh[i * 12 + c] }
            nn = sqrt(nn); if nn == 0 { nn = 1 }
            for c in 0..<12 { bCh[i * 12 + c] /= nn }
        }
        func chordCh(_ i: Int) -> Double { if i <= 0 { return 0 }; var d = 0.0; for c in 0..<12 { d += bCh[i * 12 + c] * bCh[(i - 1) * 12 + c] }; return 1 - d }
        var mK = mean(bK); if mK == 0 { mK = 1 }
        var mS = mean(bS); if mS == 0 { mS = 1 }
        var sc = [0.0, 0, 0, 0], scJ = [0.0, 0, 0, 0]
        func avg(_ x: [Double], _ a: Int, _ b: Int) -> Double {
            var s = 0.0, n = 0
            let lo = max(0, a), hi = min(nBeats, b)
            if lo < hi { for i in lo..<hi { s += pow(10, x[i] / 10); n += 1 } }
            return n > 0 ? dbp(s / Double(n)) : -120
        }
        var jmp = [Double](repeating: 0, count: nBeats)
        if nBeats >= 8 {
            for i in 4...(nBeats - 4) {
                let j4 = max(0, avg(bL, i, i + 4) - avg(bL, i - 4, i) - 1.5) + 0.6 * max(0, avg(bLo, i, i + 4) - avg(bLo, i - 4, i) - 3)
                let j1 = max(0, bL[i] - bL[i - 1]) + 0.6 * max(0, bLo[i] - bLo[i - 1])
                jmp[i] = j4 > 0 ? j4 + 0.5 * j1 : 0
            }
        }
        if nBeats > 1 {
            for i in 1..<nBeats {
                let p = i & 3, k = bK[i] / mK, s = bS[i] / mS, ch = chordCh(i)
                sc[p] += k + 1.5 * ch - 0.5 * s
                sc[(p + 2) & 3] += 0.5 * k - 0.5 * s
                sc[(p + 3) & 3] += s
                sc[(p + 1) & 3] += s
                let j = jmp[i]
                if j > 0 && j >= jmp[i - 1] && (i + 1 >= nBeats || j > jmp[i + 1]) && (i < 2 || j >= jmp[i - 2]) && (i + 2 >= nBeats || j > jmp[i + 2]) { scJ[p] += j * j }
            }
        }
        func nsc(_ x: [Double]) -> [Double] { let m = max(1e-9, x.map { abs($0) }.max() ?? 0); return x.map { $0 / m } }
        let a1 = nsc(sc), a2 = nsc(scJ)
        let tot = (0..<4).map { a1[$0] + 1.2 * a2[$0] }
        var dbi = 0
        for p in 1..<4 where tot[p] > tot[dbi] { dbi = p }
        let sorted = tot.sorted(by: >)
        var db1 = 0, db2 = 0
        for p in 1..<4 { if a1[p] > a1[db1] { db1 = p }; if a2[p] > a2[db2] { db2 = p } }
        let s2 = a2.sorted(by: >), jLead = a2[db2] > 0 ? (s2[0] - s2[1]) / s2[0] : 0
        let agree = db1 == db2 ? 1 : dbi == db2 && jLead > 0.35 ? 0.8 : (db1 & 1) == (db2 & 1) ? 0.6 : 0.4
        let barConf = clamp((sorted[0] - sorted[1]) / max(1e-9, sorted[0]) * 2.5) * agree * clamp(bpmConf * 1.5)
        let bar = beat * 4
        var t0 = ph + Double(dbi) * beat
        while t0 - bar >= 0 { t0 -= bar }
        let nBars = max(0, Int(((dur - t0) / bar).rounded(.down)))

        // ── vocal activity per frame ──
        var cen = [Float](repeating: 0, count: F), shr = cen, lvM = cen
        var sideAll = 0.0, midAll = 0.0
        for f in 0..<F {
            cen[f] = Float(dbp(Double(vM[f])) - dbp(Double(vS[f]))); shr[f] = Float(dbp(Double(vM[f])) - dbp(Double(eAll[f]))); lvM[f] = Float(dbp(Double(vM[f])))
            sideAll += Double(vS[f]); midAll += Double(vM[f])
        }
        let width = dbp(midAll) - dbp(sideAll)
        let mv = smooth(lvM, 15)
        var modv = [Float](repeating: 0, count: F)
        for f in 0..<F { modv[f] = abs(lvM[f] - mv[f]) }
        let cenS = smooth(cen, 12), shrS = smooth(shr, 12), modS = smooth(modv, 12)
        func z(_ x: [Float]) -> (a: Double, d: Double) { let a = pct(x, 0.3, 7), b = pct(x, 0.85, 7); return (a, max(0.5, b - a)) }
        let zc = z(cenS), zs = z(shrS), zm = z(modS)
        let wc = clamp((25 - width) / 12)
        var voxF = [Float](repeating: 0, count: F)
        for f in 0..<F {
            let x = (wc * (Double(cenS[f]) - zc.a) / zc.d + 0.6 * (Double(shrS[f]) - zs.a) / zs.d + 0.5 * (Double(modS[f]) - zm.a) / zm.d) / (wc + 1.1)
            voxF[f] = Float(1 / (1 + exp(-6 * (x - 0.45))))
        }
        let kAll = pct(eK, 0.9, 7)
        for f in 0..<F where Double(eK[f]) < kAll * 1e-3 { voxF[f] = 0 }
        let vHi = pct(voxF, 0.85, 7), vLo = pct(voxF, 0.3, 7)
        let voxConf = clamp((vHi - vLo) * 1.3) * (0.55 + 0.45 * wc)

        // ── per bar ──
        var loud: [Double] = [], lo: [Double] = [], hi: [Double] = [], vox: [Double] = [], beatOn: [Double] = [], stab: [Double] = [], resid: [Double] = [], peak: [Double] = [], dens: [Double] = []
        var voxSlots: [Double] = [], eSlots: [Double] = [], hit: [Double] = []
        var barCh: [[Double]] = []
        func range(_ s: Double, _ e: Double) -> (Int, Int) { (max(0, Int(tf(s).rounded(.down))), min(F, Int(tf(e).rounded(.down)))) }
        func loudAt(_ s: Double, _ e: Double) -> Double { let (a, b) = range(s, e); var x = 0.0; if a < b { for f in a..<b { x += Double(eK[f]) } }; return dbp(x / Double(max(1, b - a))) - 0.691 }
        func voxAt(_ s: Double, _ e: Double) -> Double { let (a, b) = range(s, e); var x = 0.0; if a < b { for f in a..<b { x += Double(voxF[f]) } }; return b > a ? x / Double(b - a) : 0 }
        let kThr = pct(loT, 0.9, 13) * 0.8
        for k in 0..<nBars {
            let s = t0 + Double(k) * bar, e = s + bar
            let (a, b) = range(s, e)
            var xk = 0.0, xl = 0.0, xh = 0.0, xv = 0.0, xd = 0.0
            var ch = [Double](repeating: 0, count: 12)
            if a < b {
                for f in a..<b {
                    xk += Double(eK[f]); xl += Double(eLo[f]); xh += Double(eHi[f]); xv += Double(voxF[f]); xd += Double(envT[f])
                    for c in 0..<12 { ch[c] += Double(chroma[f * 12 + c]) }
                }
            }
            let n = Double(max(1, b - a))
            loud.append(dbp(xk / n) - 0.691); lo.append(dbp(xl / n)); hi.append(dbp(xh / n)); vox.append(xv / n); dens.append(xd / n / (meanEnv != 0 ? meanEnv : 1))
            var cn = sqrt(ch.reduce(0) { $0 + $1 * $1 }); if cn == 0 { cn = 1 }
            barCh.append(ch.map { $0 / cn })
            var on = 0.0, rs = 0.0, rw = 0.0
            let sub = half ? 8 : 4
            for j in 0..<sub {
                let gt = s + Double(j) * bar / Double(sub)
                on += peakNear(envT, gt, 1.5)
                let c = tf(gt), sw = max(2, bar / Double(sub) * FPS * 0.12)
                var bi = -1
                var bv: Float = 0
                let i0 = max(1, Int((c - sw).rounded())), i1 = min(F - 2, Int((c + sw).rounded()))
                if i0 <= i1 { for i in i0...i1 where envT[i] > bv { bv = envT[i]; bi = i } }
                if bi > 0 && Double(bv) > meanEnv {
                    let y0 = Double(envT[bi - 1]), y1 = Double(envT[bi]), y2 = Double(envT[bi + 1])
                    let den = 2 * (y0 - 2 * y1 + y2)
                    let d = clamp((y0 - y2) / (den != 0 ? den : 1), -0.5, 0.5)
                    rs += abs(Double(bi) + d - c) * Double(bv); rw += Double(bv)
                }
            }
            let barMean = max(1e-9, xd / n)
            beatOn.append(clamp((on / Double(sub) / barMean - 1.2) / 2))
            let r = rw != 0 ? rs / rw / FPS * 1000 : 60
            resid.append((r * 10).rounded() / 10)
            stab.append(clamp(exp(-r / 22) * (rw != 0 ? clamp((rw / Double(sub) / meanEnv) / 2) : 0) * 1.25))
            var pk: Float = 0
            let sa = max(0, Int((s * MIX3_SR).rounded(.down))), sb = min(len, Int((e * MIX3_SR).rounded(.down)))
            var i = sa
            while i < sb { let v = max(abs(Lin[i]), abs(Rin[i])); if v > pk { pk = v }; i += 2 }
            peak.append((dbp(Double(pk * pk)) * 10).rounded() / 10)
            for q in 0..<MIX3_SLOTS {
                let qs = s + Double(q) * bar / Double(MIX3_SLOTS), qe = qs + bar / Double(MIX3_SLOTS)
                voxSlots.append((voxAt(qs, qe) * 100).rounded() / 100)
                eSlots.append((loudAt(qs, qe) * 10).rounded() / 10)
            }
            var hk = -1.0
            if a < b { for f in a..<b where f > 0 && f + 1 < F && Double(loT[f]) > kThr && loT[f] >= loT[f - 1] && loT[f] >= loT[f + 1] { hk = Double(f) / FPS + OFF - s; break } }
            var hw = -1.0
            if max(a, 3) < b { for f in max(a, 3)..<b where voxF[f] > 0.6 && voxF[f - 3] < 0.4 { hw = Double(f) / FPS + OFF - s; break } }
            hit.append(((hk < 0 ? hw : hw < 0 ? hk : min(hk, hw)) * 1000).rounded() / 1000)
        }
        let lufsAll: Double = {
            var x = 0.0, n = 0
            for f in 0..<F where Double(eK[f]) > kAll * 1e-3 { x += Double(eK[f]); n += 1 }
            return dbp(x / Double(max(1, n))) - 0.691
        }()
        var musicStart = 0
        while musicStart < nBars - 1 && !(beatOn[musicStart] > 0.35 && stab[musicStart] > 0.35 && loud[musicStart] > lufsAll - 18) { musicStart += 1 }
        if musicStart >= nBars - 1 { musicStart = 0 }
        var musicEnd = nBars
        while musicEnd > 1 && loud[musicEnd - 1] < lufsAll - 20 { musicEnd -= 1 }

        // ── novelty between sections ──
        func sd(_ x: [Double]) -> Double { let m = mean(x); let v = sqrt(mean(x.map { ($0 - m) * ($0 - m) })); return v != 0 ? v : 1 }
        let sL = sd(loud), sLo = sd(lo), sH = sd(hi), sD = sd(dens)
        var sV = sd(vox); if sV == 0 { sV = 0.1 }
        func win(_ k: Int, _ a: Int, _ b: Int) -> (m: [Double], ch: [Double])? {
            let i0 = max(0, k + a), i1 = min(nBars, k + b)
            if i1 <= i0 { return nil }
            var m = [0.0, 0, 0, 0, 0], ch = [Double](repeating: 0, count: 12)
            for i in i0..<i1 {
                m[0] += loud[i] / sL; m[1] += lo[i] / sLo; m[2] += hi[i] / sH; m[3] += vox[i] / sV; m[4] += dens[i] / sD
                for c in 0..<12 { ch[c] += barCh[i][c] }
            }
            let n = Double(i1 - i0)
            return (m.map { $0 / n }, ch)
        }
        func dist(_ p: (m: [Double], ch: [Double])?, _ q: (m: [Double], ch: [Double])?) -> Double {
            guard let p = p, let q = q else { return 0 }
            var d = 0.0
            for i in 0..<5 { d += abs(p.m[i] - q.m[i]) }
            var dot = 0.0, np = 0.0, nq = 0.0
            for c in 0..<12 { dot += p.ch[c] * q.ch[c]; np += p.ch[c] * p.ch[c]; nq += q.ch[c] * q.ch[c] }
            let den = sqrt(np * nq)
            return d + 2 * (1 - dot / (den != 0 ? den : 1))
        }
        var novRaw: [Double] = []
        for k in 0..<nBars { novRaw.append(dist(win(k, -4, 0), win(k, 0, 4)) + 0.5 * dist(win(k, -2, 0), win(k, 0, 2))) }
        let nm = mean(novRaw), ns = sd(novRaw)
        let nov = novRaw.enumerated().map { (k, v) in (min(k < musicStart + 2 ? 1 : 99, (v - nm) / ns) * 100).rounded() / 100 }
        var strong: [Bool] = []
        for k in 0..<nBars { let v = nov[k]; strong.append(v > 1 && (k == 0 || v >= nov[k - 1]) && (k == nBars - 1 || v >= nov[k + 1])) }
        var ph8 = [Double](repeating: 0, count: 8)
        if musicStart < nBars { for k in musicStart..<nBars { ph8[(k - musicStart) & 7] += max(0, nov[k]) } }
        var o8 = 0
        for o in 1..<8 where ph8[o] > ph8[o8] { o8 = o }
        var phrase: [Double] = []
        var anchor = musicStart
        for k in 0..<nBars {
            if strong[k] && k >= musicStart { anchor = k }
            let d = k - anchor
            var p = 0.45 * clamp(nov[k] / 2.5) + (d % 8 == 0 ? 0.35 : d % 4 == 0 ? 0.18 : 0) + (d % 16 == 0 ? 0.08 : 0) + (((k - musicStart) & 7) == o8 ? 0.12 : 0)
            if k == musicStart { p = max(p, 0.75) }
            phrase.append((clamp(p) * 100).rounded() / 100)
        }

        // ── pickups ──
        var pick: [Double] = []
        for k in 0..<nBars {
            let T = t0 + Double(k) * bar
            let bs = max(0, T - 2 * bar), be = max(0, T - bar)
            let eBase = be - bs > bar * 0.5 ? loudAt(bs, be) : -70
            let vBase = be - bs > bar * 0.5 ? voxAt(bs, be) : 0
            var run = 0, gap = 0, voxRun = 0
            var q = MIX3_SLOTS - 1
            while q >= 0 {
                let qs = T - bar + Double(q) * bar / Double(MIX3_SLOTS)
                if qs < 0 { break }
                let qe = qs + bar / Double(MIX3_SLOTS)
                let v = voxAt(qs, qe), e = loudAt(qs, qe)
                let vOn = v > 0.55 && v > vBase + 0.15, eOn = e > eBase + 5
                if vOn || eOn { run += 1 + gap; gap = 0; if vOn { voxRun = run } }
                else if gap < 1 && run > 0 { gap += 1 }
                else { break }
                q -= 1
            }
            let crossing = (voxRun >= MIX3_SLOTS - 1 || voxRun > MIX3_SLOTS / 2) && vox[k] > 0.5 && voxConf > 0.3
            pick.append(crossing ? -1 : run >= 1 && run <= MIX3_SLOTS / 2 && eBase > -69 ? (Double(run) * bar / Double(MIX3_SLOTS) * 1000).rounded() / 1000 : 0)
        }

        // ── key ──
        var monoX = [Float](repeating: 0, count: len)
        for i in 0..<len { monoX[i] = 0.5 * (Lin[i] + Rin[i]) }
        let ky = Mix3DSP.songKey(monoX)
        func r1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        return SongMap(
            ver: SongMap.VER, dur: r3(dur), bpm: r3(bpm), beat: (beat * 1e6).rounded() / 1e6, bar: (bar * 1e6).rounded() / 1e6, gridBpm: r3(gridBpm),
            bpmConf: r3(bpmConf), feltConf: r3(feltConf), alt: r3(alt), t0: (t0 * 1e5).rounded() / 1e5, barConf: r3(barConf), nBars: nBars,
            loud: loud.map(r1), lo: lo.map(r1), hi: hi.map(r1), vox: vox.map { ($0 * 100).rounded() / 100 }, beatOn: beatOn.map { ($0 * 100).rounded() / 100 },
            stab: stab.map { ($0 * 100).rounded() / 100 }, resid: resid, nov: nov, phrase: phrase, peak: peak, pick: pick, hit: hit, voxSlots: voxSlots, eSlots: eSlots,
            key: ky.key, minor: ky.minor, keyConf: r3(ky.conf), voxConf: r3(voxConf), musicStart: musicStart, musicEnd: musicEnd, lufs: r1(lufsAll),
            ms: Date().timeIntervalSince(t0ms) * 1000)
    }
}

// MARK: - maps: measured once per song, kept on disk

final class Mix3Maps {
    static let shared = Mix3Maps()
    private var mem: [String: SongMap] = [:]
    private var running: Set<String> = []
    private let q = DispatchQueue(label: "chad.mix3.analyze", qos: .utility)
    private let lock = NSLock()

    private static func url(_ id: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("mix3", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(id + ".json")
    }

    /** the map if it is already known (no work started) */
    func now(_ id: String) -> SongMap? {
        lock.lock(); defer { lock.unlock() }
        if let m = mem[id] { return m }
        if let d = try? Data(contentsOf: Mix3Maps.url(id)), let m = try? JSONDecoder().decode(SongMap.self, from: d), m.ver == SongMap.VER {
            mem[id] = m
            return m
        }
        return nil
    }

    func measuring(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return running.contains(id) }

    /** measure a downloaded song in the background (once); done(nil) = could not be measured */
    func measure(_ id: String, file: URL, done: @escaping (SongMap?) -> Void) {
        if let m = now(id) { done(m); return }
        lock.lock()
        if running.contains(id) { lock.unlock(); return }
        running.insert(id)
        lock.unlock()
        q.async { [weak self] in
            var m: SongMap?
            if let (L, R) = Mix3Analyzer.decode(file) { m = Mix3Analyzer.analyze(L, R) }
            guard let self = self else { return }
            self.lock.lock()
            self.running.remove(id)
            if let m { self.mem[id] = m }
            self.lock.unlock()
            if let m, let d = try? JSONEncoder().encode(m) { try? d.write(to: Mix3Maps.url(id)) }
            if let m { NSLog("[mix3] map \(id) bpm \(m.bpm) bars \(m.nBars) \(Int(m.ms)) ms") }
            DispatchQueue.main.async { done(m) }
        }
    }
}
