import SwiftUI

// Beat mode of the lyrics game (test): the keys are the drums. Kicks fall on the left, snares on the right, the words
// ride on them. Before a drop a key is held, on the drop one tile over all four lanes wants both thumbs.

extension GameDiff {
    /** beat mode: hits per second and the shortest distance of two hits (real s) */
    var drums: (rate: Double, gap: Double) {
        switch self {
        case .easy: return (1.6, 0.34)
        case .normal: return (2.5, 0.21)
        case .nightcore: return (3.1, 0.17)
        case .extreme: return (3.7, 0.14)
        }
    }
}

func placeBeat(_ map: BeatMap, lines: [LyricLine], songRate: Double, diff: GameDiff, seed: String) -> [GameTarget] {
    var rnd = SeededRandom(seed + ":beat")
    let ts = map.steps, n = ts.count
    guard n > 32 else { return [] }
    let gap = diff.drums.gap * songRate
    let firstT = 3 * songRate

    // the same spot in the bars around counts too: a steady pattern instead of single missing hits
    let bar = map.div * 4
    func groove(_ f: [Double]) -> [Double] {
        (0..<n).map { i in
            let around = [i - 2 * bar, i - bar, i + bar, i + 2 * bar].filter { $0 >= 0 && $0 < n }
            let m = around.reduce(0.0) { $0 + f[$1] } / Double(max(1, around.count))
            return 0.55 * f[i] + 0.45 * m
        }
    }
    let kick = groove(map.kick), snare = groove(map.snare)
    let score: [Double] = (0..<n).map { i in
        let p = i % map.div
        let onBeat = p == 0 ? 0.22 : p * 2 == map.div ? 0.1 : 0
        return max(kick[i], 0.85 * snare[i]) + onBeat
    }

    // the strongest hits first, until the song is as busy as the difficulty wants it
    let order = (0..<n).sorted { score[$0] == score[$1] ? $0 < $1 : score[$0] > score[$1] }
    let want = Int(diff.drums.rate * (ts[n - 1] - ts[0]) / songRate * 1.1)
    let floor = max(0.4, score[order[min(n - 1, want)]])
    var used = [Bool](repeating: false, count: n)
    func free(_ i: Int, _ g: Double) -> Bool {
        var j = i
        while j >= 0 && ts[i] - ts[j] < g { if used[j] { return false }; j -= 1 }
        j = i
        while j < n && ts[j] - ts[i] < g { if used[j] { return false }; j += 1 }
        return true
    }
    for i in order {
        if score[i] < floor { break }
        if ts[i] >= firstT && free(i, gap * 0.98) { used[i] = true }
    }

    func step(at t: Double) -> Int {
        var lo = 0, hi = n - 1
        while lo < hi { let m = (lo + hi) / 2; if ts[m] < t { lo = m + 1 } else { hi = m } }
        return lo > 0 && t - ts[lo - 1] < ts[lo] - t ? lo - 1 : lo
    }

    // parts without drums: the sung words, put on the beat
    var words: [(text: String, t: Double)] = []
    for (li, line) in lines.enumerated() where !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
        for w in lyricWordTimes(line, next: li + 1 < lines.count ? lines[li + 1].t : nil) { words.append((w.text, w.s)) }
    }
    let calm = max(gap, 0.45 * songRate)
    for w in words {
        let i = step(at: w.t)
        let b = i - i % max(1, map.div / 2)
        if ts[b] >= firstT && abs(ts[b] - w.t) < 0.5 && free(b, calm) { used[b] = true }
    }

    // drops: silence, a held key, then everything
    var dropAt = Set<Int>(), waits: [Int: Double] = [:], doubles = Set<Int>()
    for d in map.drops where d >= firstT + 1 {
        let i = step(at: d)
        let from = step(at: d - 2 * map.pulse)
        for j in 0..<n where ts[j] >= ts[from] - 0.01 && ts[j] < ts[i] + 0.4 * songRate { used[j] = false }
        used[i] = true
        dropAt.insert(i)
        let len = ts[i] - ts[from] - 0.45 * songRate
        if len >= 0.4 * songRate && ts[from] >= firstT {
            used[from] = true
            waits[from] = len
        }
        // the first bars after it: both thumbs on every second beat
        for k in 1...4 { doubles.insert(step(at: d + Double(k) * 2 * map.pulse)) }
    }

    let hits = (0..<n).filter { used[$0] }
    var out: [GameTarget] = []
    var side = -1, inRow = 0
    var lastLane = [1, 2]
    var lastT = -10.0
    var seen: [NoteKind: Int] = [:]
    var since = 0
    for (h, i) in hits.enumerated() {
        let t = ts[i]
        let after = h + 1 < hits.count ? (ts[hits[h + 1]] - t) / songRate : 2
        let before = (t - lastT) / songRate
        var g = GameTarget(i: h, text: "", t: t, n: 0, x: 0, y: 0, first: false)
        // kick = left thumb, snare = right thumb; long fast runs change hands
        var s = kick[i] >= 0.85 * snare[i] ? 0 : 1
        g.drum = s + 1
        if s == side && before < 0.32 { inRow += 1 } else { inRow = 0 }
        if inRow >= 2 { s = 1 - s; inRow = 0 }
        let other = s == 0 ? 1 - lastLane[0] : 5 - lastLane[1]
        g.lane = s == side && before < 0.5 ? other : rnd.next() < 0.3 ? other : lastLane[s]
        since += 1
        if dropAt.contains(i) {
            g.kind = .drop
            g.lane = 0
            g.lane2 = GAME_LANES - 1
            g.drum = 3
        } else if let len = waits[i] {
            g.kind = .hold
            g.hold = len
        } else if doubles.contains(i) && after >= 0.2 && before >= 0.2 {
            g.kind = .both
            g.lane = 1
            g.lane2 = 2
            g.drum = 3
        } else if since > 3 {
            let roll = rnd.next()
            if after >= 1.1 {
                g.kind = .hold
                g.hold = min(1.4, after - 0.45) * songRate
            } else if roll < 0.07 {
                g.kind = .gold
            } else if roll < 0.2 && after >= 0.32 && before >= 0.26 {
                g.kind = .swipe
                g.dir = g.lane < 2 ? 1 : -1
            }
        }
        if g.kind != .tap {
            since = 0
            seen[g.kind, default: 0] += 1
            g.hint = g.kind == .drop || seen[g.kind, default: 0] <= 2
        }
        if g.lane2 < 0 { lastLane[g.lane < 2 ? 0 : 1] = g.lane }
        side = g.lane2 < 0 ? (g.lane < 2 ? 0 : 1) : -1
        lastT = t
        out.append(g)
    }

    // every word on the hit it is sung with
    // (a word whose nearest hit is already full goes on the next free one, so fast lines don't lose words)
    var k = 0
    for w in words {
        while k + 1 < out.count && abs(out[k + 1].t - w.t) <= abs(out[k].t - w.t) { k += 1 }
        guard k < out.count else { continue }
        var j = k
        if !out[j].text.isEmpty && out[j].text.count + w.text.count >= 12,
           j + 1 < out.count, out[j + 1].text.isEmpty, out[j + 1].t - w.t < 0.6 * songRate { j += 1 }
        guard abs(out[j].t - w.t) < 0.5 * songRate, out[j].kind != .drop else { continue }
        if out[j].text.isEmpty { out[j].text = w.text } else if out[j].text.count + w.text.count < 12 { out[j].text += " " + w.text }
    }
    return out
}

/** the drop was hit: light from the keys and a ring that runs over the whole field */
struct DropFlash: View {
    let color: Color
    @State private var e = 0.0

    var body: some View {
        // the ring is wider than the screen: as an overlay it can't stretch the game's layout
        LinearGradient(colors: [color.opacity(0.1), color.opacity(0.75)], startPoint: .top, endPoint: .bottom)
            .opacity(1 - e)
            .overlay(alignment: .bottom) {
                Circle().strokeBorder(Color.white.opacity(0.8 * (1 - e)), lineWidth: 10 - 8 * e)
                    .frame(width: 900, height: 900)
                    .scaleEffect(0.1 + 0.9 * e)
                    .offset(y: 360)
            }
        .ignoresSafeArea()
        .onAppear { withAnimation(.easeOut(duration: 0.7)) { e = 1 } }
    }
}
