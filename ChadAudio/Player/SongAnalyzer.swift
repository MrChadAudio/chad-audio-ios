import Foundation
import AVFoundation

// Offline analysis of a downloaded song for the AI transition: tempo + beat grid + downbeats, where the sound
// starts / ends, where the outro begins (energy clearly below the song's average) and the average loudness.
// The desktop measures this live while the songs play; on the iPhone the whole file is here, so it is computed
// once (≈ 0.3 s per song) and cached next to the audio file.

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

    var beatSec: Double { bpm > 0 ? 60 / bpm : 0 }
    var hasBeat: Bool { bpm > 0 && conf >= 1.5 }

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

final class SongAnalyzer {
    static let shared = SongAnalyzer()

    private var mem: [String: SongAnalysis] = [:]
    private var running = Set<String>()
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "chad.analyzer", qos: .utility)

    func cached(_ id: String) -> SongAnalysis? {
        if let a = lock.withLock({ mem[id] }) { return a }
        let url = Self.cacheURL(id)
        guard let data = try? Data(contentsOf: url), let a = try? JSONDecoder().decode(SongAnalysis.self, from: data) else { return nil }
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

    static func run(_ url: URL) -> SongAnalysis? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let fmt = f.processingFormat
        let sr = fmt.sampleRate
        let ch = Int(fmt.channelCount)
        let total = f.length
        guard total > Int64(sr * 5), let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536) else { return nil }

        // per hop (≈ 23 ms): full-band and low-band (< ~150 Hz) energy
        let hop = sr > 46000 ? 1024 + 90 : 1024
        let fps = sr / Double(hop)
        var eAll: [Float] = [], eLow: [Float] = []
        eAll.reserveCapacity(Int(Double(total) / Double(hop)) + 2)
        eLow.reserveCapacity(eAll.capacity)
        let aLow = Float(1 - exp(-2 * Double.pi * 150 / sr))
        var lp: Float = 0, accA: Float = 0, accL: Float = 0, n = 0
        while f.framePosition < total {
            buf.frameLength = 0
            do { try f.read(into: buf, frameCount: 65536) } catch { break }
            let len = Int(buf.frameLength)
            if len == 0 { break }
            guard let data = buf.floatChannelData else { break }
            for i in 0..<len {
                var s: Float = data[0][i]
                if ch > 1 { s = (s + data[1][i]) * 0.5 }
                lp += (s - lp) * aLow
                accA += s * s
                accL += lp * lp
                n += 1
                if n == hop {
                    eAll.append(accA / Float(hop)); eLow.append(accL / Float(hop))
                    accA = 0; accL = 0; n = 0
                }
            }
        }
        let N = eAll.count
        guard N > Int(fps * 5) else { return nil }
        let dur = Double(total) / sr

        // levels in dB, sound start / end
        let db = eAll.map { 10 * log10(Double($0) + 1e-10) }
        let peak = db.max() ?? -100
        let floorDb = peak - 38
        let firstIdx = db.firstIndex { $0 > floorDb } ?? 0
        let lastIdx = db.lastIndex { $0 > floorDb } ?? (N - 1)
        let firstSound = Double(firstIdx) / fps
        let lastSound = Double(lastIdx + 1) / fps
        let loud = db[firstIdx...lastIdx].filter { $0 > peak - 30 }
        let lvlAvg = loud.isEmpty ? peak - 12 : loud.reduce(0, +) / Double(loud.count)

        // outro: from where (in the last part of the song) the 3 s smoothed level stays 6 dB under the average
        let win = max(1, Int(fps * 3))
        var smooth = [Double](repeating: -100, count: N)
        var acc: Double = 0
        for i in 0..<N {
            acc += db[i]
            if i >= win { acc -= db[i - win] }
            smooth[i] = acc / Double(min(i + 1, win))
        }
        var outroIdx = lastIdx
        let minIdx = Int(Double(N) * 0.75)
        var j = lastIdx
        while j > minIdx && smooth[j] < lvlAvg - 6 { j -= 1 }
        if j < lastIdx - Int(fps * 4) { outroIdx = j + 1 }
        let outroAt = Double(outroIdx) / fps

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
        guard a1 - a0 > Int(fps * 12) else {
            return SongAnalysis(dur: dur, bpm: 0, conf: 0, beat0: 0, bar0: 0, firstSound: firstSound, lastSound: lastSound, outroAt: outroAt, lvlAvg: lvlAvg)
        }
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
        bestBpm = fine; bestScore = fineScore

        // related tempi (½, 2×, ⅔, 3⁄2): prefer the one whose grid is sharp AND stays in phase over both halves
        func stability(_ bpm: Double) -> Double {
            let mid = (a0 + a1) / 2
            let P = fps * 60 / bpm
            let p1 = comb(bpm, a0, mid).phase, p2raw = comb(bpm, mid, a1).phase
            // phase of the second half expressed relative to a0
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
        // beat grid anchored at the analysed window, moved back to the first beat of the song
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
        return SongAnalysis(dur: dur, bpm: conf >= 1.5 ? bpm : 0, conf: conf, beat0: beat0, bar0: bar0,
                            firstSound: firstSound, lastSound: lastSound, outroAt: outroAt, lvlAvg: lvlAvg)
    }
}
