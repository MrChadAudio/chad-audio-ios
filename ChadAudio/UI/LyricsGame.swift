import SwiftUI
import AVFoundation

// Lyrics game (port of the desktop Pro's game): the words of the lyrics appear one by one at spots in their
// own field, each with a closing ring and a line running out under it, and have to be tapped in time to keep
// the song going. The third missed word stops the song with a tape stop; the run starts over.
// Difficulty = playback mode. Flow state, Expert, streak reverb, heaven hall, a life back after 30 s clean,
// the countdown and the timings are the desktop's. Only the lyrics to tap are shown (no cinema lyrics).

// MARK: - difficulty + timings (desktop DIFF)

enum GameDiff: String, CaseIterable, Identifiable {
    case easy, normal, nightcore, extreme
    var id: String { rawValue }
    var label: String {
        switch self {
        case .easy: return "Easy"
        case .normal: return "Normal"
        case .nightcore: return "Nightcore"
        case .extreme: return "Extreme"
        }
    }
    /** mode while the run lasts; gap = shortest distance of two targets (song s); late = time to tap (real s);
        rate = a fixed speed for the run (Nightcore 1.2×, Extreme 1.4×) */
    var cfg: (mode: PlayMode, gap: Double, late: Double, rate: Double?) {
        switch self {
        // shorter than the desktop's 1.6 / 1.35 / 1.1 / 0.85 s: on a phone the finger is right on the word
        case .easy: return (.slowed, 0.42, 1.3, nil)
        case .normal: return (.normal, 0.25, 1.05, nil)
        // harder: Nightcore is the one you clear, Extreme the one you have to fight for
        case .nightcore: return (.speed, 0.18, 0.8, 1.25)
        case .extreme: return (.speed, 0.12, 0.6, 1.5)
        }
    }
    var sub: String {
        switch self {
        case .easy: return L("Slowed, mehr Zeit pro Wort")
        case .normal: return L("Originaltempo")
        case .nightcore: return L("1.25× Nightcore, schnell und knapp")
        case .extreme: return L("1.5× Speed, 2 Leben, kein Schild")
        }
    }
}

/** mistakes allowed: the third missed word ends the run (Extreme: the second) */
private let LIVES = 3
extension GameDiff {
    var lives: Int { self == .extreme ? 2 : LIVES }
    /** seconds without a mistake for a life back (Extreme: never) */
    var regen: Double? { self == .extreme ? nil : self == .nightcore ? 45 : 30 }
    /** a long streak brings a shield (not on Extreme) */
    var shield: Bool { self != .extreme }
}
/** song seconds a word arrives in the game after it lights up in the lyrics */
private let LAG = 0.8
/** flow state: after a warm-up of this many words in a row */
private let FLOW = 20
/** seconds with nothing to tap (instrumental) after which the flow state rests */
private let QUIET = 5.0

enum GameHit { case perfect, good, ok, miss, saved }

/** keys mode: what has to be done with a word */
enum NoteKind: CaseIterable {
    case tap, hold, swipe, both, gold, trap, drop
    /** what there is to do in the keys mode / in the beat mode */
    static let keys: [NoteKind] = [.tap, .hold, .swipe, .both, .gold, .trap]
    static let beat: [NoteKind] = [.tap, .hold, .swipe, .both, .gold, .drop]
    var icon: String {
        switch self {
        case .tap: return "hand.tap.fill"
        case .hold: return "arrow.down.to.line"
        case .swipe: return "arrow.left.arrow.right"
        case .both: return "hand.raised.fingers.spread.fill"
        case .gold: return "star.fill"
        case .trap: return "xmark"
        case .drop: return "bolt.fill"
        }
    }
    var label: String {
        switch self {
        case .tap: return L("Tippen")
        case .hold: return L("Halten")
        case .swipe: return L("Wischen")
        case .both: return L("Beide")
        case .gold: return L("3× Punkte")
        case .trap: return L("Finger weg")
        case .drop: return L("Drop")
        }
    }
}

/** keys mode: words in a row for each streak level – every level is worth one multiplier more */
let STREAKS = [10, 25, 50, 80, 120]
func streakLevel(_ combo: Int) -> Int { STREAKS.filter { combo >= $0 }.count }

/** true when the synced lyrics clearly don't fit the song: they run past its end, start too late, end far too
 early or cover only a sliver of it (wrong version / wrong song on lrclib). Unknown length → no verdict. */
func lyricsMismatch(_ lines: [LyricLine], duration: Double) -> Bool {
    guard duration > 20 else { return false }
    let sung = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    guard let first = sung.first, let last = sung.last else { return true }
    if sung.count < 4 { return true }
    if last.t > duration + 3 { return true }
    if first.t > duration * 0.6 { return true }
    if last.t < duration * 0.35 { return true }
    if duration > 60 && last.t - first.t < duration * 0.25 { return true }
    return false
}

struct GameTarget {
    let i: Int
    var text: String
    let t: Double
    let n: Int
    let x: Double
    let y: Double
    let first: Bool
    /** keys mode: the lane (0…3) the word falls down in; -1 in the classic mode */
    var lane: Int = -1
    var kind: NoteKind = .tap
    /** .hold: how long the key stays down (song s) */
    var hold: Double = 0
    /** .swipe: -1 left, 1 right */
    var dir: Int = 0
    /** .both: the key next to it */
    var lane2: Int = -1
    /** the first ones of a kind say what to do */
    var hint: Bool = false
    /** beat mode: 1 kick, 2 snare, 3 both / drop, 4 hi-hat, 8 sung word */
    var drum: Int = 0
    /** the drop lies over all keys: any two will do */
    func on(_ l: Int) -> Bool { kind == .drop || lane == l || lane2 == l }
}

/** keys mode: four lanes, one key under each */
let GAME_LANES = 4

struct LiveWord: Identifiable {
    let target: GameTarget
    var hit: GameHit? = nil
    var at: Date? = nil
    /** keys mode: pressed right, still to be finished (held long enough, swiped, second key) */
    var held = false
    var part = -1
    var err: Double = 0
    var id: Int { target.i }
}

struct GameStats {
    var judged = 0
    var points = 0
    var combo = 0
    var best = 0
    var cleared = 0
    var lives = LIVES
    /** keys mode */
    var score = 0
    var shield = false
    var acc: Double { judged > 0 ? Double(points) / Double(judged * 300) : 1 }
}

/** keys mode: one press on the timing meter (e real s, + early / - late) */
struct TimingMark: Identifiable {
    let id: Int
    let e: Double
    let hit: GameHit
}

struct GamePop: Identifiable {
    let id: Int
    let x: Double
    let y: Double
    let hit: GameHit
    /** a cheer over a run of perfect hits ("KRANK ×7") */
    var word: String? = nil
}

/** what is shouted over a run of perfect hits – the longer the run, the louder */
private func cheer(_ chain: Int) -> String {
    let tiers: [[String]] = [
        [L("Sauber"), L("Nice"), L("Lecker")],
        [L("Stark"), L("Chad!"), L("Smooth")],
        [L("Krank"), L("Brutal"), L("Cooked")],
        [L("Gigachad"), L("Unaufhaltbar"), L("Legendär")],
    ]
    let t = chain >= 25 ? 3 : chain >= 12 ? 2 : chain >= 6 ? 1 : 0
    let list = tiers[t]
    return "\(list[chain % list.count].uppercased()) ×\(chain)"
}

// MARK: - words, placing, ranking

private func syllableCount(_ w: String) -> Int {
    var n = 0, inVowel = false
    for ch in w.lowercased() {
        let v = "aeiouyäöü".contains(ch)
        if v && !inVowel { n += 1 }
        inVowel = v
    }
    return max(1, n)
}

/** start / end of every word: the line is sung from its stamp for ~0.26 s per syllable (desktop wordTimes) */
func lyricWordTimes(_ line: LyricLine, next: Double?) -> [(text: String, s: Double, e: Double)] {
    let end = next ?? line.t + 6
    let parts = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !parts.isEmpty else { return [] }
    let weights = parts.map { Double(syllableCount($0)) + 0.35 }
    let total = weights.reduce(0, +)
    let sylTotal = Double(parts.reduce(0) { $0 + syllableCount($1) })
    let sing = max(0.45, min((end - line.t) * 0.9, sylTotal * 0.26 + 0.2))
    var acc = 0.0
    return parts.enumerated().map { i, text in
        let s = line.t + (acc / total) * sing
        acc += weights[i]
        return (text, s, line.t + (acc / total) * sing)
    }
}

private struct WordGroup { var text: String; var t: Double; var n: Int }

/** every word a target; words closer than the gap are joined into one */
private func groupWords(_ lines: [LyricLine], gap: Double) -> [WordGroup] {
    var out: [WordGroup] = []
    for (li, line) in lines.enumerated() {
        if line.text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        let words = lyricWordTimes(line, next: li + 1 < lines.count ? lines[li + 1].t : nil)
        var n = 0
        for w in words {
            if let last = out.last, n > 0, w.s + LAG - last.t < gap, last.text.count + w.text.count < 18 {
                out[out.count - 1].text += " " + w.text
                continue
            }
            n += 1
            let t = out.last.map { max(w.s + LAG, $0.t + gap * 0.3) } ?? (w.s + LAG)
            out.append(WordGroup(text: w.text, t: t, n: n))
        }
    }
    return out
}

/** small seeded random, so a song always gets the same layout (it can be learned, like a map) */
struct SeededRandom {
    var h: UInt32
    init(_ seed: String) {
        var x: UInt32 = 2166136261
        for u in seed.unicodeScalars { x = (x ^ UInt32(truncatingIfNeeded: u.value)) &* 16777619 }
        h = x
    }
    mutating func next() -> Double {
        h = h &+ 0x6d2b79f5
        var t = h
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4294967296
    }
}

let GAME_FONT: CGFloat = 21
private func boxSize(_ text: String) -> CGSize {
    // short words (I, a, so …) get a 40 % bigger hit area
    // short words (I, a, so …) a little bigger; all hit areas tighter than the desktop
    let grow: CGFloat = text.count <= 3 ? 1.18 : 1
    return CGSize(width: (CGFloat(text.count) * GAME_FONT * 0.6 + 28) * grow, height: (GAME_FONT + 22) * grow)
}

/** places the targets in the field (W × H): a target never overlaps one that is on screen at the same time
    (`vis` song seconds before it); the next word is a short jump away; the same layout on every try */
private func placeTargets(_ groups: [WordGroup], W: Double, H: Double, vis: Double, seed: String) -> [GameTarget] {
    var rnd = SeededRandom(seed)
    let M = 12.0
    var out: [GameTarget] = []
    var px = W / 2, py = H / 2
    for (i, g) in groups.enumerated() {
        let b = boxSize(g.text)
        let bw = Double(b.width), bh = Double(b.height)
        let minX = bw / 2 + 6, maxX = max(minX, W - bw / 2 - 6)
        // top: the score line; bottom: a strip for the messages above the progress bar
        let minY = bh / 2 + 168, maxY = max(minY, H - bh / 2 - 92)
        let others = out.filter { g.t - $0.t < vis }.map { o -> (x: Double, y: Double, w: Double, h: Double) in
            let s = boxSize(o.text)
            return (o.x * W, o.y * H, Double(s.width), Double(s.height))
        }
        func free(_ x: Double, _ y: Double) -> Double {
            var f = Double.infinity
            for o in others { f = min(f, max(abs(o.x - x) - (o.w + bw) / 2, abs(o.y - y) - (o.h + bh) / 2)) }
            return f
        }
        var best = (x: px, y: py, f: -Double.infinity)
        for k in 0..<60 {
            let near = k < 30
            let a = rnd.next() * .pi * 2
            let d = (g.n == 1 ? 0.38 : 0.27) * W + rnd.next() * 0.16 * W
            let x = near ? px + cos(a) * d : minX + rnd.next() * (maxX - minX)
            let y = near ? py + sin(a) * d * 0.9 : minY + rnd.next() * (maxY - minY)
            let cx = min(maxX, max(minX, x)), cy = min(maxY, max(minY, y))
            let f = free(cx, cy)
            if f >= M { best = (cx, cy, f); break }
            if f > best.f { best = (cx, cy, f) }
        }
        px = best.x; py = best.y
        out.append(GameTarget(i: i, text: g.text, t: g.t, n: g.n, x: best.x / W, y: best.y / H, first: g.n == 1))
    }
    return out
}

/** keys mode: every word gets a random lane (seeded – the same song always falls the same way). Two words in one
    lane are at least `minGap` real seconds apart, so they never stack on top of each other; the same lane twice
    in a row is rare. */
/** the beats of a map: every `div`-th step of its grid */
func beatGrid(_ m: BeatMap) -> [Double] {
    let div = max(1, m.div)
    return stride(from: 0, to: m.steps.count, by: div).map { m.steps[$0] }
}

/** keys mode with a clear beat: every word moves onto the nearest step of the song's grid (the word times inside a
    line are only estimated). A word never moves more than ~40 % of a step and never onto or before the word before
    it – then it keeps its own time. */
private func snapToGrid(_ groups: [WordGroup], _ m: BeatMap) -> [WordGroup] {
    let ts = m.steps, n = ts.count
    guard n > 32 else { return groups }
    var out: [WordGroup] = []
    var prevT = -100.0
    for g in groups {
        var lo = 0, hi = n - 1
        while lo < hi { let k = (lo + hi) / 2; if ts[k] < g.t { lo = k + 1 } else { hi = k } }
        let i = lo > 0 && g.t - ts[lo - 1] < ts[lo] - g.t ? lo - 1 : lo
        let stepLen: Double = i + 1 < n ? ts[i + 1] - ts[i] : (i > 0 ? ts[i] - ts[i - 1] : 0.25)
        let off: Double = abs(ts[i] - g.t)
        var w = g
        if off <= stepLen * 0.4 && ts[i] > prevT + 0.05 { w.t = ts[i] }
        if w.t <= prevT { w.t = g.t }
        prevT = w.t
        out.append(w)
    }
    return out
}

private func placeLanes(_ groups: [WordGroup], songRate: Double, diff: GameDiff, seed: String) -> [GameTarget] {
    var rnd = SeededRandom(seed + ":keys")
    let minGap = 0.28 * songRate
    var lastT = [Double](repeating: -100, count: GAME_LANES)
    var prev = -1
    var out: [GameTarget] = []
    // how often a word is something else than a tap, and how many plain ones come in between at least
    let chance: Double = diff == .easy ? 0.4 : diff == .normal ? 0.58 : 0.65
    let rest = diff == .easy ? 3 : 2
    var since = 0
    var seen: [NoteKind: Int] = [:]
    var lastKind: NoteKind = .tap
    for (i, g) in groups.enumerated() {
        var order = Array(0..<GAME_LANES)
        for k in stride(from: order.count - 1, to: 0, by: -1) {
            let j = Int(rnd.next() * Double(k + 1))
            order.swapAt(k, j)
        }
        // free lanes first, the previous lane last (only if nothing else is free)
        let free = order.filter { g.t - lastT[$0] >= minGap }
        let oldest: Int = (0..<GAME_LANES).min(by: { lastT[$0] < lastT[$1] }) ?? 0
        let lane: Int = free.first(where: { $0 != prev }) ?? free.first ?? oldest
        // real seconds to the words around it
        let after: Double = i + 1 < groups.count ? (groups[i + 1].t - g.t) / songRate : 2
        let before: Double = i > 0 ? (g.t - groups[i - 1].t) / songRate : 2
        var t = GameTarget(i: out.count, text: g.text, t: g.t, n: g.n, x: 0, y: 0, first: g.n == 1)
        t.lane = lane
        var trap = false
        since += 1
        if i >= 5 && since > rest {
            let roll = rnd.next(), pick = rnd.next()
            let calm = after >= 0.24 && before >= 0.18
            if after >= 0.8 && lastKind != .hold && roll < 0.8 {
                t.kind = .hold
                t.hold = min(1.5, after - 0.3) * songRate
            } else if roll < chance {
                if pick < 0.36 && calm {
                    let near = [lane - 1, lane + 1].filter { $0 >= 0 && $0 < GAME_LANES && g.t - lastT[$0] >= minGap }
                    if let o = near.first {
                        t.kind = .both
                        t.lane = min(lane, o)
                        t.lane2 = max(lane, o)
                    } else {
                        t.kind = .swipe
                        t.dir = lane == 0 ? 1 : -1
                    }
                } else if pick < 0.72 && calm {
                    t.kind = .swipe
                    t.dir = lane == 0 ? 1 : lane == GAME_LANES - 1 ? -1 : rnd.next() < 0.5 ? -1 : 1
                } else if pick >= 0.72 && pick < 0.86 {
                    t.kind = .gold
                } else if after >= 0.6 && diff != .easy {
                    trap = true
                }
            }
        }
        if t.kind != .tap {
            since = 0
            lastKind = t.kind
            seen[t.kind, default: 0] += 1
            t.hint = seen[t.kind, default: 0] <= 2
        }
        lastT[t.lane] = g.t + t.hold
        if t.lane2 >= 0 { lastT[t.lane2] = g.t }
        prev = t.lane
        out.append(t)
        // a trap falls between two words on a lane of its own
        if trap {
            let at = g.t + after * songRate * 0.5
            if let l = order.first(where: { $0 != t.lane && at - lastT[$0] >= minGap }) {
                var x = GameTarget(i: out.count, text: "", t: at, n: 0, x: 0, y: 0, first: false)
                x.lane = l
                x.kind = .trap
                since = 0
                lastKind = .trap
                seen[.trap, default: 0] += 1
                x.hint = seen[.trap, default: 0] <= 2
                lastT[l] = at
                out.append(x)
            }
        }
    }
    return out
}

enum SongRank: String { case easy = "Easy", normal = "Normal", hard = "Hard", insane = "Insane" }

/** how hard a song is for the game, from its lyrics (words per second over the sung part + the busiest 8 s) */
private func rankSong(_ lines: [LyricLine]) -> (rank: SongRank, wps: Double)? {
    let g = groupWords(lines, gap: GameDiff.normal.cfg.gap)
    guard g.count >= 8 else { return nil }
    let len = max(10, g[g.count - 1].t - g[0].t)
    var peak = 0, j = 0
    for i in 0..<g.count {
        while g[i].t - g[j].t > 8 { j += 1 }
        peak = max(peak, i - j + 1)
    }
    var words = 0, small = 0
    for (i, l) in lines.enumerated() where !l.text.trimmingCharacters(in: .whitespaces).isEmpty {
        for w in lyricWordTimes(l, next: i + 1 < lines.count ? lines[i + 1].t : nil) {
            words += 1
            if w.text.filter({ $0.isLetter || $0.isNumber }).count <= 3 { small += 1 }
        }
    }
    let smallShare = words > 0 ? Double(small) / Double(words) : 0
    let base = Double(g.count) / len * 0.6 + Double(peak) / 8 * 0.4
    let wps = base * (1 + 0.9 * (smallShare - 0.35)) + 0.25 * max(0, Double(words) / len - Double(g.count) / len)
    let r: SongRank = wps < 1.6 ? .easy : wps < 2.3 ? .normal : wps < 3.0 ? .hard : .insane
    return (r, wps)
}

// MARK: - sounds (hitmarker click, miss thud, countdown bells, announcer)

final class GameSfx {
    static let shared = GameSfx()
    private var pool: [String: [AVAudioPlayer]] = [:]
    private var voice: AVAudioPlayer?
    /** the announcer clips, loaded once (reading them from disk on a callout made the game hitch) */
    private var voices: [String: Data] = [:]
    /** everything is played from here, never on the main thread: AVAudioPlayer.play() can block for a few ms
        (a player that just finished prepares itself again), and that was felt as a short lag on a key press */
    private let q = DispatchQueue(label: "chad.game.sfx", qos: .userInteractive)

    private init() {
        let sr = 44100.0
        func wav(_ s: [Float]) -> Data {
            var d = Data()
            func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
            func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
            d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + s.count * 2)); d.append("WAVEfmt ".data(using: .ascii)!)
            u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16)
            d.append("data".data(using: .ascii)!); u32(UInt32(s.count * 2))
            for v in s { var x = Int16(max(-1, min(1, v)) * 32000).littleEndian; d.append(Data(bytes: &x, count: 2)) }
            return d
        }
        // hitmarker: a 4 ms snap of bright noise and a tiny, very short sine knock under it (brighter for a perfect)
        func click(_ level: Int) -> [Float] {
            let n = Int(sr * 0.035)
            var out = [Float](repeating: 0, count: n)
            var prev: Float = 0
            let snap = Int(sr * 0.004)
            for i in 0..<snap {
                let x = Float.random(in: -1...1) * pow(1 - Float(i) / Float(snap), 6)
                out[i] += (x - prev) * 0.55 * [0.8, 0.9, 1][level]   // differenced noise = high-passed snap
                prev = x
            }
            let f0 = [1500.0, 1700, 1950][level], f1 = [1100.0, 1250, 1450][level]
            var ph = 0.0
            for i in 0..<n {
                let t = Double(i) / sr
                let f = t < 0.012 ? f0 * pow(f1 / f0, t / 0.012) : f1
                ph += 2 * .pi * f / sr
                let env = t < 0.0008 ? t / 0.0008 : exp(-(t - 0.0008) / 0.0045)
                out[i] += Float(sin(ph) * env * 0.22)
            }
            return out
        }
        // miss: a soft low thud
        func thud() -> [Float] {
            let n = Int(sr * 0.2)
            var ph = 0.0
            return (0..<n).map { i in
                let t = Double(i) / sr
                ph += 2 * .pi * (220 * pow(90.0 / 220, min(1, t / 0.11))) / sr
                let tri = 2 / Double.pi * asin(sin(ph))
                let env = t < 0.004 ? t / 0.004 : exp(-(t - 0.004) / 0.05)
                return Float(tri * env * 0.4)
            }
        }
        // countdown: a dry clock tick (3, 2, 1) – a snap of noise and a tiny wooden ping –
        // and a lower, fuller "tock" at 0
        func tick(_ go: Bool) -> [Float] {
            let len = go ? 0.12 : 0.06
            let n = Int(sr * len)
            var rng = SeededRandom(go ? "tock" : "tick")
            var prev = 0.0
            let pings: [(Double, Double)] = go ? [(1250, 1), (2500, 0.35)] : [(3200, 1), (5400, 0.4)]
            let dec = go ? 0.018 : 0.006
            return (0..<n).map { i in
                let t = Double(i) / sr
                let x = rng.next() * 2 - 1
                let snap = (x - prev) * exp(-t / 0.0012) * 0.5   // high-passed noise, a millisecond long
                prev = x
                let env = t < 0.0004 ? t / 0.0004 : exp(-(t - 0.0004) / dec)
                let ping = pings.reduce(0.0) { $0 + sin(2 * .pi * $1.0 * t) * $1.1 } * env
                return Float((snap + ping * 0.32) * (go ? 0.9 : 0.75))
            }
        }
        // a new streak level: three quick rising bells
        func rise() -> [Float] {
            let n = Int(sr * 0.42)
            let notes: [(Double, Double)] = [(0, 880), (0.07, 1108.7), (0.14, 1318.5)]
            return (0..<n).map { i in
                let t = Double(i) / sr
                var v = 0.0
                for (s0, f) in notes where t >= s0 {
                    let u = t - s0
                    let env = min(1, u / 0.002) * exp(-u / 0.07)
                    v += (sin(2 * .pi * f * u) + 0.3 * sin(4 * .pi * f * u)) * env
                }
                return Float(v * 0.22)
            }
        }
        // beat mode: the key plays the drum
        func kick() -> [Float] {
            var ph = 0.0
            return (0..<Int(sr * 0.2)).map { i in
                let t = Double(i) / sr
                ph += 2 * .pi * (52 + 130 * exp(-t / 0.018)) / sr
                let snap = exp(-t / 0.002) * 0.25 * sin(2 * .pi * 2400 * t)
                return Float((sin(ph) * exp(-t / 0.055) * 0.85 + snap) * min(1, t / 0.0006))
            }
        }
        func snare() -> [Float] {
            var rng = SeededRandom("snare")
            var prev = 0.0
            return (0..<Int(sr * 0.16)).map { i in
                let t = Double(i) / sr
                let x = rng.next() * 2 - 1
                let hiss = (x - prev * 0.7) * exp(-t / 0.032) * 0.45
                prev = x
                return Float((hiss + sin(2 * .pi * 195 * t) * exp(-t / 0.025) * 0.35) * min(1, t / 0.0006))
            }
        }
        let made: [(String, [Float], Int)] = [("kick", kick(), 4), ("snare", snare(), 4), ("rise", rise(), 1), ("c0", click(0), 4), ("c1", click(1), 4), ("c2", click(2), 4),
                                               ("miss", thud(), 2), ("bell", tick(false), 2), ("go", tick(true), 1)]
        for (k, s, count) in made {
            let d = wav(s)
            pool[k] = (0..<count).compactMap { _ in
                let p = try? AVAudioPlayer(data: d)
                p?.prepareToPlay()
                return p
            }
        }
        for name in ["flow", "expert", "heaven", "streak"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "wav"), let d = try? Data(contentsOf: url) { voices[name] = d }
        }
    }

    private func play(_ k: String, volume: Float) {
        guard let ps = pool[k], !ps.isEmpty else { return }
        q.async {
            let p = ps.first { !$0.isPlaying } ?? ps[0]
            p.currentTime = 0
            p.volume = volume
            p.play()
            // get the others ready again right away, so the next hit starts without a hitch
            for o in ps where o !== p && !o.isPlaying { o.prepareToPlay() }
        }
    }

    /** -1 miss, 0 ok, 1 good, 2 perfect */
    func hit(_ level: Int) { level < 0 ? play("miss", volume: 0.9) : play("c\(level)", volume: 0.9) }
    func drum(_ d: Int) {
        if d & 1 != 0 { play("kick", volume: 0.8) }
        if d & 2 != 0 { play("snare", volume: 0.7) }
    }
    func levelUp() { play("rise", volume: 0.8) }
    func cue(_ go: Bool) { play(go ? "go" : "bell", volume: 0.9) }

    /** announcer callouts: the newest one cuts off the one before */
    func say(_ name: String) {
        let cached = voices[name]
        q.async { [weak self] in
            guard let self else { return }
            let d = cached ?? Bundle.main.url(forResource: name, withExtension: "wav").flatMap { try? Data(contentsOf: $0) }
            guard let d else { return }
            self.voice?.stop()
            self.voice = try? AVAudioPlayer(data: d)
            self.voice?.volume = 0.61
            self.voice?.play()
        }
    }
}

// MARK: - the game

@MainActor
final class LyricsGameModel: ObservableObject {
    enum Phase { case menu, play, fail, done }

    weak var store: AppStore?
    let lines: [LyricLine]
    let trackId: String

    @Published var phase: Phase = .menu
    @Published var live: [LiveWord] = []
    @Published var stats = GameStats()
    @Published var pops: [GamePop] = []
    @Published var hurt = 0
    /** Chad fever: the meter fills with good hits; full = 8 s of double points */
    @Published var fever = 0.0
    @Published var feverOn = false
    private var feverTask: Task<Void, Never>?
    /** perfect hits in a row (for the cheers) */
    private var perfChain = 0
    @Published var streak: (id: Int, acc: Double, heaven: Bool)? = nil
    /** keys mode: a new streak level was reached */
    @Published var level: (id: Int, combo: Int, shield: Bool)? = nil
    @Published var flow = false
    @Published var expert = false
    @Published var idle = false
    @Published var count: Int? = nil
    @Published var prog = 0.0
    @Published var reached = 0.0
    @Published var record = false
    @Published var size: CGSize = .zero
    @Published private(set) var targets: [GameTarget] = []

    private var groups: [WordGroup] = []
    let rank: (rank: SongRank, wps: Double)?

    // run state (not published)
    private var next = 0
    private var startAt = 0.0
    private var armed = false
    private var over = false
    private var revOn = false
    private var hvOn = false
    /** when the streak / heaven message last showed – each comes at most once every 15 s (at the 60 % edge the
     streak flickers on and off and would otherwise pop up on every other word) */
    private var streakMsgAt = -100.0
    private var heavenMsgAt = -100.0
    private var clean = 0.0
    private var tickAt = 0.0
    private var quiet = 0.0
    private var cd = 4
    // the countdown runs on the real clock once the run-up plays steadily (a stale engine / web-player
    // position right after the seek used to skip it straight to 0)
    private var goAt = 0.0
    private var steadySince = 0.0
    private var flowOn = false
    private var expOn = false
    private var flowSec = 0.0
    /** seconds the current flow state has been held (actively playing) – a long flow unlocks heaven, then expert */
    private var flowHeld = 0.0
    private(set) var mul = 1.0
    private var fx = (rv: 0.0, hv: 0.0)
    private var popSeq = 0
    private var timer: Timer?
    // the web player reports the position twice a second – extrapolated in between
    private var basePos = 0.0
    private var baseAt = 0.0

    private var prevMode: PlayMode = .normal
    private var prevSpeed = 1.2

    init(lines: [LyricLine], trackId: String) {
        self.lines = lines
        self.trackId = trackId
        rank = rankSong(lines)
    }

    var diff: GameDiff { GameDiff(rawValue: store?.settings.gameDiff ?? "normal") ?? .normal }
    var cfg: (mode: PlayMode, gap: Double, late: Double, rate: Double?) { diff.cfg }
    /** second mode (Settings → Lyrics-Game): the words fall down four lanes onto four keys */
    var keys: Bool { store?.settings.gameMode != "classic" }
    /** third mode (test): the keys mode on the song's own drums. Without a clear beat it is the keys mode. */
    var beat: Bool { store?.settings.gameMode == "beat" && map != nil }
    enum BeatState { case off, loading, ready, none, stream }
    @Published private(set) var beatState: BeatState = .off
    private var map: BeatMap?
    private var layoutFor = ""
    private var layoutKey: String { diff.rawValue + (beat ? ":beat" : keys ? ":keys" : "") }
    /** the drop was hit */
    @Published var boom = 0
    /** real seconds the sound needs to the ear (Bluetooth: a lot) plus what is set by hand */
    private var delay = 0.0

    /** the beat mode was picked (the keys mode loads the beat too, only to put its words on the grid) */
    var wantsBeat: Bool { store?.settings.gameMode == "beat" }
    /** song s of every beat (every `div`-th step of the grid); empty without a clear beat */
    private(set) var grid: [Double] = []

    /** where the song is in its beat: 1 right on a beat, falling to 0 until the next; `bar` on every 4th beat */
    func pulse(_ pos: Double) -> (p: Double, bar: Bool) {
        let n = grid.count
        guard n > 8, pos >= grid[0], pos < grid[n - 1] else { return (0, false) }
        var lo = 0, hi = n - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if grid[m] <= pos { lo = m } else { hi = m - 1 } }
        let len: Double = max(0.05, grid[min(n - 1, lo + 1)] - grid[lo])
        let ph: Double = (pos - grid[lo]) / len
        return (exp(-ph * 4.5), lo % 4 == 0)
    }

    private func loadBeat() {
        guard let s = store, keys else { return }
        guard s.isLocal, let url = Downloads.shared.localURL(trackId) else { beatState = .stream; return }
        beatState = .loading
        let id = trackId
        Task { [weak self] in
            let m = await Task.detached(priority: .userInitiated) { BeatMap.load(id, file: url) }.value
            guard let self else { return }
            let ok = (m?.fit ?? 0) >= 0.08
            self.map = ok ? m : nil
            self.grid = ok ? beatGrid(m!) : []
            self.beatState = ok ? .ready : .none
            if self.phase != .play { self.relayout() }
        }
    }
    /** keys mode: real seconds a word takes from the top to the key */
    var fall: Double {
        switch diff {
        case .easy: return 1.6
        case .normal: return 1.3
        case .nightcore: return 1.0
        case .extreme: return 0.78
        }
    }
    /** keys mode: how far off the beat a press may be (real s) for perfect / good / still ok */
    var keyWin: (perfect: Double, good: Double, ok: Double) {
        let l = cfg.late
        // tighter again (was 0.1 / 0.17 / 0.235): Normal ≈ 85 / 145 / 200 ms
        let k = diff == .extreme ? 0.9 : 1.0
        return (l * 0.08 * k, l * 0.138 * k, l * 0.19 * k)
    }
    /** best runs are kept apart per mode (the keys mode is a different game) */
    private var bestKey: String { "\(trackId):\(diff.rawValue)" + (beat ? ":beat" : keys ? ":keys" : "") }
    var best: GameBest? { store?.settings.gameBest[bestKey] }
    var noLyrics: Bool { targets.isEmpty && size.width > 50 && beatState != .loading }
    /** the lyrics don't match the song's length – the game is not started on them */
    @Published var badSync = false
    func checkSync(_ duration: Double) {
        let bad = !lines.isEmpty && lyricsMismatch(lines, duration: duration)
        if bad != badSync { badSync = bad }
    }

    func open(_ s: AppStore) {
        store = s
        prevMode = s.settings.mode
        prevSpeed = s.settings.speedRate
        s.gameHold = true
        s.gameEnded = false
        relayout()
        loadBeat()
    }

    /** leaving the game: tempo, pitch and the mode from before come back; a song that ended meanwhile moves on */
    func close() {
        timer?.invalidate(); timer = nil
        endPause()
        guard let s = store else { return }
        s.gameHold = false
        streakEnd(1)
        s.local.tapeRelease()
        if s.settings.speedRate != prevSpeed { s.settings.speedRate = prevSpeed }
        if s.settings.mode != prevMode { s.settings.mode = prevMode }
        if s.gameEnded {
            s.gameEnded = false
            Task { await s.next() }
        }
    }

    func layout(_ sz: CGSize) {
        guard abs(sz.width - size.width) > 1 || abs(sz.height - size.height) > 1 else { return }
        size = sz
        if phase != .play { relayout() }
    }

    func setDiff(_ d: GameDiff) {
        store?.settings.gameDiff = d.rawValue
        relayout()
        objectWillChange.send()
    }

    private var songRate: Double {
        let c = cfg
        return c.mode == .slowed ? (store?.settings.slowedRate ?? 0.85) : c.mode == .speed ? (c.rate ?? 1.2) : 1
    }

    private func relayout() {
        guard size.width > 50 else { return }
        let c = cfg
        groups = groupWords(lines, gap: c.gap)
        if beat, let m = map {
            targets = placeBeat(m, lines: lines, songRate: songRate, diff: diff, seed: trackId + diff.rawValue)
        } else if keys {
            // with a clear beat the words land right on the song's grid
            let gs = map.map { snapToGrid(groups, $0) } ?? groups
            targets = placeLanes(gs, songRate: songRate, diff: diff, seed: trackId + diff.rawValue)
        } else {
            // on screen together: the time to tap and the hit fade (in song seconds)
            let vis = (c.late + 0.75) * songRate
            targets = placeTargets(groups, W: Double(size.width), H: Double(size.height), vis: vis, seed: trackId + diff.rawValue)
        }
        layoutFor = layoutKey
    }

    private var span: (a: Double, b: Double) { targets.isEmpty ? (0, 1) : (targets[0].t, targets[targets.count - 1].t) }
    private func progOf(_ pos: Double) -> Double { max(0, min(1, (pos - span.a) / max(1, span.b - span.a))) }

    /** song seconds per real second (mode × the flow's slow-down) */
    func rate() -> Double { (store?.fxConfig.rate ?? 1) * mul }

    /** the song's position right now */
    func songPos() -> Double {
        guard let s = store else { return 0 }
        if s.isLocal { return smoothPos(s.local.position, playing: s.playing && !s.buffering) - delay * rate() }
        let now = CACurrentMediaTime()
        if s.position != basePos { basePos = s.position; baseAt = now }
        return s.playing ? basePos + min(0.6, now - baseAt) * rate() : basePos
    }

    /** the file engine reports its position once per audio buffer (~20 ms steps, now and then a bigger one), which
        made the falling words judder. The game runs its own clock at the song's speed and pulls it gently
        towards the engine; a seek or a big gap snaps it. It never runs backwards. */
    private var smPos = 0.0, smAt = 0.0
    private func smoothPos(_ raw: Double, playing: Bool) -> Double {
        let now = CACurrentMediaTime()
        defer { smAt = now }
        guard playing, smAt > 0, now - smAt < 0.25 else { smPos = raw; return raw }
        let pred = smPos + (now - smAt) * rate()
        let err = raw - pred
        if abs(err) > 0.15 { smPos = raw; return raw }
        smPos = max(smPos, pred + err * min(1, (now - smAt) * 6))
        return smPos
    }

    // MARK: engine hooks (the file engine; a streamed song just pauses)

    private func gameTempo(_ m: Double, _ sec: Double) { if store?.isLocal == true { store?.local.gameTempo(m, sec: sec) } }
    private func streakFx(_ rv: Double, _ hv: Double, _ sec: Double) {
        // desktop send levels: wet ≈ sin(x·π/2) (0.0766 → ~12 %, flow 0.128 → ~20 %, heaven ≤ ~6 %)
        guard store?.isLocal == true else { return }
        store?.local.gameReverb(sin(rv * .pi / 2) + sin(hv * .pi / 2), sec: sec)
    }
    private func streakEnd(_ sec: Double) { if store?.isLocal == true { store?.local.gameReverb(0, sec: sec) } }

    // MARK: run

    func start() {
        guard let s = store else { return }
        if layoutFor != layoutKey || targets.isEmpty { relayout() }
        let av = AVAudioSession.sharedInstance()
        // the words reach the line when the sound reaches the ear (Bluetooth headphones lag a lot)
        delay = keys ? av.outputLatency + av.ioBufferDuration + Double(s.settings.gameOffset) / 1000 : 0
        guard !targets.isEmpty else { return }
        s.gameEnded = false
        let c = cfg
        // Nightcore runs at a fixed 1.2×, Extreme at 1.4×; Easy and Normal get the user's own speed back
        let speed = c.rate ?? prevSpeed
        if s.settings.speedRate != speed { s.settings.speedRate = speed }
        if s.settings.mode != c.mode { s.settings.mode = c.mode }
        s.local.tapeRelease()
        over = false
        record = false
        next = 0
        live = []
        armed = false
        stats = GameStats()
        stats.lives = diff.lives
        endFever()
        perfChain = 0
        prog = 0
        revOn = false; hvOn = false
        streakMsgAt = -100; heavenMsgAt = -100
        clean = 0; tickAt = 0; quiet = 0
        idle = false
        streak = nil
        level = nil
        flow = false; expert = false
        cd = 4
        goAt = 0; steadySince = 0
        flowSec = 0
        flowHeld = 0
        mul = 1
        flowOn = false; expOn = false
        count = nil
        pops = []
        marks = []
        // a run-up of ~3.4 real seconds before the first word (for the countdown), whatever the speed
        startAt = max(0, targets[0].t - 4.0 * rate())
        cues = beatCues()
        basePos = startAt; baseAt = CACurrentMediaTime()
        s.seek(startAt)
        if !s.playing { s.resume() }
        withAnimation(.easeOut(duration: 0.3)) { phase = .play }
        timer?.invalidate()
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /** end of a run: keeps the best try of this song + difficulty (progress first, then accuracy) */
    private func finish(_ how: Phase) {
        guard !over, let s = store else { return }
        over = true
        timer?.invalidate(); timer = nil
        endPause()
        streakEnd(how == .done ? 2.5 : 1.2)
        if mul != 1 { mul = 1; gameTempo(1, how == .done ? 2 : 0) }
        // won: the song sinks away under closing highs, from the last words to the end of the song
        if how == .done, s.isLocal {
            let left = s.duration > 0 ? (s.duration - songPos()) / rate() : 4
            s.local.winFade(max(4, left))
        }
        let p = how == .done ? 1 : prog
        let a = stats.judged > 0 ? stats.acc : 0
        reached = p
        let key = bestKey
        let old = s.settings.gameBest[key]
        let better = p > 0.005 && (old == nil || p > old!.p + 0.0001 || (abs(p - old!.p) <= 0.0001 && a > old!.a))
        record = better && old != nil
        let top = max(stats.score, old?.s ?? 0)
        if better {
            s.settings.gameBest[key] = GameBest(p: p, a: a, s: keys ? top : nil)
        } else if keys, let o = old, top > (o.s ?? 0) {
            s.settings.gameBest[key] = GameBest(p: o.p, a: o.a, s: top)
            record = true
        }
        // statistics: every run counts (a run that never reached a word doesn't)
        if stats.judged > 0 {
            var t = s.settings.gameTotals
            t.runs += 1
            if how == .done { t.done += 1 }
            t.judged += stats.judged
            t.points += stats.points
            s.settings.gameTotals = t
            if let cur = s.current, cur.id == trackId, s.settings.gameTracks[trackId] != cur { s.settings.gameTracks[trackId] = cur }
            if let r = rank?.rank.rawValue, s.settings.gameRank[trackId] != r { s.settings.gameRank[trackId] = r }
        }
        endFever()
        if how == .done { Haptics.success() }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { phase = how }
    }

    private func fail() {
        streakEnd(0.25) // the held reverb must not ring on over the stop
        if store?.isLocal == true { store?.local.tapeStop(1.7) } else { store?.pauseIt() }
        finish(.fail)
    }

    func menu() { withAnimation(.easeOut(duration: 0.3)) { phase = .menu } }

    /** the meter is full: 8 s of double points, then it empties (it waits while the game is paused) */
    private func startFever() {
        feverTask?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { feverOn = true; fever = 1 }
        GameSfx.shared.levelUp()
        Haptics.boom()
        feverTask = Task { @MainActor [weak self] in
            var left = 80
            while left > 0 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.paused { continue }
                left -= 1
                self.fever = Double(left) / 80
            }
            self?.endFever()
        }
    }

    private func endFever() {
        feverTask?.cancel()
        feverTask = nil
        withAnimation(.easeOut(duration: 0.4)) { feverOn = false; fever = 0 }
    }

    private func addPop(_ w: LiveWord, _ hit: GameHit, at: CGPoint?, word: String? = nil) {
        popSeq += 1
        let id = popSeq
        var spot = at
        if spot == nil && w.target.lane >= 0 {
            let geo = KeyGeo(W: size.width, H: size.height)
            spot = CGPoint(x: geo.x(w.target), y: geo.hitY)
        }
        let x = spot.map { Double($0.x) / max(1, Double(size.width)) } ?? w.target.x
        let y = spot.map { Double($0.y) / max(1, Double(size.height)) } ?? w.target.y
        pops = Array(pops.suffix(10)) + [GamePop(id: id, x: x, y: y, hit: hit, word: word)]
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.pops.removeAll { $0.id == id }
        }
    }

    // MARK: pause

    @Published private(set) var paused = false
    private var pausedAt = 0.0
    private var resuming: Task<Void, Never>?

    func togglePause() {
        guard phase == .play, armed else { return }
        if paused && resuming == nil { countIn() } else { pause() }
    }

    private func pause() {
        resuming?.cancel()
        resuming = nil
        if !paused { pausedAt = CACurrentMediaTime() }
        withAnimation(.easeOut(duration: 0.2)) { paused = true; count = nil }
        store?.pauseIt()
    }

    /** 3, 2, 1, then the song goes on where it stopped */
    private func countIn() {
        resuming = Task { @MainActor [weak self] in
            for n in [3, 2, 1] {
                guard let self, !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { self.count = n }
                GameSfx.shared.cue(false)
                Haptics.tap()
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            guard let self, !Task.isCancelled, self.phase == .play else { return }
            GameSfx.shared.cue(true)
            self.store?.resume()
            self.unpause()
        }
    }

    private func unpause() {
        resuming?.cancel()
        resuming = nil
        // the countdown before the first word runs on the real clock
        goAt += CACurrentMediaTime() - pausedAt
        tickAt = 0
        withAnimation(.easeOut(duration: 0.2)) { paused = false; count = nil }
    }

    private func endPause() {
        resuming?.cancel()
        resuming = nil
        if paused { paused = false; count = nil }
    }

    /** waiting for the player: shown with a play button; gone while it counts in */
    var halted: Bool { paused && count == nil }

    /** a word went by untapped: one life less, the third one ends the run */
    private func miss(_ idx: Int) -> Bool {
        live[idx].hit = .miss
        live[idx].at = Date()
        stats.judged += 1
        if stats.shield {
            // the shield from the streak takes this one
            stats.shield = false
            addPop(live[idx], .saved, at: nil)
            GameSfx.shared.hit(-1)
            Haptics.tap()
            return false
        }
        stats.combo = 0
        stats.lives -= 1
        perfChain = 0
        if !feverOn { withAnimation(.easeOut(duration: 0.3)) { fever = max(0, fever - 0.35) } }
        streakEnd(1.4) // the streak is broken: its reverb lets go
        revOn = false
        clean = 0
        flowOn = false; expOn = false
        flow = false; expert = false
        hurt += 1
        addPop(live[idx], .miss, at: nil)
        GameSfx.shared.hit(-1)
        Haptics.tap()
        return stats.lives <= 0
    }

    /** the game loop: spawn words as they come, notice a missed word, the flow, the countdown */
    private func tick() {
        guard phase == .play, let s = store else { return }
        if paused {
            // started again from outside (headphones, lock screen)
            if resuming == nil && s.playing && CACurrentMediaTime() - pausedAt > 1 { unpause() }
            return
        }
        let pos = songPos()
        let tnow = CACurrentMediaTime()
        if !armed {
            // wait until the seek to the run-up has landed and the song plays near it for a moment
            // (a streamed song: long enough for the web player to report once after the seek)
            guard s.playing && !s.buffering && abs(pos - startAt) < 2.5 else { steadySince = 0; return }
            if steadySince == 0 { steadySince = tnow }
            guard tnow - steadySince >= (s.isLocal ? 0.15 : 0.6) else { return }
            armed = true
            goAt = tnow + max(0, (targets.first?.t ?? pos) - pos) / rate()
        }
        let step = tickAt > 0 ? min(0.25, tnow - tickAt) : 0
        tickAt = tnow
        let lastT = targets.last?.t ?? 0
        if s.gameEnded || (!s.playing && !s.buffering && s.duration > 0 && pos >= s.duration - 0.5)
            || (next >= targets.count && prog > 0.9 && pos < lastT - 8) {
            finish(.done)
            return
        }
        if !s.playing || s.buffering { return }
        // countdown: 3, 2, 1 with a soft bell each, the brighter one at 0 when the first word lights up
        if cd > 0 {
            let left = goAt - tnow
            var n = left > 0 ? Int(ceil(left)) : 0
            // with a beat: 3, 2, 1 come on the song's own beats, the 0 on the first word
            if cues.count == 4 { n = cues.filter { $0 > pos }.count }
            if n <= 3 && n < cd {
                cd = n
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { count = n }
                GameSfx.shared.cue(n == 0)
                Haptics.tap()
                if n == 0 {
                    // the 0 shows briefly with the first word, then goes
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 550_000_000)
                        guard let self, self.count == 0 else { return }
                        withAnimation(.easeOut(duration: 0.25)) { self.count = nil }
                    }
                }
            }
        }
        // a flow state held for long slows the song down, slowly, up to 10 % (from 8 s in, all of it after ~50 s)
        if flowOn {
            if !idle { flowSec += step; flowHeld += step }
            let want = 1 - 0.1 * min(1, max(0, flowSec - 8) / 42)
            if abs(want - mul) >= 0.004 { mul = want; gameTempo(want, 0.9) }
        } else if mul != 1 {
            flowHeld = 0
            flowSec = 0
            mul = 1
            gameTempo(1, 1.6)
        }
        // hidden: 30 s of playing without a mistake give one life back
        if let rg = diff.regen, stats.lives < diff.lives {
            clean += step
            if clean >= (beat ? rg / 2 : rg) { clean = 0; stats.lives += 1 }
        } else { clean = 0 }
        // nothing left to tap for a while (instrumental): the flow (look and its reverb) slowly goes away
        if !live.contains(where: { $0.hit == nil }) {
            quiet += step
            if quiet >= QUIET && !idle {
                withAnimation(.easeInOut(duration: 1.2)) { idle = true }
                streakFx(fx.rv, fx.hv, 4)
            }
        }
        let rt = rate()
        // keys mode: a word shows up at the top `fall` seconds before it reaches its key
        let lead = keys ? fall * rt : 0
        let lateBy = keys ? keyWin.ok : cfg.late
        var added: [LiveWord] = []
        while next < targets.count && targets[next].t - lead <= pos {
            added.append(LiveWord(target: targets[next]))
            next += 1
        }
        let now = Date()
        var changed = !added.isEmpty
        var keep = live.filter { w in
            guard let h = w.hit, let at = w.at else { return true }
            return now.timeIntervalSince(at) < (h == .miss ? 0.52 : 0.72)
        }
        if keep.count != live.count { changed = true }
        keep += added
        if changed { live = keep }
        for i in live.indices where live[i].hit == nil {
            let tg = live[i].target
            let dt = (tg.t - pos) / rt
            if tg.kind == .trap {
                // left alone: it falls through
                if dt < -lateBy { live[i].hit = .ok; live[i].at = now }
                continue
            }
            if live[i].held && tg.kind == .hold {
                if pos >= tg.t + tg.hold { finishHold(i, 1) }
                continue
            }
            // a swipe or a second finger gets a moment more
            let extra: Double = live[i].held || live[i].part >= 0 ? 0.2 : 0
            if dt < -lateBy - extra {
                if miss(i) { fail(); return }
            }
        }
        let pr = progOf(pos)
        if pr > prog + 0.004 || (pr > prog && Int(pr * 100) != Int(prog * 100)) { prog = pr }
        if next >= targets.count && !live.contains(where: { $0.hit == nil }) && pos > lastT + 0.6 { finish(.done) }
    }

    func tap(_ i: Int, at: CGPoint?) {
        guard phase == .play, armed, !paused, let idx = live.firstIndex(where: { $0.target.i == i && $0.hit == nil }) else { return }
        let c = cfg
        // how long after it appeared: quick is perfect, only being too late costs
        let after = max(0, (songPos() - live[idx].target.t) / rate())
        let kind: GameHit = after < c.late * 0.36 ? .perfect : after < c.late * 0.66 ? .good : .ok
        // accuracy grows the faster the word is tapped (~0.15 s still counts as full; a slow tap loses ≤ 72.3 %)
        let slow: Double = min(1.0, max(0.0, after - 0.1) / (c.late - 0.1))
        let score: Double = 300.0 * (1.0 - 0.723 * slow)
        judge(idx, kind, Int(score.rounded()), at: at)
    }

    /** keys mode: a key was pressed – the word in its lane nearest to the key counts if it is close enough
        (early or late). A press with no word there costs nothing. */
    func press(_ lane: Int, at: CGPoint) {
        guard phase == .play, armed, !paused else { return }
        let pos = songPos(), rt = rate()
        let w = keyWin
        var pick: (idx: Int, err: Double)?
        var trap: Int?
        for i in live.indices where live[i].hit == nil && live[i].target.on(lane) && !live[i].held && live[i].part != lane {
            let err = (live[i].target.t - pos) / rt
            if live[i].target.kind == .trap {
                if abs(err) <= w.perfect { trap = i }
                continue
            }
            if abs(err) <= w.ok && (pick == nil || abs(err) < abs(pick!.err)) { pick = (i, err) }
        }
        guard let p = pick else {
            if let x = trap, miss(x) { fail() }
            return
        }
        let e = abs(p.err)
        mark(p.err, e <= w.perfect ? .perfect : e <= w.good ? .good : .ok)
        switch live[p.idx].target.kind {
        case .hold, .swipe:
            // only the start: the rest is in `release` / `swipe`
            live[p.idx].held = true
            live[p.idx].err = e
            live[p.idx].part = lane
            if live[p.idx].target.drum == 0 { GameSfx.shared.hit(0) }
            Haptics.tick()
        case .both, .drop:
            if live[p.idx].part < 0 {
                live[p.idx].part = lane
                live[p.idx].err = e
                Haptics.tick()
            } else {
                score(p.idx, max(e, live[p.idx].err), at: nil)
            }
        default:
            score(p.idx, e, at: at)
        }
    }

    /** keys mode: a finger slid sideways on its key */
    func swipe(_ lane: Int, _ dir: Int) {
        guard phase == .play, armed, !paused else { return }
        guard let i = live.firstIndex(where: { $0.hit == nil && $0.held && $0.target.kind == .swipe && $0.target.lane == lane && $0.target.dir == dir }) else { return }
        score(i, live[i].err, at: nil)
    }

    /** keys mode: a key was let go */
    func release(_ lane: Int) {
        guard phase == .play, armed, !paused else { return }
        guard let i = live.firstIndex(where: { $0.hit == nil && $0.held && $0.target.kind == .hold && $0.target.lane == lane }) else { return }
        let t = live[i].target
        let part = (songPos() - t.t) / max(0.1, t.hold)
        // let go a little early is fine; before half of it the word is lost
        if part >= 0.8 { finishHold(i, 1) } else if part >= 0.45 { finishHold(i, part) } else if miss(i) { fail() }
    }

    /** song s of the count-in: three beats before the first word, then the word itself. Beats closer than
        0.4 real s count every second one. Empty without a beat or when the run-up is too short. */
    private func beatCues() -> [Double] {
        guard grid.count > 8, let first = targets.first?.t else { return [] }
        guard let k = grid.lastIndex(where: { $0 < first - 0.08 }) else { return [] }
        let ib: Double = (grid[min(grid.count - 1, k + 1)] - grid[max(0, k - 1)]) / 2
        let m = ib / max(0.1, rate()) < 0.4 ? 2 : 1
        guard k - 2 * m >= 0, grid[k - 2 * m] > startAt + 0.3 else { return [] }
        return [grid[k - 2 * m], grid[k - m], grid[k], first]
    }

    /** keys mode: how far off the last presses were (real s, + early / - late), for the meter over the keys */
    @Published var marks: [TimingMark] = []
    private var cues: [Double] = []
    private var markSeq = 0
    private func mark(_ e: Double, _ hit: GameHit) {
        markSeq += 1
        marks = Array(marks.suffix(11)) + [TimingMark(id: markSeq, e: e, hit: hit)]
    }

    private func finishHold(_ i: Int, _ part: Double) { score(i, live[i].err, at: nil, part: part) }

    /** keys mode: `e` = how far off the beat the press was (real s) */
    private func score(_ idx: Int, _ e: Double, at: CGPoint?, part: Double = 1) {
        let w = keyWin
        let kind: GameHit = part < 1 ? .ok : e <= w.perfect ? .perfect : e <= w.good ? .good : .ok
        // right on the line counts in full; at the edge of the window a press loses ≤ 72.3 % (like a slow tap)
        let off: Double = min(1.0, max(0.0, e - 0.035) / max(0.05, w.ok - 0.035))
        let pts: Double = 300.0 * (1.0 - 0.723 * off) * part
        let gold = live[idx].target.kind == .gold
        judge(idx, kind, Int(pts.rounded()), at: at)
        // the streak: every level is worth one multiplier more, from the second one on it also brings a shield
        let n = stats.combo
        let drop = live[idx].target.kind == .drop
        stats.score += Int(pts.rounded()) * (1 + streakLevel(n)) * (drop ? 5 : gold ? 3 : 1) * (feverOn ? 2 : 1)
        if drop { boom += 1; Haptics.boom() }
        let later = n > 120 && (n - 120) % 40 == 0
        guard STREAKS.contains(n) || later else { return }
        let shield = n >= 25 && !stats.shield && diff.shield
        if shield { stats.shield = true }
        GameSfx.shared.levelUp()
        Haptics.success()
        popSeq += 1
        let id = popSeq
        withAnimation(.spring(response: 0.35, dampingFraction: 0.65)) { level = (id, n, shield) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            if self?.level?.id == id { withAnimation(.easeOut(duration: 0.35)) { self?.level = nil } }
        }
    }

    /** a word was hit: score, combo, sound and the streak / flow / heaven / expert logic */
    private func judge(_ idx: Int, _ kind: GameHit, _ pts: Int, at: CGPoint?) {
        live[idx].hit = kind
        live[idx].at = Date()
        stats.judged += 1
        stats.points += pts
        stats.combo += 1
        stats.best = max(stats.best, stats.combo)
        stats.cleared += 1
        perfChain = kind == .perfect ? perfChain + 1 : 0
        addPop(live[idx], kind, at: at, word: perfChain >= 3 ? cheer(perfChain) : nil)
        if keys && !feverOn {
            let add: Double = kind == .perfect ? 0.06 : kind == .good ? 0.03 : 0.01
            withAnimation(.easeOut(duration: 0.2)) { fever = min(1, fever + add) }
            if fever >= 1 { startFever() }
        }
        let t = live[idx].target
        // beat mode: the song's own drums are the sound – no extra drum or click on top, only the haptic
        if t.drum == 0 {
            GameSfx.shared.hit(kind == .perfect ? 2 : kind == .good ? 1 : 0)
        }
        // a perfect press clicks crisply, so the right timing can be felt
        if kind == .perfect && keys { Haptics.like() } else if t.drum > 0 { Haptics.drum() } else { Haptics.tick() }
        // a long clean streak played well brings in a faint reverb (16+ in a row at 60 %+), later a faint
        // "heaven" hall (60+ in a row at 70 %+, not on Easy, not before 40 % of the song part)
        let cmb = stats.combo, a = stats.acc
        // Nightcore + Extreme are fast: their flow, expert and heaven need ~20 % less (shorter streaks, earlier in
        // the song, 20 % more room below 100 % accuracy)
        let fast = diff == .nightcore || diff == .extreme
        // keys mode is more precise than tapping, so its flow, heaven and expert need ~25 % more:
        // longer streaks and 25 % less room below 100 % accuracy
        let kx = keys ? 1.25 : 1.0
        func n(_ v: Int) -> Int { Int((Double(v) * (fast ? 0.8 : 1) * kx).rounded()) }
        func acc(_ v: Double) -> Double { 1 - (1 - v) * (fast ? 1.2 : 1) / kx }
        func early(_ v: Double) -> Double { fast ? v * 0.8 : v }
        let flowN = n(FLOW), heavenN = n(60)
        let rv = cmb >= 16 && a >= 0.6 ? min(0.0766, 0.036 + Double(cmb - 16) * 0.0018) : 0
        // the longer a clean streak runs, the easier the flow: 70 % at 20 in a row, down to 60 % at 60 in a row,
        // and never before a third of the song part
        let inFlow = prog >= early(1.0 / 3) && cmb >= flowN && a >= acc(max(0.6, 0.7 - Double(cmb - flowN) * 0.0025))
        if !inFlow { flowHeld = 0 }
        // a long flow: heaven after 40 s at 70 % accuracy down to 30 s at 90 %+, expert after 60 s down to 45 s
        let good = max(0, min(1, (a - 0.7) / 0.2))
        let heldHeaven = inFlow && diff != .easy && flowHeld >= 40 - 10 * good
        let heldExpert = inFlow && flowHeld >= 60 - 15 * good
        var hv = diff != .easy && cmb >= heavenN && a >= acc(0.7) && prog >= early(0.4) ? min(0.0396, 0.018 + Double(cmb - heavenN) * 0.00108) : 0
        if heldHeaven { hv = max(hv, min(0.0396, 0.018 + (flowHeld - (40 - 10 * good)) * 0.0006)) }
        quiet = 0
        if idle { withAnimation(.easeInOut(duration: 0.6)) { idle = false } }
        fx = (rv, hv)
        streakFx(inFlow ? max(rv, 0.128) : rv, hv, 1.2)
        let ex = inFlow && ((prog >= early(0.4) && cmb >= n(48) && a >= acc(0.76)) || heldExpert)
        let now = CACurrentMediaTime()
        let newHeaven = hv > 0 && !hvOn && now - heavenMsgAt >= 15
        let newStreak = rv > 0 && !revOn && now - streakMsgAt >= 15
        if ex && !expOn { GameSfx.shared.say("expert") }
        else if inFlow && !flowOn { GameSfx.shared.say("flow") }
        else if newHeaven { GameSfx.shared.say("heaven") }
        else if newStreak { GameSfx.shared.say("streak") }
        flowOn = inFlow
        expOn = ex
        if newHeaven || newStreak {
            if newHeaven { heavenMsgAt = now }
            if newStreak { streakMsgAt = now }
            popSeq += 1
            let id = popSeq
            withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { streak = (id, a, newHeaven) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                if self?.streak?.id == id { withAnimation(.easeOut(duration: 0.4)) { self?.streak = nil } }
            }
        }
        revOn = rv > 0
        hvOn = hv > 0
        if flow != inFlow { withAnimation(.easeInOut(duration: 0.9)) { flow = inFlow } }
        if expert != ex { withAnimation(.easeInOut(duration: 0.9)) { expert = ex } }
    }

    /** a new song while playing (song end, skip) ends the run: its result shows, not the menu */
    func songChanged() {
        if phase == .play && !over { finish(prog >= 0.97 ? .done : .fail) }
    }
}

// MARK: - view

private let taunt: (Double) -> String = { p in p < 0.2 ? "Mach es besser" : p < 0.5 ? "Naja" : p < 0.95 ? "Knapp" : "Aufstieg ...." }
private func grade(_ a: Double) -> String { a >= 0.97 ? "S" : a >= 0.9 ? "A" : a >= 0.8 ? "B" : a >= 0.7 ? "C" : "D" }
private func pct(_ v: Double) -> String { v >= 0.9995 ? "100 %" : String(format: "%.1f %%", v * 100) }

struct LyricsGameView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m: LyricsGameModel
    @State private var shake: CGFloat = 0

    init(lines: [LyricLine], trackId: String) {
        _m = StateObject(wrappedValue: LyricsGameModel(lines: lines, trackId: trackId))
    }

    var body: some View {
        let flowOn = m.flow && !m.idle && m.phase == .play
        let expertOn = flowOn && m.expert
        let calm = m.flow && m.idle && m.phase == .play
        ZStack {
            backdrop(flowOn: flowOn, expert: expertOn, calm: calm)
            GeometryReader { g in
                ZStack {
                    if m.phase == .play {
                        SungLine(lines: m.lines, pos: { m.songPos() }, glow: store.glowA)
                        if m.keys {
                            keyField
                        } else {
                            words
                        }
                        pops
                        progress
                        messages(flowOn: flowOn, expert: expertOn)
                        countdown
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
                .coordinateSpace(name: "field")
                .onAppear { m.layout(g.size) }
                .onChange(of: g.size) { _, s in m.layout(s) }
            }
            .padding(.top, 50)
            .padding(.bottom, 10)
            .padding(.horizontal, 10)
            // a miss shakes the field for a moment
            .modifier(Shake(n: shake))
            if m.feverOn && m.phase == .play {
                FeverGlow().allowsHitTesting(false).transition(.opacity)
            }
            if m.hurt > 0 && m.phase == .play {
                HurtFlash().id(m.hurt).allowsHitTesting(false)
            }
            if m.boom > 0 && m.phase == .play {
                DropFlash(color: store.glowA).id(m.boom).allowsHitTesting(false)
            }
            if m.halted && m.phase == .play {
                Button { m.togglePause() } label: {
                    VStack(spacing: 16) {
                        Image(systemName: "play.fill").font(.system(size: 34, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 92, height: 92)
                            .background(Circle().fill(.white))
                        Text(L("Weiterspielen")).font(.system(size: 19, weight: .heavy)).foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .ignoresSafeArea()
                .transition(.opacity)
            }
            cards
            closeButton
        }
        .statusBarHidden()
        .onAppear { m.open(store) }
        .onDisappear { m.close() }
        .onChange(of: store.current?.id) { _, _ in m.songChanged() }
        .onChange(of: m.hurt) { _, _ in withAnimation(.linear(duration: 0.4)) { shake += 1 } }
        .onReceive(store.clock.$duration.removeDuplicates()) { d in m.checkSync(d) }
    }

    // MARK: backdrop – the cover, dark; the flow state darkens everything but the words

    private func backdrop(flowOn: Bool, expert: Bool, calm: Bool) -> some View {
        GameBackdrop(id: store.current?.id, colorful: store.colorful, a: store.glowRGB.a, b: store.glowRGB.b,
                     flowOn: flowOn, expert: expert, calm: calm)
            .equatable()
    }

    // MARK: words – one clock drives every ring and timer line

    private var words: some View {
        TimelineView(.animation) { _ in
            let pos = m.songPos()
            let rt = m.rate()
            let late = m.cfg.late
            ZStack {
                ForEach(m.live) { w in
                    let dt = (w.target.t - pos) / rt
                    let k = max(0, min(1, 1 + dt / late))
                    GameWord(word: w, k: k, ink: store.accentInk, glow: store.glowA)
                        .position(x: w.target.x * m.size.width, y: w.target.y * m.size.height)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("field")).onChanged { v in
                            if w.hit == nil { m.tap(w.target.i, at: v.location) }
                        })
                }
            }
        }
    }

    // MARK: keys mode – the words fall down four invisible lanes onto four keys

    private var keyField: some View {
        let geo = KeyGeo(W: m.size.width, H: m.size.height)
        return ZStack {
            TimelineView(.animation) { _ in
                let pos = m.songPos()
                let rt = m.rate()
                let fall = m.fall
                let beat = m.pulse(pos)
                ZStack {
                    BeatPulse(p: beat.p, bar: beat.bar, glow: store.glowA, hitY: geo.hitY, keyTop: geo.keyTop)
                    ForEach(m.live) { w in
                        let dt = (w.target.t - pos) / rt
                        // hit words stay on the line while they flash; missed ones keep falling
                        // a word that is being held stays on the line too
                        let trap = w.target.kind == .trap
                        let stays: Bool = (w.hit != nil && w.hit != .miss && !trap) || (w.held && w.hit != .miss)
                        let k: Double = stays ? 0 : dt / fall
                        let way = geo.hitY - geo.topY
                        let y = geo.hitY - CGFloat(k) * way
                        if w.target.kind == .hold && w.hit == nil {
                            // what is left to hold
                            let left: Double = w.held ? max(0, w.target.hold / rt + dt) : w.target.hold / rt
                            let len = max(0, min(y - geo.topY + 20, CGFloat(left / fall) * way))
                            HoldTail(held: w.held, glow: store.glowA)
                                .frame(width: geo.laneW * 0.46, height: len)
                                .position(x: geo.x(w.target), y: y - len / 2)
                        }
                        FallWord(word: w, near: max(0, min(1, 1 - abs(dt) / fall)), width: geo.width(w.target), glow: store.glowA)
                            .position(x: geo.x(w.target), y: y)
                    }
                }
            }
            .allowsHitTesting(false)
            GameKeys(geo: geo, glow: store.glowA, level: streakLevel(m.stats.combo),
                     press: { lane in m.press(lane, at: CGPoint(x: geo.x(lane), y: geo.hitY)) },
                     swipe: { lane, dir in m.swipe(lane, dir) },
                     release: { lane in m.release(lane) })
            TimingMeter(marks: m.marks, window: m.keyWin.ok, glow: store.glowA)
                // under the keys, above the progress bar
                .position(x: m.size.width / 2, y: geo.H - KeyGeo.bottom + 9)
                .allowsHitTesting(false)
        }
    }

    private var pops: some View {
        ForEach(m.pops) { p in
            HitPop(hit: p.hit, color: store.glowA, word: p.word)
                .position(x: p.x * m.size.width, y: p.y * m.size.height)
                .allowsHitTesting(false)
        }
    }

    private var progress: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(LinearGradient(colors: [store.glowA.opacity(0.8), store.accentInk], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, g.size.width * m.prog))
                    }
                }
                .frame(height: 4)
                Text("\(Int(m.prog * 100)) %").font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(DS.C.text2)
                    .frame(width: 40, alignment: .trailing)
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 7)
            .gameGlass(Capsule(), tint: store.glowA)
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
        }
        .animation(.linear(duration: 0.2), value: m.prog)
        .allowsHitTesting(false)
    }

    /** 3, 2, 1, 0 big in the middle of the field */
    private var countdown: some View {
        ZStack {
            if let c = m.count {
                // the count in a glass lens
                Text("\(c)")
                    .font(.system(size: 76, weight: .black).monospacedDigit())
                    .foregroundStyle(.white)
                    .fixedSize()
                    .shadow(color: store.glowA.opacity(0.8), radius: 18)
                    .frame(width: 136, height: 136)
                    .gameGlass(Circle(), tint: store.glowA, strength: 0.35)
                    .id(c)
                    .transition(.asymmetric(insertion: .scale(scale: 1.6).combined(with: .opacity), removal: .scale(scale: 0.6).combined(with: .opacity)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .zIndex(3)
    }

    @ViewBuilder private func messages(flowOn: Bool, expert: Bool) -> some View {
        VStack {
            Spacer()
            ZStack {
                if let l = m.level {
                    VStack(spacing: 1) {
                        Text(L("{n}er-Streak", ["n": l.combo])).font(.system(size: 26, weight: .black))
                        Text(L("{n}× Punkte", ["n": 1 + streakLevel(l.combo)]) + (l.shield ? " · " + L("Schild") : ""))
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.C.text2)
                    }
                    .id(l.id)
                    .transition(.scale(scale: 1.5).combined(with: .opacity))
                } else if let s = m.streak {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.heaven ? L("Himmels-Hall") : L("Streak!")).font(.system(size: 20, weight: .black))
                            Text(L("Genauigkeit") + " " + pct(s.acc)).font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.C.text2)
                        }
                        Image(systemName: "hand.thumbsup.fill").font(.system(size: 22)).foregroundStyle(store.accentInk)
                    }
                    .id(s.id)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else if flowOn {
                    HStack(spacing: 8) {
                        Text(expert ? L("Expert") : L("Flow State"))
                            .font(.system(size: 17, weight: .black)).tracking(2).textCase(.uppercase)
                        Image(systemName: "hand.thumbsup.fill").font(.system(size: 16))
                    }
                    .foregroundStyle(LinearGradient(colors: [.white, store.glowA], startPoint: .leading, endPoint: .trailing))
                    .shadow(color: store.glowA.opacity(0.7), radius: 10)
                    .id(expert ? "x" : "f")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .frame(height: 50)
            // keys mode: above the keys
            .padding(.bottom, m.keys ? KeyGeo.bottom + KeyGeo.keyH + 18 : 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: m.streak?.id)
        .animation(.easeInOut(duration: 0.6), value: flowOn)
        .animation(.easeInOut(duration: 0.6), value: expert)
        .allowsHitTesting(false)
    }

    // MARK: cards

    @ViewBuilder private var cards: some View {
        switch m.phase {
        case .menu: menuCard.transition(.asymmetric(insertion: .offset(y: 14).combined(with: .opacity), removal: .opacity))
        case .fail: failCard.transition(.scale(scale: 0.96).combined(with: .opacity))
        case .done: doneCard.transition(.scale(scale: 0.94).combined(with: .opacity))
        case .play: EmptyView()
        }
    }

    private var menuCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "gamecontroller.fill").font(.system(size: 22, weight: .bold))
                .frame(width: 50, height: 50)
                .background(Circle().fill(store.glowA.opacity(0.3)))
            Text(L("Lyrics Game")).font(.system(size: 24, weight: .heavy))
            Text(m.beat
                 ? L("Du spielst die Drums: Kick links, Snare rechts. Beim Drop drückst du mit beiden Daumen.")
                 : m.keys
                 ? L("Drück die Taste genau, wenn das Wort die Linie erreicht. Streaks bringen mehr Punkte und einen Schild.")
                 : L("Tippe jedes Wort genau dann, wenn es gesungen wird. Beim dritten Fehler stoppt der Song."))
                .font(.system(size: 14)).foregroundStyle(DS.C.text2).multilineTextAlignment(.center)
            if m.keys {
                NoteLegend(glow: store.glowA, kinds: m.beat ? NoteKind.beat : NoteKind.keys)
            } else {
                Label(L("Modus: Klassisch"), systemImage: "hand.tap")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.C.text3)
            }
            DiffPicker(value: m.diff) { d in Haptics.select(); withAnimation(DS.A.spring) { m.setDiff(d) } }
            Text(m.diff.sub).font(.system(size: 12.5, weight: .medium)).foregroundStyle(DS.C.text3)
            if let r = m.rank {
                HStack(spacing: 6) {
                    Text(L("Song-Schwierigkeit")).foregroundStyle(DS.C.text2)
                    Text(r.rank.rawValue).fontWeight(.heavy).foregroundStyle(rankColor(r.rank))
                }
                .font(.system(size: 13, weight: .semibold))
            }
            Group {
                if let b = m.best {
                    Text(L("Bester Versuch") + " ") + Text("\(Int(b.p * 100)) %").bold() + Text(b.p >= 1 ? " · " + pct(b.a) : "") + Text(b.s.map { " · \($0)" } ?? "")
                } else {
                    Text(L("Noch kein Versuch")).foregroundStyle(DS.C.text3)
                }
            }
            .font(.system(size: 13))
            if m.wantsBeat && (m.beatState == .none || m.beatState == .stream) {
                Text(m.beatState == .none ? L("Kein klarer Takt gefunden – du spielst den normalen Tasten-Modus.")
                     : L("Den Takt gibt es nur bei gespeicherten Songs – du spielst den normalen Tasten-Modus."))
                    .font(.system(size: 13)).foregroundStyle(DS.C.text2).multilineTextAlignment(.center)
            }
            if m.beatState == .loading {
                HStack(spacing: 8) { ProgressView(); Text(L("Takt wird erkannt")).font(.system(size: 14, weight: .semibold)) }
                    .frame(height: 48)
            } else if m.noLyrics {
                Text(L("Für diesen Song gibt es keine synchronen Lyrics.")).font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
            } else if m.badSync && !m.beat {
                Text(L("Keine passenden synchronen Lyrics gefunden – sie passen nicht zur Songlänge."))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange).multilineTextAlignment(.center)
            } else {
                Button { Haptics.tap(); m.start() } label: {
                    Label(L("Start"), systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(store.onAccent)
                        .frame(maxWidth: .infinity).frame(height: 48)
                        .glassButton(Capsule(), tint: store.accentColor.opacity(0.85)) { Capsule().fill(store.accentColor) }
                }
                .buttonStyle(PressScale())
                .disabled(m.targets.isEmpty)
            }
            if !store.isLocal {
                Text(L("Tape-Stop und Hall gibt es bei gespeicherten Songs."))
                    .font(.system(size: 11.5)).foregroundStyle(DS.C.text3).multilineTextAlignment(.center)
            }
        }
        .padding(22)
        .frame(maxWidth: 360)
        .glass(DS.R.xl, strong: true)
        .padding(.horizontal, 20)
    }

    private func rankColor(_ r: SongRank) -> Color {
        switch r {
        case .easy: return Color(rgb: [120, 230, 160])
        case .normal: return Color(rgb: [140, 190, 255])
        case .hard: return Color(rgb: [255, 170, 90])
        case .insane: return Color(rgb: [255, 90, 120])
        }
    }

    private var failCard: some View {
        VStack(spacing: 12) {
            Text(L(taunt(m.reached))).font(.system(size: 15, weight: .bold)).foregroundStyle(DS.C.text2)
            Text("\(Int(m.reached * 100)) %").font(.system(size: 54, weight: .black).monospacedDigit())
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Color(rgb: [255, 90, 110])).frame(width: max(4, g.size.width * m.reached))
                }
            }
            .frame(height: 5)
            if m.record {
                Text(L("Neuer Rekord")).font(.system(size: 13, weight: .heavy)).foregroundStyle(store.accentInk)
            } else if let b = m.best {
                Text(L("Bester Versuch") + " \(Int(b.p * 100)) %").font(.system(size: 13)).foregroundStyle(DS.C.text3)
            }
            HStack(spacing: 14) {
                Text(L("Genauigkeit") + " " + pct(m.stats.acc))
                Text((m.keys ? L("Beste Streak") : L("Beste Combo")) + " \(m.stats.best)×")
            }
            .font(.system(size: 13)).foregroundStyle(DS.C.text2)
            points
            cardButtons
        }
        .padding(22)
        .frame(maxWidth: 340)
        .glass(DS.R.xl, strong: true)
        .padding(.horizontal, 24)
    }

    private var doneCard: some View {
        VStack(spacing: 10) {
            Text(L("Geschafft")).font(.system(size: 12, weight: .heavy)).tracking(2).textCase(.uppercase).foregroundStyle(DS.C.text2)
            Text(grade(m.stats.acc))
                .font(.system(size: 76, weight: .black))
                .foregroundStyle(LinearGradient(colors: [.white, store.glowA], startPoint: .top, endPoint: .bottom))
                .shadow(color: store.glowA.opacity(0.7), radius: 20)
                .background { DoneSparks(color: store.glowA) } // centred on the grade, stays inside the card
            Text(pct(m.stats.acc)).font(.system(size: 28, weight: .heavy).monospacedDigit())
            if m.record { Text(L("Neuer Rekord")).font(.system(size: 13, weight: .heavy)).foregroundStyle(store.accentInk) }
            HStack(spacing: 14) {
                Text((m.keys ? L("Beste Streak") : L("Beste Combo")) + " \(m.stats.best)×")
                Text("\(m.stats.cleared) " + L("Wörter"))
            }
            .font(.system(size: 13)).foregroundStyle(DS.C.text2)
            points
            cardButtons
        }
        .padding(22)
        .frame(maxWidth: 340)
        .glass(DS.R.xl, strong: true)
        .padding(.horizontal, 24)
    }

    @ViewBuilder private var points: some View {
        if m.keys {
            Text(L("{n} Punkte", ["n": m.stats.score])).font(.system(size: 17, weight: .heavy).monospacedDigit())
        }
    }

    private var cardButtons: some View {
        HStack(spacing: 10) {
            Button { Haptics.tap(); m.start() } label: {
                Label(L("Nochmal"), systemImage: "arrow.counterclockwise")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(store.onAccent)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .glassButton(Capsule(), tint: store.accentColor.opacity(0.85)) { Capsule().fill(store.accentColor) }
            }
            Button { Haptics.touch(); m.menu() } label: {
                Text(L("Menü")).font(.system(size: 15, weight: .semibold)).foregroundStyle(DS.C.text)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .glassButton(Capsule()) { Capsule().fill(Color.white.opacity(0.1)) }
            }
        }
        .buttonStyle(PressScale())
        .padding(.top, 4)
    }

    private var closeButton: some View {
        VStack {
            HStack {
                Button { Haptics.touch(); dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                        .frame(width: 38, height: 38)
                        .glassButton(Circle()) { Circle().fill(Color.white.opacity(0.1)) }
                }
                .buttonStyle(PlainPress())
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityLabel(L("Game beenden"))
                if m.phase == .play {
                    Button { Haptics.touch(); m.togglePause() } label: {
                        Image(systemName: m.halted ? "play.fill" : "pause.fill").font(.system(size: 15, weight: .bold))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 38, height: 38)
                            .glassButton(Circle()) { Circle().fill(Color.white.opacity(0.1)) }
                            .padding(3).contentShape(Circle()).padding(-3)
                    }
                    .buttonStyle(PlainPress())
                    .foregroundStyle(.white.opacity(0.8))
                    .accessibilityLabel(m.halted ? L("Weiterspielen") : L("Pause"))
                }
                Spacer()
                if m.phase == .play { streak }
            }
            .frame(height: 54)
            .overlay {
                // accuracy in the middle of the same row: one clean bar instead of two
                if m.phase == .play {
                    VStack(spacing: 0) {
                        Text(L("Genauigkeit")).font(.system(size: 9, weight: .bold)).tracking(1.2).textCase(.uppercase).foregroundStyle(DS.C.text3)
                        Text(pct(m.stats.acc)).font(.system(size: 17, weight: .heavy).monospacedDigit())
                            .contentTransition(.numericText())
                            .animation(.easeOut(duration: 0.2), value: m.stats.judged)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 5)
                    .gameGlass(Capsule(), tint: store.glowA)
                    .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            Spacer()
        }
    }

    private var streak: some View {
        HStack(spacing: 8) {
            if m.keys {
                if m.stats.shield {
                    Image(systemName: "shield.fill").font(.system(size: 15)).foregroundStyle(store.accentInk)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                        .accessibilityLabel(L("Schild"))
                }
                VStack(spacing: 12) {
                    StreakRing(combo: m.stats.combo, ink: store.accentInk)
                    FeverMeter(value: m.fever, on: m.feverOn)
                }
            } else if m.stats.combo > 1 {
                Text("\(m.stats.combo)×")
                    .font(.system(size: m.stats.combo % 10 == 0 ? 24 : 20, weight: .black).monospacedDigit())
                    .foregroundStyle(m.stats.combo % 10 == 0 ? store.accentInk : DS.C.text)
                    .id(m.stats.combo)
                    .transition(.scale(scale: 1.5).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: m.stats.combo)
        .allowsHitTesting(false)
    }
}

/** one word to tap: floats a little, a ring closes in and the line under it runs out with the time left */
private struct GameWord: View {
    let word: LiveWord
    let k: Double
    let ink: Color
    let glow: Color
    @State private var shown = false

    var body: some View {
        let t = word.target
        let short = t.text.count <= 3
        let hit = word.hit
        let sz = boxSize(t.text)
        ZStack {
            // a soft glow in the cover colour behind the word – it swells as the moment to tap comes closer
            if hit == nil {
                Circle()
                    .fill(RadialGradient(colors: [glow.opacity((t.first ? 0.5 : 0.38) * (0.35 + 0.65 * (1 - k))), glow.opacity(0)],
                                         center: .center, startRadius: 0, endRadius: sz.width * 0.55))
                    .frame(width: sz.width * 1.1, height: sz.width * 1.1)
                    .scaleEffect(x: 1, y: min(1, sz.height * 1.5 / max(1, sz.width)))
                    .scaleEffect(0.85 + 0.25 * (1 - k))
                    .allowsHitTesting(false)
                // the closing ring: a thin line of light that shrinks onto the word
                Capsule()
                    .strokeBorder(glow.opacity(0.2 + 0.55 * (1 - k)), lineWidth: 1.2)
                    .frame(width: sz.width * 0.86, height: sz.height * 0.78)
                    .scaleEffect(1 + 0.55 * k)
                    .opacity(0.2 + 0.8 * (1 - k * 0.6))
            }
            VStack(spacing: 4) {
                Text(t.text)
                    .font(.system(size: short ? GAME_FONT * 1.15 : GAME_FONT, weight: .heavy))
                    .foregroundStyle(hit == .miss ? Color(rgb: [255, 100, 110]) : .white)
                    .shadow(color: glow.opacity(t.first ? 0.9 : 0.7), radius: 8)
                    .lineLimit(1)
                    .fixedSize()
                // the time left to tap
                Capsule().fill(hit == nil ? (k < 0.3 ? Color(rgb: [255, 120, 120]) : glow) : .clear)
                    .frame(width: max(2, (sz.width * 0.6) * k), height: 2.5)
                    .frame(width: sz.width * 0.6)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(width: sz.width * 0.9, height: sz.height * 0.82)
        }
        .frame(width: sz.width, height: sz.height)
        .contentShape(Rectangle())
        .scaleEffect(hit == nil ? (shown ? 1 : 0.6) : hit == .miss ? 0.9 : 1.25)
        .opacity(hit == nil ? (shown ? 1 : 0) : 0)
        .offset(x: hit == .miss ? 6 : 0)
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: shown)
        .animation(hit == .miss ? .easeIn(duration: 0.45) : .easeOut(duration: 0.35), value: hit)
        .onAppear { shown = true }
    }
}

// MARK: - keys mode views

/** where the lanes and keys sit in the game field */
struct KeyGeo {
    let W: CGFloat, H: CGFloat
    static let gap: CGFloat = 8
    static let keyH: CGFloat = 84
    /** room under the keys for the progress bar */
    static let bottom: CGFloat = 62
    var laneW: CGFloat { max(10, (W - KeyGeo.gap * CGFloat(GAME_LANES - 1)) / CGFloat(GAME_LANES)) }
    func x(_ lane: Int) -> CGFloat { CGFloat(lane) * (laneW + KeyGeo.gap) + laneW / 2 }
    /** a word for two keys lies over both lanes */
    func x(_ t: GameTarget) -> CGFloat { t.lane2 < 0 ? x(t.lane) : (x(t.lane) + x(t.lane2)) / 2 }
    func width(_ t: GameTarget) -> CGFloat { t.lane2 < 0 ? laneW : laneW + CGFloat(t.lane2 - t.lane) * (laneW + KeyGeo.gap) }
    var keyTop: CGFloat { H - KeyGeo.bottom - KeyGeo.keyH }
    /** the line on the keys the words have to be hit on */
    var hitY: CGFloat { keyTop + 22 }
    /** the words appear under the sung line */
    var topY: CGFloat { 150 }
}

/** the line being sung right now, big at the top (cinema style), in a glass card; the next one faint under it */
private struct SungLine: View {
    let lines: [LyricLine]
    let pos: () -> Double
    let glow: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            let p = pos()
            let i = lines.lastIndex { $0.t <= p } ?? -1
            let words = i >= 0 ? wordTimes(lines[i], next: i + 1 < lines.count ? lines[i + 1].t : nil) : []
            VStack {
                ZStack {
                    if !words.isEmpty {
                        words.enumerated().reduce(Text("")) { acc, item in
                            let (k, w) = item
                            let v = max(0, min(1, (p - w.s) / max(0.08, w.e - w.s)))
                            let word = Text(w.text).foregroundColor(Color.white.opacity(0.3 + 0.7 * v))
                            return k == 0 ? word : acc + Text(" ") + word
                        }
                        .font(.system(size: 24, weight: .heavy))
                        .shadow(color: glow.opacity(0.6), radius: 16)
                        .multilineTextAlignment(.center)
                        .lineLimit(2).minimumScaleFactor(0.7)
                        .id(i)
                        .transition(.asymmetric(insertion: .offset(y: 12).combined(with: .opacity), removal: .opacity))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.vertical, 6)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: i)
                .padding(.top, 10)
                .padding(.horizontal, 6)
                Spacer()
            }
        }
        .allowsHitTesting(false)
    }
}

/** hitmarker (four strokes like a crosshair) with a soft glow – or a red "Miss" */
private struct HitPop: View {
    let hit: GameHit
    let color: Color
    var word: String? = nil
    @State private var e = 0.0

    var body: some View {
        ZStack {
            if hit == .saved {
                Image(systemName: "shield.fill").font(.system(size: 30)).foregroundStyle(.white)
                    .scaleEffect(1 + 0.6 * e)
                    .opacity(1 - e)
            } else if hit == .miss {
                Text(L("Miss")).font(.system(size: 18, weight: .black)).foregroundStyle(Color(rgb: [255, 100, 110]))
                    .offset(y: -18 - 16 * e)
                    .opacity(1 - e)
            } else {
                Circle().fill(RadialGradient(colors: [color.opacity(0.55 * (1 - e)), .clear], center: .center, startRadius: 0, endRadius: 46))
                    .frame(width: 92, height: 92)
                    .scaleEffect(0.6 + 0.6 * e)
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let g = 5 + 6 * e, l = hit == .perfect ? 9.0 : 7.0
                    for a in [45.0, 135, 225, 315] {
                        let r = a * .pi / 180
                        var p = Path()
                        p.move(to: CGPoint(x: c.x + cos(r) * g, y: c.y + sin(r) * g))
                        p.addLine(to: CGPoint(x: c.x + cos(r) * (g + l), y: c.y + sin(r) * (g + l)))
                        ctx.stroke(p, with: .color(.white.opacity(1 - e)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    }
                }
                .frame(width: 60, height: 60)
                if hit == .perfect {
                    // sparks fly out of a perfect hit
                    Canvas { ctx, size in
                        let c = CGPoint(x: size.width / 2, y: size.height / 2)
                        for i in 0..<10 {
                            let r = Double(i) * .pi / 5 + 0.3
                            let d0 = 12 + 40 * e, d1 = d0 + 8 * (1 - e) + 2
                            var p = Path()
                            p.move(to: CGPoint(x: c.x + cos(r) * d0, y: c.y + sin(r) * d0))
                            p.addLine(to: CGPoint(x: c.x + cos(r) * d1, y: c.y + sin(r) * d1))
                            ctx.stroke(p, with: .color((i % 2 == 0 ? color : .white).opacity(1 - e)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        }
                    }
                    .frame(width: 120, height: 120)
                }
                if let word {
                    Text(word)
                        .font(.system(size: 16, weight: .black))
                        .italic()
                        .foregroundStyle(.white)
                        .shadow(color: color.opacity(0.9), radius: 6)
                        .fixedSize()
                        .scaleEffect(1.3 - 0.3 * min(1, e * 3))
                        .offset(y: -34 - 18 * e)
                        .opacity(e < 0.6 ? 1 : (1 - e) / 0.4)
                }
            }
        }
        .onAppear { withAnimation(.easeOut(duration: hit == .miss ? 0.9 : word != nil ? 0.8 : 0.5)) { e = 1 } }
    }
}

/** shakes its content sideways once per step of `n` */
private struct Shake: GeometryEffect {
    var n: CGFloat
    var animatableData: CGFloat {
        get { n }
        set { n = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let f = n - n.rounded(.down)
        return ProjectionTransform(CGAffineTransform(translationX: sin(f * .pi * 6) * 9 * (1 - f), y: 0))
    }
}

/** the Chad fever meter under the streak ring: fills with good hits, burns in rainbow colours while it is on */
private struct FeverMeter: View {
    let value: Double
    let on: Bool
    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(on ? AnyShapeStyle(LinearGradient(colors: [.red, .orange, .yellow, .green, .cyan, .purple], startPoint: .leading, endPoint: .trailing))
                             : AnyShapeStyle(LinearGradient(colors: [Color(rgb: [255, 150, 60]), Color(rgb: [255, 206, 92])], startPoint: .leading, endPoint: .trailing)))
                    .frame(width: max(0, 46 * value))
            }
            .frame(width: 46, height: 5)
            Image(systemName: "flame.fill")
                .font(.system(size: on ? 14 : 10, weight: .bold))
                .foregroundStyle(on ? Color(rgb: [255, 206, 92]) : Color.white.opacity(0.35 + 0.65 * value))
                .overlay(alignment: .trailing) {
                    if on { Text("×2").font(.system(size: 11, weight: .black)).foregroundStyle(.white).fixedSize().offset(x: 20) }
                }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: on)
        .accessibilityLabel(L("Chad-Fieber"))
    }
}

/** Chad fever is on: the screen edges glow in shifting rainbow colours, a banner announces it */
private struct FeverGlow: View {
    @State private var spin = false
    @State private var banner = true
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 44, style: .continuous)
                .strokeBorder(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red], center: .center), lineWidth: 7)
                .blur(radius: 6)
                .opacity(0.85)
                .hueRotation(.degrees(spin ? 360 : 0))
                .ignoresSafeArea()
            if banner {
                VStack(spacing: 2) {
                    Text(L("CHAD-FIEBER")).font(.system(size: 30, weight: .black)).italic()
                    Text(L("Doppelte Punkte")).font(.system(size: 14, weight: .heavy))
                }
                .foregroundStyle(.white)
                .shadow(color: .orange, radius: 12)
                .transition(.scale(scale: 1.6).combined(with: .opacity))
            }
        }
        .onAppear {
            withAnimation(.linear(duration: 2).repeatForever(autoreverses: false)) { spin = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                withAnimation(.easeOut(duration: 0.35)) { banner = false }
            }
        }
    }
}

/** a miss: a short red flash at the edges */
private struct HurtFlash: View {
    @State private var o = 1.0
    var body: some View {
        RadialGradient(colors: [.clear, Color(rgb: [255, 40, 60], opacity: 0.38)], center: .center, startRadius: 160, endRadius: 560)
            .ignoresSafeArea()
            .opacity(o)
            .onAppear { withAnimation(.easeOut(duration: 0.6)) { o = 0 } }
    }
}

/** run won: sparks fly out behind the card */
private struct DoneSparks: View {
    let color: Color
    @State private var t0 = Date()
    var body: some View {
        // a Canvas does not animate with withAnimation – the burst runs on its own clock and then stops drawing
        TimelineView(.animation(minimumInterval: FrameRate.shared.bg)) { tl in
        let lin = min(1, tl.date.timeIntervalSince(t0) / 0.9)
        let e = 1 - pow(1 - lin, 3)
        Canvas { ctx, size in
            guard e < 1 else { return }
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            for k in 0..<16 {
                let a = (Double(k) + 0.5) * 22.5 * .pi / 180
                // rays leave the letter and fade out before they reach the title or the card edge
                let d0 = 50 + 22 * e, d1 = 58 + 46 * e
                var p = Path()
                p.move(to: CGPoint(x: c.x + cos(a) * d0, y: c.y + sin(a) * d0 * 0.55)) // flat: clear of the title and the %
                p.addLine(to: CGPoint(x: c.x + cos(a) * d1, y: c.y + sin(a) * d1 * 0.55))
                ctx.stroke(p, with: .color((k % 2 == 0 ? Color.white : color).opacity(0.8 * (1 - e))), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        }
        .frame(width: 230, height: 230)
        .allowsHitTesting(false)
        .onAppear { t0 = Date() }
    }
}

/** Easy / Normal / Nightcore / Extreme */
private struct DiffPicker: View {
    let value: GameDiff
    let pick: (GameDiff) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 3) {
            ForEach(GameDiff.allCases) { d in
                let on = d == value
                Button { pick(d) } label: {
                    Text(d.label)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(on ? DS.C.text : DS.C.text2)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background {
                            if on {
                                Capsule().fill(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                                    .matchedGeometryEffect(id: "diff", in: ns)
                            }
                        }
                }
                .buttonStyle(PlainPress())
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }
}

/** the game's backdrop: the cover, dark, the drifting lights; the flow state darkens everything but the words.
    Equatable, so the 60 updates a second of the game don't rebuild it. */
private struct GameBackdrop: View, Equatable {
    let id: String?
    let colorful: Bool
    let a: [Double]
    let b: [Double]
    let flowOn: Bool
    let expert: Bool
    let calm: Bool

    var body: some View {
        let ga = Color(rgb: a), gb = Color(rgb: b)
        ZStack {
            Color.black
            if let id {
                BlurredCover(id: id, amount: 0.22, saturation: colorful ? 1.5 : 0)
                    .scaleEffect(1.4)
                    .opacity(flowOn ? (expert ? 0.08 : 0.16) : 0.32)
            }
            RadialGradient(colors: [Color.black.opacity(0.2), Color.black.opacity(0.85)], center: .center, startRadius: 40, endRadius: 520)
            // slowly drifting colour lights behind the glass
            LiquidBlobs(a: ga, b: gb)
                .opacity(expert ? 0.35 : 0.6)
            // flow: a slow glow in the design / cover colour breathes at the edges
            RadialGradient(colors: [.clear, ga.opacity(flowOn ? (expert ? 0.22 : 0.3) : calm ? 0.12 : 0)],
                           center: .center, startRadius: 180, endRadius: 620)
            Color.black.opacity(expert ? 0.35 : 0)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.2), value: flowOn)
        .animation(.easeInOut(duration: 1.2), value: expert)
        .allowsHitTesting(false)
    }
}
