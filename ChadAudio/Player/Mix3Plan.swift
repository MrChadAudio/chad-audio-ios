import Foundation

// AI Transition 3.0 – the planner, a line-by-line port of the desktop app's src/lib/mix3/plan.ts. From the two song
// maps it builds candidates (where A leaves, where B comes in, how long, which technique), scores each one like a
// DJ would and turns the best into a score of events on one time line: audible seconds around the "one" where A's
// bar ka and B's bar kb sound together.
//   blend – long phrase blend (8–16 bars) with a bass swap, B swells in, A washes out into its reverb
//           (steady grid, ≤ 10 % stretch)
//   wash  – seamless filter blend for songs whose tempos are too far apart to beat-match: over ~8 bars B grows in
//           under A without bass and high-passed while A washes out into its reverb; on B's bar line A's bass
//           leaves, B opens fully, A's rest rings out in reverb and echo
//   cut / echo – no longer picked (a hard cut felt too dry); kept for the code paths only
//   vox   – vocal handover (question / answer), 2–4 bars, bass swap on the one
//   melt  – 4.0: the flowing handover for songs that do not fit a long blend. The planner takes from its normal plan the
//           second of B where A would be completely gone and lets B grow towards it under A (no bass, high-passed, 1 – 8
//           bars, as long as voices, keys and beats allow). On the one the bass changes hands, A melts away behind B over
//           1 – 4 bars in its own echo and hall. Beat-matched whenever the tempos allow it. Nothing ever stops dead.

enum Mix3Tech: String { case blend, wash, cut, echo, vox, melt }

/** one change on one deck – the same keys as the desktop deck messages */
struct Mix3Msg {
    var gain: Double?, gainSec: Double?
    var lo: Double?, mid: Double?, hi: Double?, eqSec: Double?
    var vocal: Double?, stemSec: Double?
    var cut: Double?, cutSec: Double?
    var echoTime: Double?, echoFb: Double?, echoOut: Double?, echoOutSec: Double?, echo: Double?, echoSec: Double?
    var rev: Double?, revSec: Double?
    var riser: Double?, riserLvl: Double?
}

struct Mix3Ev { var t: Double; var deckA: Bool; var msg: Mix3Msg }

struct Mix3Cand {
    var tech: Mix3Tech
    var ka: Int, kb: Int
    var exitT: Double, entryT: Double
    var mul: Double, m: Double
    var bars: Int, swap: Int
    var gainB: Double
    var score: Double
    var parts: [String: Double] = [:]
    /** melt: bars B grows in before the one = swap, bars A rings on = bars; beats locked */
    var matched = false
}

struct Mix3PlanResult {
    var c: Mix3Cand
    var events: [Mix3Ev]
    var bIn: Double, commitT: Double, endT: Double
    /** the first change that is heard on A (a handover starts working on A before B is heard) */
    var lead: Double
    var rateB: Double, rateA: Double
    var label: String
    var n: Int
    /** A's felt tempo as heard (BPM) */
    var bpmA: Double
}

struct Mix3Opts {
    var posA: Double
    var rate: Double
    var reverb: Bool
    var prep: Double = 12
    /** AI Transition 4.0: "mix", "blend" or "melt" (nil = 3.0) */
    var flow: String? = nil
}

enum Mix3Planner {
    static let KILL = -26.0
    /** 4.0: the longest blend, how deep in B a handover may land, the longest build-up before it (s) */
    static let BLEND_MAX = 33.0, FLOW_MAX = 75.0, FLOW_LEAD = 8.0

    private static func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { x < a ? a : x > b ? b : x }
    private static func soft(_ part: Double, _ conf: Double) -> Double { clamp(conf) * part + (1 - clamp(conf)) * 0.5 }
    private static func bt(_ m: SongMap, _ k: Int) -> Double { m.t0 + Double(k) * m.bar }
    private static func at(_ x: [Double], _ i: Int, _ d: Double) -> Double { i >= 0 && i < x.count ? x[i] : d }
    private static func pmean(_ x: [Double], _ a: Int, _ b: Int) -> Double {
        var s = 0.0, n = 0
        let lo = max(0, a), hi = min(x.count, b)
        if lo < hi { for i in lo..<hi { s += pow(10, x[i] / 10); n += 1 } }
        return n > 0 ? 10 * log10(s / Double(n) + 1e-12) : -70
    }
    private static func amean(_ x: [Double], _ a: Int, _ b: Int) -> Double {
        var s = 0.0, n = 0
        let lo = max(0, a), hi = min(x.count, b)
        if lo < hi { for i in lo..<hi { s += x[i]; n += 1 } }
        return n > 0 ? s / Double(n) : 0
    }
    private static func median(_ x: ArraySlice<Double>) -> Double { let v = x.filter { $0.isFinite }.sorted(); return v.isEmpty ? 0 : v[v.count >> 1] }
    private static func slice(_ x: [Double], _ a: Int, _ b: Int) -> ArraySlice<Double> { let lo = max(0, min(a, x.count)), hi = max(lo, min(b, x.count)); return x[lo..<hi] }
    /// mean power (from the sixteenths) between two song times
    private static func power(_ m: SongMap, _ s0: Double, _ s1: Double) -> Double {
        let slots = Double(MIX3_SLOTS)
        let q0 = Int(((s0 - m.t0) / m.bar * slots).rounded(.down))
        let q1 = max(q0 + 1, Int(((s1 - m.t0) / m.bar * slots + 0.5).rounded(.down)))
        var s = 0.0
        var q = max(0, q0)
        while q < min(m.eSlots.count, q1) { s += pow(10, m.eSlots[q] / 10); q += 1 }
        return s / Double(q1 - q0)
    }
    private static func voxS(_ m: SongMap, _ k: Int, _ q0: Int = 0, _ q1: Int = MIX3_SLOTS) -> Double {
        k < 0 || k >= m.nBars ? 0 : amean(m.voxSlots, k * MIX3_SLOTS + q0, k * MIX3_SLOTS + q1)
    }
    private static func mmss(_ s: Double) -> String { String(format: "%d:%02d", Int(s / 60), Int(s.truncatingRemainder(dividingBy: 60))) }
    private static func r2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    /** Camelot wheel: 1 same key, 0.85 relative, 0.75 neighbour, 0 clash */
    static func keyFit(_ ak: Int, _ am: Bool, _ bk: Int, _ bm: Bool) -> Double {
        func cam(_ k: Int, _ minor: Bool) -> Int { let pc = (((minor ? k + 3 : k) % 12) + 12) % 12; return ((pc * 7) % 12 + 7) % 12 + 1 }
        let x = cam(ak, am), y = cam(bk, bm)
        if x == y && am == bm { return 1 }
        if x == y { return 0.85 }
        let d = min((x - y + 12) % 12, (y - x + 12) % 12)
        return d == 1 && am == bm ? 0.75 : 0
    }

    private static func tempoRel(_ a: SongMap, _ b: SongMap) -> (m: Double, mul: Double) {
        var best = (m: 1.0, mul: 1.0, s: Double.infinity)
        for m in [1.0, 2, 0.5] {
            let mul = a.bpm / (b.bpm * m), s = abs(log(mul))
            if s < best.s { best = (m, mul, s) }
        }
        return (best.m, best.mul)
    }

    static func makePlan(_ a: SongMap, _ b: SongMap, _ o: Mix3Opts) -> Mix3PlanResult? {
        let rate = o.rate > 0 ? o.rate : 1, prep = o.prep
        let barA = a.bar / rate
        let tr = tempoRel(a, b)
        let stretch = abs(tr.mul - 1)
        let groove = tr.m == 1 ? 1 : 0.6 + 0.4 * (1 - min(a.feltConf, b.feltConf))
        let kf = keyFit(a.key, a.minor, b.key, b.minor)
        let keyConf = min(a.keyConf, b.keyConf)
        let loA = median(slice(a.lo, a.musicStart, a.musicEnd)), loB = median(slice(b.lo, b.musicStart, b.musicEnd))
        let voxConf = min(a.voxConf, b.voxConf)
        let aEnd = min(a.musicEnd, a.nBars)
        let playEnd = a.dur - 0.4

        let kaMin = max(1, Int(((o.posA + prep * rate - a.t0) / a.bar).rounded(.up)))
        var exits: [Int] = []
        if kaMin <= aEnd {
            for k in kaMin...aEnd where (bt(a, aEnd) - bt(a, k)) / rate <= 75 {
                // 4.0, like the desktop: never before 60 % of A
                if o.flow != nil && (bt(a, k) < a.dur * 0.6 || (a.dur - bt(a, k)) / rate > 75) { continue }
                exits.append(k)
            }
        }
        var entries: [Int] = []
        // 4.0, like the desktop: B comes in within its first 45 s (at most 30 % of it)
        let entryMax = o.flow != nil ? min(45, b.dur * 0.3) : 100
        var k = b.musicStart
        while k < min(b.nBars - 6, b.musicStart + 64) {
            if bt(b, k) > entryMax { break }
            let firstVox = voxS(b, k, 0, 6) > 0.55 && voxS(b, k - 1, 0, 12) < 0.35
            if k == b.musicStart || at(b.phrase, k, 0) >= 0.45 || at(b.nov, k, 0) >= 1.2 || firstVox { entries.append(k) }
            k += 1
        }
        if exits.isEmpty || entries.isEmpty { return nil }

        func LAof(_ ka: Int) -> Double { pmean(a.loud, ka - 4, ka) }
        func gainFor(_ ka: Int, _ kbAlone: Int) -> Double {
            let LB = pmean(b.loud, kbAlone, kbAlone + 4)
            var g = clamp(LAof(ka) - LB, -9, 3)
            if g > 0 { let pk = max(slice(b.peak, kbAlone, kbAlone + 4).max() ?? -60, -60); g = min(g, max(0, -1 - pk)) }
            return pow(10, g / 20)
        }
        func late(_ endSong: Double) -> Double { clamp(1 - max(0, (bt(a, aEnd) - endSong) / rate - 8) / 45) }
        func skip(_ kb: Int) -> Double { clamp(1 - max(0, bt(b, kb) - 40) / 60) }
        func bBar(_ kb: Int, _ tau: Double, _ mul: Double) -> Int { Int(((bt(b, kb) + tau * rate * mul - b.t0) / b.bar + 1e-6).rounded(.down)) }

        var cands: [Mix3Cand] = []
        func add(_ c: Mix3Cand, _ parts: [String: Double], _ w: [String: Double], _ base: Double) {
            var s = 0.0, wsum = 0.0
            for (key, wt) in w { s += wt * (parts[key] ?? 0.5); wsum += wt }
            var c = c
            c.score = ((s / wsum + base) * 1000).rounded() / 1000
            c.parts = parts
            cands.append(c)
        }
        let bpmOk = min(a.bpmConf, b.bpmConf)
        let barConf = min(a.barConf, b.barConf)
        let LAbody = median(slice(a.loud, a.musicStart, a.musicEnd))

        for ka in exits {
            let LA = LAof(ka)
            let fadeA = clamp((LAbody - 4 - LA) / 6)
            if LA < LAbody - 12 { continue }
            let aCut = max(voxS(a, ka - 1, MIX3_SLOTS - 2), voxS(a, ka, 0, 2))
            for kb in entries {
                let pickB = at(b.pick, kb, 0)
                // ── blend ──
                if stretch <= 0.1 {
                    for N in [32, 16, 8] {
                        if Double(N) * barA > 48 { continue } // a blend much longer than ~45 s drags
                        if bt(a, ka + N) > playEnd || ka + N > a.nBars { continue }
                        let kbEnd = bBar(kb, Double(N) * barA, tr.mul)
                        if kbEnd + 4 > b.nBars { continue }
                        var st = 0.0, on = 0.0
                        for j in 0..<N {
                            let kB = bBar(kb, Double(j) * barA, tr.mul)
                            st += min(at(a.stab, ka + j, 0), at(b.stab, kB, 0)); on += min(at(a.beatOn, ka + j, 0), at(b.beatOn, kB, 0))
                        }
                        st /= Double(N); on /= Double(N)
                        let rhythm = st * clamp(bpmOk * 1.4) * clamp(0.4 + on) * groove
                        if rhythm < 0.22 { continue }
                        var swap = N / 2, best = -1.0
                        for s in 2...(N - 2) {
                            let kB = bBar(kb, Double(s) * barA, tr.mul)
                            let bLo = at(b.lo, kB, -99)
                            let bIn = bLo > loB - 6 && at(b.lo, kB - 1, -99) < bLo - 4 ? 1.0 : 0
                            let aOut = at(a.lo, ka + s, -99) < loA - 9 ? 0.6 : 0
                            let sc = bIn + aOut + (s == N / 2 ? 0.5 : s % 4 == 0 ? 0.3 : s % 2 == 0 ? 0.1 : 0)
                            if sc > best { best = sc; swap = s }
                        }
                        var thin = 0.0
                        for j in 0..<N {
                            if j < swap { thin += at(a.lo, ka + j, -99) < loA - 10 ? 1 : 0 }
                            else { thin += at(b.lo, bBar(kb, Double(j) * barA, tr.mul), -99) < loB - 10 ? 1 : 0 }
                        }
                        var clash = 0.0
                        for j in 0..<N {
                            let kB = bBar(kb, Double(j) * barA, tr.mul)
                            let v = min(voxS(a, ka + j), voxS(b, kB))
                            clash += j < swap ? 0.5 * v : v
                        }
                        clash /= Double(N)
                        let LB = pmean(b.loud, kbEnd, kbEnd + 4)
                        let LBmid = pmean(b.loud, bBar(kb, Double(swap) * barA, tr.mul), kbEnd)
                        let parts: [String: Double] = [
                            "phrase": soft(0.4 * at(a.phrase, ka, 0.5) + 0.25 * at(a.phrase, ka + N, 0.5) + 0.35 * at(b.phrase, kb, 0.5), barConf),
                            "rhythm": rhythm,
                            "vocal": soft(clamp(1 - 2.2 * clash), voxConf) - (1 - voxConf) * 0.12 * (Double(N) / 16),
                            "bass": clamp(1 - (thin / Double(N)) * 2),
                            "energy": clamp(1 - max(0, LA - LB - 2) / 8 - max(0, LA - LBmid - 5) / 8),
                            "tempo": clamp(1 - stretch / 0.12) * groove,
                            "key": soft(kf, keyConf),
                            "late": late(bt(a, ka + N)) * (1 - fadeA),
                            "skip": skip(kb),
                        ]
                        add(Mix3Cand(tech: .blend, ka: ka, kb: kb, exitT: bt(a, ka), entryT: bt(b, kb), mul: tr.mul, m: tr.m, bars: N, swap: swap, gainB: gainFor(ka, kbEnd), score: 0), parts,
                            ["phrase": 0.2, "rhythm": 0.2, "vocal": 0.14, "bass": 0.1, "energy": 0.1, "tempo": 0.1, "key": 0.08, "late": 0.05, "skip": 0.03], N >= 16 ? 0.07 : 0.03)
                    }
                }
                // ── wash: seamless filter blend (any tempo) ──
                do {
                    let L = max(8, min(8 * barA, 16))
                    // B starts up to L before the exit: that much more time to prepare
                    // (4.0 cuts: only its second of B is used, no room for the blend itself is needed)
                    let fits = bt(a, ka) + L * rate <= playEnd && bt(a, ka) - L * rate >= o.posA + prep * rate
                    if fits || (o.flow != nil && o.flow != "blend") {
                        let nov = clamp(at(b.nov, kb, 0) / 2), LB = pmean(b.loud, kb, kb + 4)
                        let parts: [String: Double] = [
                            "phrase": soft(0.5 * at(a.phrase, ka, 0.5) + 0.5 * at(b.phrase, kb, 0.5), barConf),
                            "vocal": soft(clamp(1 - 1.2 * aCut), a.voxConf),
                            "bass": clamp(1 - max(0, loB - 8 - at(b.lo, kb, -99)) / 10),
                            "energy": clamp(0.35 * nov + 0.65 * clamp(1 - max(0, LA - LB - 1) / 7) + (kb == b.musicStart ? 0.1 : 0)),
                            "tempo": clamp(1 - stretch / 0.35),
                            "late": late(bt(a, ka) + L * rate) * (1 - fadeA),
                            "skip": skip(kb),
                        ]
                        add(Mix3Cand(tech: .wash, ka: ka, kb: kb, exitT: bt(a, ka), entryT: bt(b, kb), mul: 1, m: 1, bars: 0, swap: 0, gainB: gainFor(ka, kb), score: 0), parts,
                            ["phrase": 0.24, "vocal": 0.16, "bass": 0.06, "energy": 0.2, "tempo": 0.08, "late": 0.12, "skip": 0.14], -0.08)
                    }
                }
                // ── vocal handover ──
                if stretch <= 0.08 && a.voxConf >= 0.35 && b.voxConf >= 0.35 && pickB >= 0 {
                    let ov = voxConf >= 0.6 ? 4 : 2
                    if bt(a, ka + ov) > playEnd { continue }
                    let aDone = 1 - max(voxS(a, ka, 0, 8), 0.7 * voxS(a, ka + 1))
                    let aHad = max(voxS(a, ka - 1, 0, 12), voxS(a, ka - 2, 4))
                    let bStart = voxS(b, kb, 0, 6)
                    let bQuiet = 1 - voxS(b, kb - 1, 0, MIX3_SLOTS - 3)
                    let st = min(at(a.stab, ka, 0), at(b.stab, kb, 0))
                    let LB = pmean(b.loud, kb, kb + 4)
                    let parts: [String: Double] = [
                        "phrase": soft(0.5 * at(a.phrase, ka, 0.5) + 0.5 * at(b.phrase, kb, 0.5), barConf),
                        "rhythm": st * clamp(bpmOk * 1.4) * groove,
                        "vocal": soft(clamp(aDone * aHad * 1.3) * clamp(bStart * 1.4) * clamp(bQuiet * 1.2), voxConf),
                        "bass": clamp(1 - max(0, loB - 8 - at(b.lo, kb, -99)) / 10),
                        "energy": clamp(1 - max(0, LA - LB - 2) / 8),
                        "tempo": clamp(1 - stretch / 0.08) * groove,
                        "key": soft(kf, keyConf),
                        "late": late(bt(a, ka + ov)) * (1 - fadeA),
                        "skip": skip(kb),
                    ]
                    add(Mix3Cand(tech: .vox, ka: ka, kb: kb, exitT: bt(a, ka), entryT: bt(b, kb), mul: tr.mul, m: tr.m, bars: ov, swap: 0, gainB: gainFor(ka, kb + 1), score: 0), parts,
                        ["phrase": 0.2, "rhythm": 0.14, "vocal": 0.28, "bass": 0.06, "energy": 0.08, "tempo": 0.12, "key": 0.04, "late": 0.04, "skip": 0.04], -0.03)
                }
            }
        }
        guard !cands.isEmpty else { return nil }
        cands.sort { $0.score > $1.score }
        guard let mode = o.flow else { return build(cands[0], a, b, o, cands.count) }

        // ── 4.0 ──
        // how far the sound sinks on the way from A to B (dB under the quieter of both songs, by steps of 1.5 s): no holes
        let A0: Double = pow(10, LAbody / 10)
        let LBbody: Double = median(slice(b.loud, b.musicStart, b.musicEnd))
        func hole(_ x: Int, _ y: Int) -> Double {
            let g = gainFor(x, y)
            let B0: Double = g * g * pow(10, LBbody / 10)
            let ta = bt(a, x), tb = bt(b, y)
            let rb: Double = rate * (stretch <= 0.08 ? tr.mul : 1)
            var low = Double.infinity
            for i in 0..<9 {
                let t: Double = -4.5 + 1.5 * Double(i)
                let pa: Double = power(a, ta + t * rate, ta + (t + 1.5) * rate)
                let pb: Double = g * g * power(b, tb + t * rb, tb + (t + 1.5) * rb)
                let sum: Double = t < 0 ? 0.8 * pa + 0.3 * pb : pb + (t < 3 ? 0.1 * pa : 0)
                low = min(low, sum)
            }
            return 10 * log10(low / min(A0, B0) + 1e-6)
        }
        // clean = both songs really fit: only then a blend beats the handover. Never the long ones (they get muddy).
        func len(_ c: Mix3Cand) -> Double { goneAt(c, b, rate, barA) }
        func isClean(_ c: Mix3Cand) -> Bool {
            func p(_ k: String) -> Double { c.parts[k] ?? 0.5 }
            if p("rhythm") < 0.45 || p("tempo") < 0.35 || p("vocal") < 0.55 { return false }
            if p("key") < 0.43 || p("energy") < 0.55 { return false } // key 0.5 = not known, below = a clash
            let inB = Int((Double(c.swap) * a.bar * c.mul / b.bar + 0.5).rounded(.down))
            return hole(c.ka + c.swap, c.kb + inB) > -9
        }
        let short = cands.filter { ($0.tech == .blend || $0.tech == .vox) && len($0) <= BLEND_MAX }
        if mode == "mix", let c = short.first(where: isClean), c.score >= cands[0].score - 0.1 { return build(c, a, b, o, cands.count) }
        if mode == "blend" { return build(short.first ?? cands.first(where: { $0.tech == .wash }) ?? cands[0], a, b, o, cands.count) }
        // the second of B where A would be gone in the engine's own plan – the best plan whose second is not too deep in B
        func val(_ c: Mix3Cand) -> Double { c.entryT + len(c) * rate * c.mul }
        let far = min(FLOW_MAX, b.dur * 0.4)
        var src = cands[0]
        if let c = cands.first(where: { val($0) <= far }) { src = c } else { for c in cands where val(c) < val(src) { src = c } }
        let v = val(src)
        let last = b.nBars - 5
        let k0 = max(0, min(last, Int(((v - b.t0) / b.bar + 0.5).rounded(.down))))
        // B's one is near it: a strong bar, best the first of a part or the drop after a break, never in the middle of a sung line
        func midLine(_ k: Int) -> Bool {
            if at(b.pick, k, 0) < 0 { return true }
            return voxS(b, k - 1, MIX3_SLOTS - 3) > 0.5 && voxS(b, k, 0, 3) > 0.5
        }
        func weak(_ k: Int) -> Bool { min(at(b.loud, k, -70), pmean(b.loud, k, k + 2)) < LBbody - 5 }
        var ins: [(k: Int, s: Double)] = []
        var y = max(0, k0 - 2), ok = false
        while y <= min(k0 + 16, last) {
            if y > k0 + 10 && (ok || bt(b, y) > far) { break }
            let mid: Bool = midLine(y), wk: Bool = weak(y)
            if !mid && !wk { ok = true }
            let drop: Double = y > 0 ? clamp((at(b.loud, y, 0) - at(b.loud, y - 1, 0)) / 8) : 0
            var s: Double = 0.45 * at(b.phrase, y, 0) + 0.3 * clamp(at(b.nov, y, 0) / 2)
            s += 0.2 * drop - 0.07 * Double(min(abs(y - k0), 8))
            if mid { s -= 1.2 }
            if wk { s -= 0.6 }
            ins.append((k: y, s: s))
            y += 1
        }
        // where A hands over: at the end of a phrase, not through a word, still at full level, late in the song
        var ka = -1, kc = k0, sa = -Double.infinity
        for k in exits {
            if bt(a, k) > playEnd { continue }
            let fadeA = clamp((LAbody - 4 - LAof(k)) / 6)
            let word = max(voxS(a, k - 1, MIX3_SLOTS - 2), voxS(a, k, 0, 2))
            let room = (bt(a, k) - o.posA) / rate - prep // time left for the build-up
            var s = 0.4 * soft(at(a.phrase, k, 0), a.barConf)
            s += 0.22 * soft(clamp(1 - 1.3 * word), a.voxConf)
            s += 0.38 * late(bt(a, k)) - 0.6 * fadeA
            if room < min(FLOW_LEAD, 4 * barA) { s -= 0.5 }
            for y in ins {
                let deep: Double = min(12, max(0, -2.5 - hole(k, y.k)))
                let sum: Double = s + 0.6 * y.s - 0.13 * deep
                if sum > sa { sa = sum; ka = k; kc = y.k }
            }
        }
        if ka < 0 { return build(cands[0], a, b, o, cands.count) }
        // how long both sound together: as long as it stays clear. Locked beats carry up to 8 bars, two free grids only a
        // few seconds; two voices, clashing keys or an entry without music before it make it shorter.
        let matched: Bool = stretch <= 0.08 && min(a.bpmConf, b.bpmConf) >= 0.3
        let mul: Double = matched ? tr.mul : 1
        let barB: Double = b.bar / rate / mul
        let unit: Double = matched ? barA : barB
        let clash: Bool = soft(kf, keyConf) < 0.43
        let limit: Double = matched ? (clash ? 6 : 14) : (clash ? 3.5 : 6)
        func voices(_ n: Int) -> Double {
            var x = 0.0
            for q in 1...n {
                let back = Int((Double(q) * unit / barB).rounded(.up))
                x += min(voxS(a, ka - q), voxS(b, kc - back))
            }
            return x / Double(n)
        }
        var pre = 2 * unit <= limit ? 2 : 1
        for n in [8, 4, 2] {
            let len: Double = Double(n) * unit
            let back = Int((len / barB + 0.5).rounded(.down))
            if len <= limit && kc - back >= 0 && voices(n) < 0.3 { pre = n; break }
        }
        var post = 1
        for n in (clash ? [2, 1] : [4, 2, 1]) where Double(n) * barB <= (matched ? 8.0 : 5.0) { post = n; break }
        let c = Mix3Cand(tech: .melt, ka: ka, kb: kc, exitT: bt(a, ka), entryT: bt(b, kc), mul: mul, m: matched ? tr.m : 1, bars: post, swap: pre, gainB: gainFor(ka, kc), score: src.score, parts: src.parts, matched: matched)
        return build(c, a, b, o, cands.count)
    }

    /** audible seconds after the one until nothing of A is mixed in any more (as build() plays it) */
    private static func goneAt(_ c: Mix3Cand, _ b: SongMap, _ rate: Double, _ barA: Double) -> Double {
        if c.tech != .wash { return Double(c.bars) * barA }
        let rateB = rate * c.mul, barB = b.bar / rateB, L = max(8, min(8 * barA, 16))
        let pre = min(L, max(0, (c.entryT - max(0, b.t0 - 0.05)) / rateB))
        let sw = pre >= L - 0.5 ? 0 : ((L - pre) / barB - 1e-6).rounded(.up) * barB
        return sw + min(2 * barB, 4.5)
    }

    /** the score of events for one candidate */
    static func build(_ c: Mix3Cand, _ a: SongMap, _ b: SongMap, _ o: Mix3Opts, _ n: Int = 1) -> Mix3PlanResult {
        let rate = o.rate > 0 ? o.rate : 1
        let barA = a.bar / rate, beatA = barA / 4
        let rateB = rate * c.mul
        let g = c.gainB
        var ev: [Mix3Ev] = []
        func A(_ t: Double, _ m: Mix3Msg) { ev.append(Mix3Ev(t: t, deckA: true, msg: m)) }
        func B(_ t: Double, _ m: Mix3Msg) { ev.append(Mix3Ev(t: t, deckA: false, msg: m)) }
        let pick = max(0, at(b.pick, c.kb, 0)) / rateB
        var bIn = 0.0, commitT = 0.0, endT = 0.0, lead0 = 0.0
        let H = 0.9
        let KILL = Mix3Planner.KILL

        switch c.tech {
        case .blend:
            let N = c.bars, sw = Double(c.swap) * barA
            let k0 = Int(((c.entryT + sw * rateB - b.t0) / b.bar + 1e-6).rounded(.down)), k1 = Int(((c.entryT + Double(N) * barA * rateB - b.t0) / b.bar + 1e-6).rounded(.down))
            let LAx = pmean(a.loud, c.ka - 4, c.ka), LBm = pmean(b.loud, k0, max(k0 + 1, k1))
            let pkM = max(slice(b.peak, k0, max(k0 + 1, k1)).max() ?? -60, -60)
            let gRide = min(g * 1.41, 1.55, max(g, min(pow(10, (LAx - LBm - 1.5) / 20), pow(10, (-1 - pkM) / 20))))
            B(min(-0.5, -pick - 0.05), Mix3Msg(gain: 0, gainSec: 0, lo: KILL, mid: -8, hi: -2, eqSec: 0, vocal: voxS(b, c.kb, 0, MIX3_SLOTS) > 0.4 ? 0.3 : 1, stemSec: 0))
            bIn = -pick
            // B swells in slowly (up to 4 bars) with a little room on it; A is still at full level: together ≤ ~1.85
            let inSec = max(barA, pick, min(4 * barA, sw * 0.75))
            let gPre = min(g * H, 0.85)
            B(-pick, Mix3Msg(gain: gPre, gainSec: inSec, rev: 0.15 * (o.reverb ? 0.5 : 1), revSec: 0))
            A(0, Mix3Msg(hi: -3, eqSec: barA * 2))
            B(sw / 2, Mix3Msg(mid: -3, eqSec: sw / 2))
            A(sw - 0.03, Mix3Msg(gain: H, gainSec: 0.06, lo: KILL, eqSec: 0.06))
            B(sw - 0.03, Mix3Msg(lo: 0, eqSec: 0.06))
            var bm = Mix3Msg(mid: 0, hi: 0, eqSec: barA, vocal: 1, stemSec: barA, rev: 0, revSec: 2 * barA)
            if gRide > g * H * 1.02 { bm.gain = gRide; bm.gainSec = barA } else if gPre < g * H { bm.gain = g * H; bm.gainSec = barA }
            B(sw + 0.08, bm)
            // after the swap A only carries mids / highs: it steps back so both together stay ≤ ~1.85
            let gBpost = gRide > g * H * 1.02 ? gRide : g * H
            var am = Mix3Msg(mid: -4, hi: -6, eqSec: barA * 2, vocal: voxS(a, c.ka + c.swap, 0, MIX3_SLOTS) > 0.3 ? 0.35 : 1, stemSec: barA)
            if H + gBpost > 1.85 { am.gain = max(0.3, 1.85 - gBpost); am.gainSec = barA }
            A(sw + 0.08, am)
            commitT = sw
            // A leaves over its last four bars, washing out into its reverb and thinning from below
            let fadeAt = max(sw + 0.1, Double(N - (N >= 8 ? 4 : 2)) * barA)
            let wetA = o.reverb ? 0.22 : 0.36
            let fl = Double(N) * barA - fadeAt
            A(fadeAt, Mix3Msg(gain: 0, gainSec: fl, cut: 0.75, cutSec: fl, rev: wetA, revSec: fl * 0.6))
            A(Double(N) * barA, Mix3Msg(rev: 0, revSec: 0.2))
            B(fadeAt, Mix3Msg(gain: g, gainSec: fl))
            endT = Double(N) * barA + 0.25
        case .wash:
            let barB = b.bar / rateB
            let wet = o.reverb ? 0.5 : 1
            let L = max(8, min(8 * barA, 16))
            // B's own music before its entry bar: the blend runs as far before the one as B allows and the rest
            // after it; the full opening lands on one of B's bar lines
            let pre = min(L, max(0, (c.entryT - max(0, b.t0 - 0.05)) / rateB))
            let sw = pre >= L - 0.5 ? 0 : ((L - pre) / barB - 1e-6).rounded(.up) * barB
            let t0 = min(-0.3, sw - L)
            let span = sw - t0
            B(t0 - 0.05, Mix3Msg(gain: 0, gainSec: 0, lo: KILL, mid: -5, hi: 0, eqSec: 0, vocal: 0.45, stemSec: 0, cut: 1.0, cutSec: 0, rev: 0.25 * wet, revSec: 0))
            B(t0, Mix3Msg(gain: g * 0.78, gainSec: span * 0.85, mid: -2, eqSec: span, cut: 0.35, cutSec: span))
            bIn = t0
            A(t0, Mix3Msg(gain: 0.6, gainSec: span, hi: 1.5, eqSec: span, cut: 0.85, cutSec: span, rev: 0.42 * wet, revSec: span))
            let rel = pmean(b.loud, c.kb, c.kb + 2) + 20 * log10(max(1e-3, g)) - pmean(a.loud, c.ka - 2, c.ka)
            func under(_ db: Double, _ mx: Double) -> Double { max(0.05, min(mx, pow(10, (rel - db) / 20))) }
            let riserSec = max(2, min(4 * barA, 8, span))
            A(sw - riserSec, Mix3Msg(riser: riserSec, riserLvl: under(12, 0.16) * (o.reverb ? 0.8 : 1)))
            let tail = min(6 * barB, 12)
            let fadeA = min(2 * barB, 4.5)
            let echoT = b.bpmConf >= 0.3 ? max(0.3, min(1.5, barB / 2 >= 0.6 ? barB / 2 : barB)) : 0.75
            let fb = min(0.6, pow(10, -30 / 20 / max(1, tail / echoT)))
            A(sw - beatA, Mix3Msg(lo: KILL, eqSec: beatA * 0.5, echoTime: echoT, echoFb: fb, echoOut: under(11, 0.35) * wet, echoOutSec: 0, echo: 0.6, echoSec: 0.01, rev: 0.55 * wet, revSec: beatA))
            A(sw - 0.1, Mix3Msg(gain: under(10, 0.4), gainSec: 0.3, lo: KILL, eqSec: 0.06))
            B(sw - 0.05, Mix3Msg(gain: g, gainSec: 0.25, lo: 0, eqSec: 0.1, cut: 0, cutSec: 0.1))
            B(sw + 0.06, Mix3Msg(mid: 0, eqSec: barB, vocal: 1, stemSec: barB / 2, rev: 0, revSec: 2 * barB))
            A(sw + 0.21, Mix3Msg(gain: 0, gainSec: fadeA - 0.16, cut: 1.4, cutSec: fadeA, rev: 0.6 * wet, revSec: fadeA * 0.5))
            A(sw + fadeA, Mix3Msg(echo: 0, echoSec: 0.05, rev: 0, revSec: 0.6))
            A(sw + fadeA + 0.05, Mix3Msg(echoOut: 0, echoOutSec: max(0.5, tail - fadeA - 0.05)))
            commitT = sw
            endT = sw + tail + 0.3
        case .cut:
            B(min(-0.6, -pick - 0.05), Mix3Msg(gain: 0, gainSec: 0, lo: 0, mid: 0, hi: 0, eqSec: 0, vocal: 1, stemSec: 0))
            if pick > 0.02 {
                A(-pick, Mix3Msg(gain: 0.5, gainSec: min(0.08, pick / 2)))
                B(-pick, Mix3Msg(gain: g, gainSec: 0.006))
                bIn = -pick
            } else {
                B(-0.006, Mix3Msg(gain: g, gainSec: 0.006))
                bIn = -0.006
            }
            // the cut with a tail: A's last beat into a delay (in B's time) and a reverb; at the one A loses its
            // bass, drops under B and sweeps up into the highs over one bar while it keeps feeding the delay
            let barB = b.bar / rateB
            let tail = min(4 * barB, 10)
            let fadeA = min(barB, 2.4)
            let echoT = b.bpmConf >= 0.3 ? max(0.3, min(1.5, barB / 2 >= 0.6 ? barB / 2 : barB)) : 0.75
            let fb = min(0.6, pow(10, -30 / 20 / max(1, tail / echoT)))
            let wet = o.reverb ? 0.5 : 1
            let rel = pmean(b.loud, c.kb, c.kb + 2) + 20 * log10(max(1e-3, g)) - pmean(a.loud, c.ka - 2, c.ka)
            func under(_ db: Double, _ mx: Double) -> Double { max(0.05, min(mx, pow(10, (rel - db) / 20))) }
            let gRest = under(12, pick > 0.02 ? 0.3 : 0.35), echoLvl = under(10, 0.45) * wet, riserLvl = under(10, 0.2) * (o.reverb ? 0.8 : 1)
            let riserSec = max(1.5, min(2 * barA, 6))
            A(-riserSec, Mix3Msg(riser: riserSec, riserLvl: riserLvl))
            A(-beatA, Mix3Msg(echoTime: echoT, echoFb: fb, echoOut: echoLvl, echoOutSec: 0, echo: 0.7, echoSec: 0.01, rev: 0.4 * wet, revSec: beatA))
            A(-0.014, Mix3Msg(gain: gRest, gainSec: 0.012, lo: KILL, eqSec: 0.012, vocal: 0.4, stemSec: 0.05, cut: 0.9, cutSec: 0.012))
            A(0.02, Mix3Msg(gain: 0, gainSec: fadeA, cut: 1.4, cutSec: fadeA))
            A(fadeA, Mix3Msg(echo: 0, echoSec: 0.05, rev: 0, revSec: 0.3))
            A(fadeA + 0.05, Mix3Msg(echoOut: 0, echoOutSec: max(0.5, tail - fadeA - 0.05)))
            commitT = 0
            endT = tail + 0.3
        case .echo:
            let echoT = a.bpmConf >= 0.3 ? (beatA < 0.32 ? beatA * 2 : beatA) : 0.375
            let fb = o.reverb ? 0.3 : 0.5
            let tB = (barA > 2.2 ? barA / 2 : barA) * (o.reverb ? 0.5 : 1)
            B(-0.6, Mix3Msg(gain: 0, gainSec: 0, lo: 0, mid: 0, hi: 0, eqSec: 0, vocal: 1, stemSec: 0))
            A(-beatA, Mix3Msg(lo: -8, eqSec: beatA, echoTime: echoT, echoFb: fb, echoOut: 1, echoOutSec: 0, echo: o.reverb ? 0.5 : 0.8, echoSec: 0.01))
            A(-0.014, Mix3Msg(gain: 0, gainSec: 0.008, echo: 0, echoSec: 0.008))
            let hb = at(b.hit, c.kb, -1)
            let hitB = hb >= 0 ? hb / rateB : 0
            let duckEnd = o.reverb ? tB - pick - 0.02 : tB + max(0, hitB) - 0.02
            A(max(0.05, duckEnd - 0.15), Mix3Msg(echoOut: 0, echoOutSec: 0.15))
            B(tB - max(pick, 0.006), Mix3Msg(gain: g, gainSec: 0.006))
            bIn = tB - max(pick, 0.006)
            commitT = tB
            endT = tB + 0.5
        case .melt:
            // ── 4.0: the flowing handover ── B is under A long before the one (no bass, high-passed, a little room), both
            // cross at equal power, the bass changes hands on the one and A melts away under B: thinner, further back, in its own echo
            let wet: Double = o.reverb ? 0.55 : 1
            let barB: Double = b.bar / rateB
            let avail: Double = max(0, (c.entryT - max(0, b.t0 - 0.05)) / rateB - 0.05)
            let pre: Double = min(Double(c.swap) * (c.matched ? barA : barB), avail)
            let post: Double = min(Double(c.bars) * barB, 9)
            let room: Double = max(barA, (c.exitT - o.posA) / rate - o.prep + 1)
            let rel: Double = pmean(b.loud, c.kb, c.kb + 2) + 20 * log10(max(1e-3, g)) - pmean(a.loud, c.ka - 2, c.ka)
            func under(_ db: Double, _ mx: Double) -> Double { max(0.05, min(mx, pow(10, (rel - db) / 20))) }
            let singsA: Bool = voxS(a, c.ka - 1) > 0.4, singsB: Bool = voxS(b, c.kb - 1) > 0.4
            let long: Bool = pre > 1.2 // B has music before its one
            let W: Double = min(room, long ? pre : min(2 * barA, 5))
            let echoT: Double = max(0.2, min(1.2, beatA * 0.75))
            // who carries the last bars: A only steps back as far as B already fills the room, and where A fades by itself B comes up sooner
            let pA: Double = power(a, c.exitT - W * rate, c.exitT)
            let pB: Double = g * g * power(b, c.entryT - max(pre, 0.5) * rateB, c.entryT)
            let pB1: Double = g * g * power(b, c.entryT, c.entryT + 4 * rateB)
            let fill: Double = long ? clamp((10 * log10((pB + 1e-9) / (pA + 1e-9)) + 9) / 6) : 0
            let gA: Double = long ? 1 - 0.26 * fill : 0.88
            let need: Double = clamp((pB1 / (pA + pB + 1e-9)).squareRoot() * 0.9, 0.8, 1.7)
            let gB: Double = long ? max(0.8 * g, min(1.85 - gA, g * need)) : 0.85 * g
            // A makes room: further back and thinner the closer the one comes, never suddenly
            A(-W, Mix3Msg(gain: gA, gainSec: W, hi: 1, eqSec: W, cut: 0.5, cutSec: W, rev: 0.3 * wet, revSec: W))
            if long {
                B(-pre - 0.3, Mix3Msg(gain: 0, gainSec: 0, lo: KILL, mid: -4, hi: -1, eqSec: 0, vocal: singsA && singsB ? 0.25 : 0.7, stemSec: 0, cut: 1, cutSec: 0, rev: 0.28 * wet, revSec: 0))
                B(-pre, Mix3Msg(gain: gB, gainSec: pre * 0.8, mid: -1, hi: 0, eqSec: pre, cut: 0.3, cutSec: pre, rev: 0.12 * wet, revSec: pre))
                bIn = -pre
                // B's first word comes in front of its one: from there the voice belongs to B
                if pick > 0.03 && pick < pre { B(-pick, Mix3Msg(vocal: 1, stemSec: min(0.15, pick))) }
                if singsA { A(-max(pick, beatA), Mix3Msg(vocal: 0.35, stemSec: max(pick, beatA))) }
            } else {
                let lead: Double = min(avail, max(pick, 0.03))
                B(-lead - 0.4, Mix3Msg(gain: 0, gainSec: 0, lo: KILL, mid: 0, hi: 0, eqSec: 0, vocal: 1, stemSec: 0, cut: 0, cutSec: 0, rev: 0.15 * wet, revSec: 0))
                B(-lead, Mix3Msg(gain: g * 0.85, gainSec: max(0.03, lead)))
                bIn = -lead
            }
            // a soft riser over whole beats
            if let n = [16.0, 8, 4].first(where: { $0 * beatA <= min(9, W + 0.01) }) {
                A(-n * beatA, Mix3Msg(riser: n * beatA, riserLvl: under(13, 0.15) * (o.reverb ? 0.8 : 1)))
            }
            // the last beat of A goes into a dotted echo; its bass leaves right before B's comes: never two basslines, but no gap either
            A(-beatA * 0.4, Mix3Msg(lo: KILL, eqSec: beatA * 0.38))
            A(-beatA, Mix3Msg(echoTime: echoT, echoFb: 0.5, echoOut: under(9, 0.5) * wet, echoOutSec: 0.05, echo: 0.6, echoSec: beatA / 2))
            // the one: B opens (bass, full range, full level) while A goes on sounding behind it
            if gB > g { B(-beatA / 2, Mix3Msg(gain: g, gainSec: beatA / 2 - 0.07)) }
            B(-0.06, Mix3Msg(gain: g, gainSec: beatA / 2, lo: 0, eqSec: 0.1, vocal: 1, stemSec: 0.1, cut: 0, cutSec: 0.1))
            B(0.06, Mix3Msg(mid: 0, hi: 0, eqSec: barB, rev: 0, revSec: 2 * barB))
            let voiceA: Double = singsB || voxS(b, c.kb) > 0.4 ? 0.2 : 0.6
            A(-beatA / 4, Mix3Msg(gain: under(7, 0.5), gainSec: beatA / 2, vocal: voiceA, stemSec: beatA / 2))
            let goT: Double = beatA / 4 + 0.02
            A(goT, Mix3Msg(gain: 0, gainSec: post, mid: -5, eqSec: post, cut: 1.2, cutSec: post, echo: 0.35, echoSec: post / 2, rev: 0.5 * wet, revSec: post * 0.5))
            A(post + goT, Mix3Msg(echo: 0, echoSec: 0.1, rev: 0, revSec: 0.8))
            let tail: Double = min(4 * barB, 8)
            A(post + goT + 0.13, Mix3Msg(echoOut: 0, echoOutSec: tail))
            lead0 = -W
            commitT = 0
            endT = post + tail + 0.5
        case .vox:
            let ov = Double(c.bars) * barA
            let lead = max(pick, 0.006)
            B(min(-0.6, -lead - 0.05), Mix3Msg(gain: 0, gainSec: 0, lo: KILL, mid: 0, hi: 0, eqSec: 0, vocal: 1, stemSec: 0))
            B(-lead, Mix3Msg(gain: g * H, gainSec: min(lead, beatA)))
            A(-lead, Mix3Msg(vocal: 0.25, stemSec: max(0.05, lead)))
            A(-0.03, Mix3Msg(lo: KILL, eqSec: 0.06))
            B(-0.03, Mix3Msg(lo: 0, eqSec: 0.06))
            A(0.03, Mix3Msg(gain: 0, gainSec: ov, mid: -6, eqSec: ov, cut: 0.6, cutSec: ov, rev: o.reverb ? 0.22 : 0.4, revSec: ov * 0.5))
            A(ov, Mix3Msg(rev: 0, revSec: 0.3))
            B(ov, Mix3Msg(gain: g, gainSec: barA))
            bIn = -lead
            commitT = 0
            endT = ov + 0.25
        }
        ev.sort { $0.t < $1.t }
        let tech: String
        switch c.tech {
        case .blend: tech = "Blend \(c.bars) Takte, Bass-Tausch nach \(c.swap)"
        case .wash: tech = "Filter-Blend mit Hall"
        case .cut: tech = "Schnitt auf die Eins mit Riser und Hall-/Delay-Fahne"
        case .echo: tech = "Echo-Out"
        case .melt: tech = "Fließende Übergabe, \(c.swap) + \(c.bars) Takte"
        case .vox: tech = "Gesangs-Übergabe \(c.bars) Takt(e)"
        }
        var label = "\(o.flow != nil ? "4.0" : "3.0") · \(tech) · A \(mmss(c.exitT)) → B \(mmss(c.entryT)) · \(Int((b.bpm * c.m * c.mul).rounded()))/\(Int(a.bpm.rounded())) BPM"
        if c.mul != 1 { label += " (\(c.mul > 1 ? "+" : "")\(r2((c.mul - 1) * 100)) %)" }
        label += " · Score \(c.score)"
        return Mix3PlanResult(c: c, events: ev, bIn: bIn, commitT: commitT, endT: endT, lead: min(bIn, lead0), rateB: rateB, rateA: rate, label: label, n: n, bpmA: a.bpm * rate)
    }
}
