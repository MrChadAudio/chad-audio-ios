import Foundation
import AVFoundation

// The drums of a downloaded song for the beat mode of the lyrics game: every beat as it is really played (a slowly
// changing tempo is followed), how strong kick and snare are on each step in between, and where the beat drops.
// SongAnalyzer's grid is made for transitions; here a press is judged to a few milliseconds, so the steps are finer.

struct BeatMap {
    var bpm: Double
    /** how much more of the hits lie on the beat than chance would give; under 0.08 there is no clear beat */
    var fit: Double
    /** the steps of the grid (song s, 0.15 … 0.3 s apart) and how many of them make a beat */
    var steps: [Double]
    var div: Int
    var kick: [Double]
    var snare: [Double]
    /** hi-hats / cymbals (above ~8 kHz) on each step */
    var hat: [Double]
    /** song s where each instrument really hits near each step (sub-frame peak), the step itself when it doesn't */
    var kickT: [Double]
    var snareT: [Double]
    var hatT: [Double]
    /** song s where the low end comes (back) in with force */
    var drops: [Double]
    /** two of these make the wait before a drop (0.42 … 0.85 s) */
    var pulse: Double

    static let hop = 256
    private static var made: [String: BeatMap] = [:]
    private static let lock = NSLock()

    /** about a second of work – call it off the main thread */
    static func load(_ id: String, file: URL) -> BeatMap? {
        if let m = lock.withLock({ made[id] }) { return m }
        guard let m = make(file) else { return nil }
        lock.withLock {
            if made.count > 12 { made.removeAll() }
            made[id] = m
        }
        return m
    }

    static func make(_ url: URL) -> BeatMap? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = f.processingFormat
        let sr = fmt.sampleRate
        guard f.length > Int64(sr * 20), let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536) else { return nil }
        func pole(_ hz: Double) -> Float { Float(1 - exp(-2 * Double.pi * hz / sr)) }
        let aL = pole(110), aH = pole(2000)
        // the snare's crack (1.5 … 5 kHz) and the hi-hats (above 8 kHz), each in its own band
        let aM1 = pole(1500), aM2 = pole(5000), aT = pole(min(8000, sr * 0.4))
        var l1: Float = 0, l2: Float = 0, h1: Float = 0, h2: Float = 0
        var m1: Float = 0, m2: Float = 0, m3: Float = 0, m4: Float = 0, t1: Float = 0, t2: Float = 0
        var sumL: Float = 0, sumH: Float = 0, sumM: Float = 0, sumT: Float = 0, n = 0
        var low: [Float] = [], high: [Float] = [], mid: [Float] = [], top: [Float] = []
        let cap = Int(f.length) / hop + 2
        low.reserveCapacity(cap)
        high.reserveCapacity(cap)
        mid.reserveCapacity(cap)
        top.reserveCapacity(cap)
        while f.framePosition < f.length {
            buf.frameLength = 0
            do { try f.read(into: buf, frameCount: 65536) } catch { break }
            let len = Int(buf.frameLength)
            guard len > 0, let d = buf.floatChannelData else { break }
            let a = d[0], b = fmt.channelCount > 1 ? d[1] : d[0]
            for i in 0..<len {
                let s = (a[i] + b[i]) * 0.5
                l1 += (s - l1) * aL
                l2 += (l1 - l2) * aL
                h1 += (s - h1) * aH
                let u = s - h1
                h2 += (u - h2) * aH
                let v = u - h2
                // band-pass: two high-pass poles at 1.5 kHz, then two low-pass poles at 5 kHz
                m1 += (s - m1) * aM1
                let mu = s - m1
                m2 += (mu - m2) * aM1
                let mh = mu - m2
                m3 += (mh - m3) * aM2
                m4 += (m3 - m4) * aM2
                t1 += (s - t1) * aT
                let tu = s - t1
                t2 += (tu - t2) * aT
                let tv = tu - t2
                sumL += l2 * l2
                sumH += v * v
                sumM += m4 * m4
                sumT += tv * tv
                n += 1
                if n == hop {
                    low.append(sumL / Float(hop))
                    high.append(sumH / Float(hop))
                    mid.append(sumM / Float(hop))
                    top.append(sumT / Float(hop))
                    sumL = 0; sumH = 0; sumM = 0; sumT = 0; n = 0
                }
            }
        }
        return make(low: low, high: high, mid: mid, top: top, fps: sr / Double(hop))
    }

    static func make(low: [Float], high: [Float], mid: [Float], top: [Float], fps: Double) -> BeatMap? {
        let N = low.count
        guard N > Int(fps * 20) else { return nil }
        let k = flux(low), s = flux(high)
        // what carries the beat: kicks, then snares
        var raw = [Double](repeating: 0, count: N)
        for i in 0..<N { raw[i] = k[i] + 0.7 * s[i] }
        var nov = raw
        for i in 1..<(N - 1) { nov[i] = max(raw[i], 0.6 * max(raw[i - 1], raw[i + 1])) }

        // the tempo, checked against the ones it is easily mixed up with
        let first = tempo(nov, fps)
        guard first > 0 else { return nil }
        var best: (fit: Double, beats: [Double])?
        for m in [1.0, 4.0 / 3, 3.0 / 4, 3.0 / 2, 2.0 / 3] {
            let b = first * m
            guard b >= 70, b <= 181 else { continue }
            let beats = straighten(track(nov, P: fps * 60 / b))
            guard beats.count > 16 else { continue }
            let q = gridFit(nov, beats, fps)
            if best == nil || q > best!.fit + 0.06 { best = (q, beats) }
        }
        guard let pick = best else { return nil }
        let beats = align(pick.beats, nov)
        let P = median(beats) / fps
        // fine enough for 16th-note hi-hats
        var div = 1
        while P / Double(div) > 0.17 { div *= 2 }
        var at: [Double] = []
        for i in 0..<(beats.count - 1) {
            for j in 0..<div { at.append(beats[i] + (beats[i + 1] - beats[i]) * Double(j) / Double(div)) }
        }
        // how strong each instrument hits around each step, and exactly when (± 4 frames ≈ ± 23 ms)
        func strength(_ f: [Double]) -> (v: [Double], t: [Double]) {
            var vs: [Double] = [], tt: [Double] = []
            vs.reserveCapacity(at.count); tt.reserveCapacity(at.count)
            for x in at {
                let c = Int(x.rounded())
                var m = 0.0, bi = -1
                for i in max(0, c - 4)...max(0, min(N - 1, c + 4)) where i < N && f[i] > m { m = f[i]; bi = i }
                var t = x
                if bi > 0 && bi < N - 1 && bi > c - 4 && bi < c + 4 {
                    let y0 = f[bi - 1], y1 = f[bi], y2 = f[bi + 1]
                    let den = y0 - 2 * y1 + y2
                    t = Double(bi) + (den < -1e-9 ? max(-0.5, min(0.5, 0.5 * (y0 - y2) / den)) : 0)
                }
                vs.append(m); tt.append(t / fps)
            }
            return (vs, tt)
        }
        let kk = strength(k), ss = strength(mid.count == N ? flux(mid) : s), hh = strength(top.count == N ? flux(top) : s)
        return BeatMap(bpm: 60 / P, fit: pick.fit, steps: at.map { $0 / fps }, div: div, kick: kk.v, snare: ss.v,
                       hat: hh.v, kickT: kk.t, snareT: ss.t, hatT: hh.t,
                       drops: findDrops(low, beats, P).map { $0 / fps }, pulse: P < 0.42 ? P * 2 : P)
    }

    // MARK: steps of the analysis

    /** rises of the log energy, 1 = a strong hit of this song */
    private static func flux(_ e: [Float]) -> [Double] {
        let n = e.count
        let top = Double(e.sorted()[Int(Double(n) * 0.95)])
        let l = e.map { log(Double($0) + top * 1e-3 + 1e-12) }
        var d = [Double](repeating: 0, count: n)
        for i in 2..<n { d[i] = max(0, l[i] - l[i - 2]) }
        let ref = d.sorted()[Int(Double(n) * 0.98)] + 1e-9
        return d.map { min(1.5, $0 / ref) }
    }

    private static func median(_ beats: [Double]) -> Double {
        var d: [Double] = []
        for i in 1..<beats.count { d.append(beats[i] - beats[i - 1]) }
        d.sort()
        return d[d.count / 2]
    }

    /** mean strength under a pulse train with period P at its best phase */
    private static func comb(_ nov: UnsafeBufferPointer<Double>, _ P: Double, _ lo: Int, _ len: Int) -> Double {
        let n = Int(Double(len - 1) / P)
        guard n >= 2 else { return 0 }
        var best = 0.0
        var ph = 0.0
        while ph < P {
            var sum = 0.0
            var x = Double(lo) + ph + 0.5
            for _ in 0..<n {
                sum += nov[min(nov.count - 1, Int(x))]
                x += P
            }
            best = max(best, sum)
            ph += 1
        }
        return best / Double(n)
    }

    /** judged on 12 s pieces, so a rounded tempo does not drift away over the song */
    private static func tempo(_ nov: [Double], _ fps: Double) -> Double {
        let win = Int(fps * 12)
        var pieces: [(at: Int, mean: Double)] = []
        var s = 0
        while s + win < nov.count {
            pieces.append((s, nov[s..<(s + win)].reduce(0, +) / Double(win)))
            s += win
        }
        guard !pieces.isEmpty else { return 0 }
        let mid = pieces.map(\.mean).sorted()[pieces.count / 2]
        let ok = pieces.filter { $0.mean > 0.3 * mid }
        guard mid > 0, !ok.isEmpty else { return 0 }
        var best = 0.0, bpm = 0.0
        nov.withUnsafeBufferPointer { p in
            var b = 70.0
            while b < 180 {
                let P = fps * 60 / b
                var sc = 0.0
                for q in ok { sc += (comb(p, P, q.at, win) + 0.7 * comb(p, P / 2, q.at, win)) / (q.mean + 1e-6) }
                let off = log2(b / 118) / 0.75
                sc *= exp(-0.5 * off * off)
                if sc > best { best = sc; bpm = b }
                b += 0.5
            }
        }
        return bpm
    }

    /** the beats as the best chain through the hits: the distance may change a little from one to the next */
    private static func track(_ nov: [Double], P: Double) -> [Double] {
        let N = nov.count
        let lo = Int((P * 0.8).rounded()), hi = Int((P * 1.25).rounded())
        let mean = nov.reduce(0, +) / Double(N)
        let sd = (nov.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(N)).squareRoot() + 1e-9
        let pen: [Double] = (lo...hi).map { lag in
            let r = log(Double(lag) / P)
            return -300 * r * r
        }
        var C = [Double](repeating: 0, count: N)
        var B = [Int](repeating: -1, count: N)
        for i in 0..<N {
            let o = nov[i] / sd
            guard i > hi else { C[i] = o; continue }
            var bv = -Double.infinity, bl = lo
            for lag in lo...hi {
                let v = C[i - lag] + pen[lag - lo]
                if v > bv { bv = v; bl = lag }
            }
            C[i] = o + bv
            B[i] = i - bl
        }
        var i = max(0, N - Int(P))
        for j in i..<N where C[j] > C[i] { i = j }
        var out: [Double] = []
        while i >= 0 { out.append(Double(i)); i = B[i] }
        return out.reversed()
    }

    /** every beat on the line through its neighbours: no jitter, and in time through parts without drums */
    private static func straighten(_ b: [Double]) -> [Double] {
        let n = b.count, R = 12
        guard n > 4 else { return b }
        return b.indices.map { i in
            let a = max(0, i - R), z = min(n - 1, i + R)
            let c = Double(z - a + 1)
            var mx = 0.0, my = 0.0
            for j in a...z { mx += Double(j - i); my += b[j] }
            mx /= c; my /= c
            var xy = 0.0, xx = 0.0
            for j in a...z {
                let dx = Double(j - i) - mx
                xy += dx * (b[j] - my)
                xx += dx * dx
            }
            return my - xy / xx * mx
        }
    }

    /** every beat moved onto the hits around it, finer than a frame: the straight line through the beats is right on
        average, but a live drummer drifts a little – the median offset of the clear hits within ±6 beats follows that */
    private static func align(_ b: [Double], _ nov: [Double]) -> [Double] {
        let n = b.count, N = nov.count
        guard n > 8, N > 4 else { return b }
        let P = median(b)
        let reach = max(2, Int((P * 0.12).rounded()))
        var off = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            let c = Int(b[i].rounded())
            let lo = max(1, c - reach), hi = min(N - 2, c + reach)
            guard lo <= hi else { continue }
            var bi = -1, bv = 0.5
            for k in lo...hi where nov[k] > bv && nov[k] >= nov[k - 1] && nov[k] >= nov[k + 1] { bv = nov[k]; bi = k }
            guard bi > 0 else { continue }
            // the peak between the frames (parabola through the three around it)
            let y0 = nov[bi - 1], y1 = nov[bi], y2 = nov[bi + 1]
            let den = y0 - 2 * y1 + y2
            let d = den < -1e-9 ? max(-0.5, min(0.5, 0.5 * (y0 - y2) / den)) : 0
            off[i] = Double(bi) + d - b[i]
        }
        return (0..<n).map { i in
            var v: [Double] = []
            for j in max(0, i - 6)...min(n - 1, i + 6) { if let o = off[j] { v.append(o) } }
            guard v.count >= 5 else { return b[i] }
            v.sort()
            return b[i] + max(-0.08 * P, min(0.08 * P, v[v.count / 2]))
        }
    }

    /** share of the strong hits on the 8th and 16th notes (± 22 ms), chance taken out */
    private static func gridFit(_ nov: [Double], _ b: [Double], _ fps: Double) -> Double {
        let P = median(b), tol = 0.022 * fps / P
        var j = 0, n = 0.0, on8 = 0.0, on16 = 0.0
        for i in 2..<(nov.count - 2) where nov[i] > 0.8 {
            let x = Double(i)
            guard x > b[0], x < b[b.count - 1] else { continue }
            let m1 = max(nov[i - 2], nov[i - 1]), m2 = max(nov[i + 1], nov[i + 2])
            guard nov[i] >= m1, nov[i] >= m2 else { continue }
            while j + 2 < b.count && b[j + 1] <= x { j += 1 }
            let g = (x - b[j]) / (b[j + 1] - b[j])
            n += 1
            if abs(g * 2 - (g * 2).rounded()) / 2 < tol { on8 += 1 }
            if abs(g * 4 - (g * 4).rounded()) / 4 < tol { on16 += 1 }
        }
        guard n >= 20 else { return 0 }
        let c8 = min(0.9, tol * 4), c16 = min(0.9, tol * 8)
        return (on16 / n - c16) / (1 - c16) + 0.5 * (on8 / n - c8) / (1 - c8)
    }

    /** beats where the low end jumps up and stays: the drop, or where the beat sets in */
    private static func findDrops(_ low: [Float], _ beats: [Double], _ P: Double) -> [Double] {
        let w = P < 0.42 ? 2 : 1
        let b = stride(from: 0, to: beats.count, by: w).map { beats[$0] }
        var l: [Double] = []
        for i in 0..<(b.count - 1) {
            let x = max(0, Int(b[i])), y = min(low.count, max(x + 1, Int(b[i + 1])))
            guard y > x else { break }
            var s = 0.0
            for k in x..<y { s += Double(low[k]) }
            l.append(10 * log10(s / Double(y - x) + 1e-9))
        }
        let m = l.count
        guard m > 24 else { return [] }
        let ref = l.sorted()[Int(Double(m) * 0.75)]
        l = l.map { max($0, ref - 24) }
        func mean(_ a: Int, _ z: Int) -> Double { l[a..<z].reduce(0, +) / Double(z - a) }
        var c: [(rise: Double, i: Int)] = []
        for i in 1..<(m - 7) {
            let next = mean(i, i + 8)
            let rise = next - min(mean(max(0, i - 2), i), mean(max(0, i - 4), i))
            guard rise >= 7, next >= ref - 5, l[i] >= ref - 6, l[i] - l[i - 1] >= 5 else { continue }
            c.append((rise, i))
        }
        c.sort { $0.rise > $1.rise }
        var out: [Int] = []
        for x in c where out.count < 6 && !out.contains(where: { abs($0 - x.i) < 20 }) { out.append(x.i) }
        return out.sorted().map { b[$0] }
    }
}
