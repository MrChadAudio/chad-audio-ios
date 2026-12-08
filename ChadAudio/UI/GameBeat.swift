import SwiftUI

// Beat mode of the lyrics game: the drums fall for the left thumb (lanes 0/1), the sung words for the right one
// (lanes 2/3). Every drum tile sits on the real hit found in the song (kick / bass, snare, hi-hat); where nobody
// sings, the kick moves over to the right thumb. The lyrics come first: every word gets its tile, the drums only fill
// in around them. Before a drop a key is held, on the drop one tile over all four lanes wants both thumbs.
// There are only two thumbs: one thumb never has two tiles at once, and while it holds, its side stays empty.
// The backbeat snares (2 and 4) that stand free come as a double tile for both thumbs (the inner two keys) –
// that is where the song hits hardest. No lane gets more than two tiles in a row.

extension GameDiff {
    /** beat mode: hits per second and the shortest distance of two hits (real s) */
    var drums: (rate: Double, gap: Double) {
        switch self {
        case .easy: return (1.21, 0.45)
        case .normal: return (1.78, 0.32)
        case .nightcore: return (2.64, 0.23)
        case .extreme: return (3.85, 0.16)
        }
    }
    /** beat mode: which hi-hats come – 0 none, 2 on the eighths, 4 on the sixteenths */
    var hats: Int {
        switch self {
        case .easy, .normal: return 0
        case .nightcore: return 2
        case .extreme: return 4
        }
    }
}

private struct BeatItem {
    var t: Double
    /** 0 left thumb (drums), 1 right thumb (words), -1 both (drop), 2 both thumbs on the backbeat snare */
    var side: Int
    /** 1 kick, 2 snare, 3 drop / wait, 4 hi-hat, 8 sung word */
    var drum: Int
    var text = ""
    var kind: NoteKind = .tap
    var hold = 0.0
}

func placeBeat(_ map: BeatMap, lines: [LyricLine], songRate: Double, diff: GameDiff, seed: String) -> [GameTarget] {
    var rnd = SeededRandom(seed + ":beat")
    let ts = map.steps, n = ts.count
    guard n > 32 else { return [] }
    let gap = diff.drums.gap * songRate
    let firstT = 3 * songRate
    let div = max(1, map.div)
    let DRUM = 0, VOC = 1

    func step(at t: Double) -> Int {
        var lo = 0, hi = n - 1
        while lo < hi { let m = (lo + hi) / 2; if ts[m] < t { lo = m + 1 } else { hi = m } }
        return lo > 0 && t - ts[lo - 1] < ts[lo] - t ? lo - 1 : lo
    }

    // 1. the words – each one gets a tile, on the song's grid (the word times inside a line are only estimated, on
    //    the grid they fall in rhythm); words too close are joined,
    //    a word that doesn't fit any more comes a little later, but none is lost
    var voc: [BeatItem] = []
    let wGap = max(gap, 0.3 * songRate)
    for (li, line) in lines.enumerated() where !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
        for w in lyricWordTimes(line, next: li + 1 < lines.count ? lines[li + 1].t : nil) {
            var t = w.s
            let i = step(at: t)
            if abs(ts[i] - t) < 0.2 * songRate { t = ts[i] }
            if let last = voc.last, t - last.t < wGap {
                if last.text.count + w.text.count < 14 {
                    voc[voc.count - 1].text += " " + w.text
                    continue
                }
                t = last.t + 0.75 * wGap
            }
            guard t >= 1.2 * songRate else { continue }
            voc.append(BeatItem(t: t, side: VOC, drum: 8, text: w.text))
        }
    }
    let vt = voc.map(\.t)
    /** song s to the nearest sung word */
    func toVoc(_ t: Double) -> Double {
        guard !vt.isEmpty else { return .infinity }
        var lo = 0, hi = vt.count - 1
        while lo < hi { let m = (lo + hi) / 2; if vt[m] < t { lo = m + 1 } else { hi = m } }
        var d = abs(vt[lo] - t)
        if lo > 0 { d = min(d, abs(vt[lo - 1] - t)) }
        return d
    }
    let sungNear = 0.9 * songRate
    func sung(_ t: Double) -> Bool { toVoc(t) < sungNear }

    // 2. the drums the song really has: a kick where the low end peaks, else a snare, else a hi-hat (only where the
    //    difficulty plays them) – each one at the exact moment it hits
    //    The kind and the order come from the same spot of the bars around (± 2 bars): the same place in the
    //    pattern is always the same key and comes every time – it plays like the song's drum pattern, not like
    //    single guesses. Kicks on 1 and 3, snares on 2 and 4 (the backbeat of nearly all pop) give a small nudge.
    var cand: [(t: Double, drum: Int, score: Double)] = []
    let hatEvery = diff.hats == 0 ? 0 : max(1, div / diff.hats)
    func peak(_ f: [Double], _ i: Int) -> Bool {
        (i == 0 || f[i] >= 0.9 * f[i - 1]) && (i == n - 1 || f[i] >= 0.9 * f[i + 1])
    }
    let bar = 4 * div
    func groove(_ f: [Double]) -> [Double] {
        (0..<n).map { i in
            var sum = 0.0, c = 0
            for j in [i - 2 * bar, i - bar, i + bar, i + 2 * bar] where j >= 0 && j < n { sum += f[j]; c += 1 }
            return c > 0 ? 0.4 * f[i] + 0.6 * sum / Double(c) : f[i]
        }
    }
    let gK = groove(map.kick), gS = groove(map.snare), gH = groove(map.hat)
    // which beat starts the bar: the one that puts the kicks on 1 / 3 and the snares on 2 / 4
    var bestO = 0, bestV = -Double.infinity
    for o in 0..<4 {
        var v = 0.0
        for b in stride(from: 0, to: n, by: div) {
            let d = map.kick[b] - map.snare[b]
            v += ((b / div - o) % 4 + 4) % 4 % 2 == 0 ? d : -d
        }
        if v > bestV { bestV = v; bestO = o }
    }
    for i in 0..<n {
        let k = map.kick[i], s = map.snare[i], h = map.hat[i]
        let p = i % div
        // the beat itself first: quarters clearly before eighths, anything off the eighths only as a filler
        let onEighth = p == 0 || p * 2 == div
        let onBeat = p == 0 ? 0.4 : onEighth ? 0.12 : (diff == .extreme ? -0.05 : -0.18)
        if max(k, s) >= 0.42 && (peak(map.kick, i) || peak(map.snare, i)) {
            var kk = gK[i], ss = gS[i]
            if p == 0 {
                if ((i / div - bestO) % 4 + 4) % 4 % 2 == 0 { kk += 0.35 } else { ss += 0.35 }
            }
            if kk >= 0.8 * ss {
                cand.append((map.kickT[i], 1, gK[i] + onBeat))
            } else {
                cand.append((map.snareT[i], 2, gS[i] + 0.6 * onBeat))
            }
        } else if hatEvery > 0 && p % hatEvery == 0 && h >= 0.5 && gH[i] >= 0.45 && s < 0.3 && peak(map.hat, i) {
            cand.append((map.hatT[i], 4, 0.55 * gH[i]))
        }
    }

    // 3. the strongest first, until the part is as busy as it may be: while somebody sings only a few kicks and
    //    snares (the words have the say), in between the full drums
    var sungDur = 0.0
    for i in 1..<n where sung(ts[i]) { sungDur += ts[i] - ts[i - 1] }
    let freeDur = max(0, ts[n - 1] - ts[0] - sungDur)
    var leftSung = Int(diff.drums.rate * 0.3 * sungDur / songRate)
    var leftFree = Int(diff.drums.rate * (diff.hats > 0 ? 1.2 : 1) * freeDur / songRate)
    var sideT: [[Double]] = [[], vt]
    func clear(_ side: Int, _ t: Double, _ g: Double) -> Bool { !sideT[side].contains { abs($0 - t) < g } }
    // two thumbs together: a tile of the other thumb comes either at the very same moment (both at once) or
    // clearly before / after it – never a hair apart, that can't be played
    let cross = max(gap * 1.1, 0.22 * songRate)
    let same = 0.05 * songRate
    // and never much more than the difficulty's rate – in any 2 s and in any 4 s, words included
    let perWin = max(2, Int((diff.drums.rate * 2.4).rounded()))
    let perWin4 = max(4, Int((diff.drums.rate * 4.3).rounded()))
    func together(_ side: Int, _ t: Double) -> Double?? {
        var snap: Double? = nil
        for u in sideT[1 - side] {
            let d = abs(u - t)
            if d < same { snap = u } else if d < cross { return nil }
        }
        return .some(snap)
    }
    func busy(_ t: Double) -> Bool {
        var at: [Double] = []
        for u in sideT[0] + sideT[1] where abs(u - t) < 2 * songRate && !at.contains(where: { abs($0 - u) < same }) { at.append(u) }
        return at.count >= perWin4 || at.filter({ abs($0 - t) < songRate }).count >= perWin
    }
    var drums: [BeatItem] = []
    for c in cand.sorted(by: { $0.score == $1.score ? $0.t < $1.t : $0.score > $1.score }) {
        guard c.t >= firstT else { continue }
        let isSung = sung(c.t)
        if isSung {
            if leftSung <= 0 || c.drum == 4 { continue }
        } else if leftFree <= 0 { continue }
        let side = isSung || c.drum != 1 ? DRUM : VOC
        let g = c.drum == 4 ? max(0.12, 0.8 * diff.drums.gap) * songRate : gap * (isSung ? 2 : 1)
        // the words' thumb: no kick right under a word there either
        guard clear(side, c.t, g * 0.98), side == DRUM || toVoc(c.t) >= wGap else { continue }
        guard let snap = together(side, c.t) else { continue }
        // a hit at the same moment as one of the other thumb lands exactly with it (a chord, not a flam)
        let t = snap ?? c.t
        if snap == nil && busy(t) { continue }
        sideT[side].append(t)
        drums.append(BeatItem(t: t, side: side, drum: c.drum))
        if isSung { leftSung -= 1 } else { leftFree -= 1 }
    }

    // 3b. the backbeat: a strong snare on 2 or 4 where both thumbs are free becomes a double tile (both thumbs at
    //     once) – it plays like hitting the snare. Not closer than about a bar's half to the last one.
    let BOTH = 2
    var lastDouble = -10.0
    let dGap = max(0.85 * songRate, 2 * map.pulse * 0.95)
    let crossD = max(cross, 0.3 * songRate)
    drums.sort { $0.t < $1.t }
    for i in drums.indices where drums[i].drum == 2 && drums[i].side == DRUM {
        let t = drums[i].t
        let k = step(at: t)
        guard abs(ts[k] - t) < 0.06 * songRate, k % div == 0 else { continue }
        let beatNo = ((k / div - bestO) % 4 + 4) % 4
        guard beatNo == 1 || beatNo == 3, gS[k] >= 0.5, t - lastDouble >= dGap else { continue }
        // the words' thumb must be free around it (no word, no kick of the right thumb)
        guard toVoc(t) >= crossD, !drums.contains(where: { $0.side == VOC && abs($0.t - t) < crossD }) else { continue }
        // and the drum thumb right around it as well
        guard !drums.contains(where: { $0.side == DRUM && $0.t != t && abs($0.t - t) < crossD * 0.8 }) else { continue }
        drums[i].side = BOTH
        drums[i].kind = .both
        lastDouble = t
    }

    // 4. drops – always, also when it is sung over: silence, a held key on the drum thumb, then everything.
    //    A word sung right on the drop goes onto the drop tile itself (both thumbs, the word on it); words
    //    before / after it stay – they are on the other thumb.
    var extra: [BeatItem] = []
    let dropFree = 0.3 * songRate
    for d in map.drops where d >= firstT + 1 {
        let from = d - 2 * map.pulse
        let to = d + 0.4 * songRate
        let dt = ts[step(at: d)]
        let onDrop = voc.filter { abs($0.t - dt) < dropFree }.map(\.text).joined(separator: " ")
        voc.removeAll { abs($0.t - dt) < dropFree }
        drums.removeAll { $0.t >= from - 0.01 && $0.t < to }
        // after it: a breath for the flash and both thumbs, then only a few drums for a while (no hi-hats)
        let calmEnd = d + max(3.5 * songRate, 4 * map.pulse)
        var lastKeep = -10.0
        drums.sort { $0.t < $1.t }
        drums = drums.filter { x in
            guard x.t >= to && x.t < calmEnd else { return true }
            if x.t < d + 0.9 * songRate || x.drum == 4 || x.t - lastKeep < 0.6 * songRate { return false }
            lastKeep = x.t
            return true
        }
        extra.append(BeatItem(t: dt, side: -1, drum: 3, text: onDrop, kind: .drop))
        let len = d - from - 0.45 * songRate
        if len >= 0.4 * songRate && from >= firstT {
            extra.append(BeatItem(t: from, side: DRUM, drum: 3, kind: .hold, hold: len))
        }
    }

    // two thumbs: while one holds, nothing else comes on its side; on a drop both are busy
    var merged = (voc + drums + extra).sorted { $0.t < $1.t }
    let free = 0.35 * songRate
    for b in extra {
        if b.kind == .hold {
            merged.removeAll { $0.side == b.side && $0.kind != .hold && $0.t > b.t - free && $0.t < b.t + b.hold + free }
        } else if b.kind == .drop {
            merged.removeAll { $0.side >= 0 && $0.kind != .hold && $0.t > b.t - 2 * free && $0.t < b.t + 0.9 * songRate
                && ($0.drum != 8 || abs($0.t - b.t) < dropFree) }
        }
    }

    // 5. lanes and what to do
    let all = merged
    // the next tile of the same thumb, for holds and swipes
    var nextSame = [Double](repeating: .infinity, count: all.count)
    var upcoming: [Double] = [.infinity, .infinity]
    for j in stride(from: all.count - 1, through: 0, by: -1) {
        let s = all[j].side
        let both = s < 0 || s == 2
        nextSame[j] = both ? min(upcoming[0], upcoming[1]) : upcoming[s]
        if both { upcoming = [all[j].t, all[j].t] } else { upcoming[s] = all[j].t }
    }
    var out: [GameTarget] = []
    var lastLane = [1, 2], lastT = [-10.0, -10.0], run = [0, 0]
    var seen: [NoteKind: Int] = [:]
    var since = 0
    for (j, b) in all.enumerated() {
        var g = GameTarget(i: j, text: b.text, t: b.t, n: 0, x: 0, y: 0, first: false)
        g.drum = b.drum
        g.kind = b.kind
        g.hold = b.hold
        if b.side < 0 {
            g.lane = 0
            g.lane2 = GAME_LANES - 1
            run = [0, 0]
        } else if b.side == 2 {
            // both thumbs at once on the snare: the inner key of each thumb
            g.lane = 1
            g.lane2 = 2
            g.kind = .both
            run = [0, 0]
            lastLane = [1, 2]
            lastT = [b.t, b.t]
        } else {
            let s = b.side
            let base = s * 2
            let before = (b.t - lastT[s]) / songRate
            let after = (nextSame[j] - b.t) / songRate
            let other = base + (1 - (lastLane[s] - base))
            if b.drum == 8 || s == VOC {
                // the words' thumb: it walks between its two keys – staying only now and then, never a third time
                g.lane = before < 0.5 || rnd.next() < 0.72 ? other : lastLane[s]
            } else {
                // the drums' thumb: kick on the inner key, snare and hi-hat on the outer, a fast one on the other
                let want = b.drum == 1 ? 1 : 0
                g.lane = before < 0.22 && want == lastLane[s] ? other : want
            }
            // never three in a row on the same key
            if g.lane == lastLane[s] && run[s] >= 2 { g.lane = other }
            run[s] = g.lane == lastLane[s] ? run[s] + 1 : 1
            since += 1
            if g.kind == .tap && since > 3 && b.drum != 4 {
                let roll = rnd.next()
                if b.drum == 8 && after >= 1.1 {
                    g.kind = .hold
                    g.hold = min(1.4, after - 0.45) * songRate
                } else if roll < 0.06 {
                    g.kind = .gold
                } else if b.drum == 8 && roll < 0.14 && after >= 0.32 && before >= 0.26 {
                    g.kind = .swipe
                    g.dir = g.lane == base ? 1 : -1
                }
            }
            lastLane[s] = g.lane
            lastT[s] = b.t
        }
        if g.kind != .tap {
            since = 0
            seen[g.kind, default: 0] += 1
            g.hint = g.kind == .drop || seen[g.kind, default: 0] <= 2
        }
        out.append(g)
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
