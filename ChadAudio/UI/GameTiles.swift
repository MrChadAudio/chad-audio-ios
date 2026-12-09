import SwiftUI

// Tiles mode of the lyrics game: like the classic piano-tile games – one dark tile after the other falls down the
// four lanes, never twice in a row in the same lane. Every tile sits on the song's own grid (its BPM), so the taps
// play the rhythm of the song: on the beat where it is calm, on the eighths (Nightcore / Extreme also sixteenths)
// where the drums get busy. Where a sound rings on, a long tile wants to be held; on the strongest bar starts a
// double tile wants two fingers. A tap into an empty lane is a mistake, like in the real thing.

extension GameDiff {
    /** tiles mode: the finest step a tile may sit on (1 beat, 1/2, 1/4) and the shortest real gap of two tiles */
    var tiles: (sub: Int, gap: Double) {
        switch self {
        case .easy: return (1, 0.36)
        case .normal: return (2, 0.24)
        case .nightcore: return (2, 0.17)
        case .extreme: return (4, 0.13)
        }
    }
}

/** marks a tile of the tiles mode (for its look) */
let TILE_DRUM = 9

func placeTiles(_ map: BeatMap, songRate: Double, diff: GameDiff, seed: String) -> [GameTarget] {
    var rnd = SeededRandom(seed + ":tiles")
    let ts = map.steps, n = ts.count
    guard n > 32 else { return [] }
    let div = max(1, map.div)
    let gap = diff.tiles.gap * songRate
    let firstT = 3 * songRate

    // how long a beat is (song s), from the middle of the song – a few odd steps don't count
    var beats: [Double] = []
    for i in stride(from: 0, to: n - div, by: div) { beats.append(ts[i + div] - ts[i]) }
    beats.sort()
    let beatLen = beats.isEmpty ? 0.5 : beats[beats.count / 2]

    // the finest step this difficulty plays – only as fine as the song's tempo allows
    var unit = div
    for s in [2, 4] where s <= diff.tiles.sub && div % s == 0 && beatLen / Double(s) >= gap {
        unit = div / s
    }

    func energy(_ i: Int) -> Double { max(map.kick[i], map.snare[i], 0.75 * map.hat[i]) }
    func peak(_ i: Int) -> Bool {
        let e = energy(i)
        return (i == 0 || e >= 0.9 * energy(i - 1)) && (i == n - 1 || e >= 0.9 * energy(i + 1))
    }

    // 1. where tiles go: every beat that sounds, the steps between only where the song really hits
    var times: [(t: Double, e: Double, step: Int)] = []
    var lastT = -10.0
    for i in stride(from: 0, to: n, by: unit) where ts[i] >= firstT {
        let e = energy(i)
        let onBeat = i % div == 0
        let eighth = div % 2 == 0 && i % (div / 2) == 0
        let want = onBeat ? e >= 0.14 : e >= (eighth ? 0.42 : 0.55) && peak(i)
        guard want, ts[i] - lastT >= gap * 0.98 else { continue }
        times.append((ts[i], e, i))
        lastT = ts[i]
    }
    guard times.count > 8 else { return [] }

    // 2. lanes and what to do
    var out: [GameTarget] = []
    var lane = Int(rnd.next() * Double(GAME_LANES)) % GAME_LANES
    var since = 0
    var seen: [NoteKind: Int] = [:]
    let bar = 4 * div
    for (j, x) in times.enumerated() {
        let next = j + 1 < times.count ? times[j + 1].t : .infinity
        let after = (next - x.t) / songRate
        let before = j > 0 ? (x.t - times[j - 1].t) / songRate : 10
        // never the same lane twice in a row; a quick run walks to a lane close by
        var l = lane
        while l == lane {
            if before < 0.25 {
                l = lane + (rnd.next() < 0.5 ? -1 : 1)
                if l < 0 { l = 1 } else if l >= GAME_LANES { l = GAME_LANES - 2 }
            } else {
                l = Int(rnd.next() * Double(GAME_LANES)) % GAME_LANES
            }
        }
        var g = GameTarget(i: j, text: "", t: x.t, n: 0, x: 0, y: 0, first: false)
        g.drum = TILE_DRUM
        g.lane = l
        since += 1
        // a long pause after a strong hit: the sound rings on – hold it until shortly before the next tile
        if since > 2 && after >= max(0.75, 2.2 * beatLen / songRate) && x.e >= 0.35 && rnd.next() < 0.7 {
            g.kind = .hold
            g.hold = max(0.3 * songRate, min(3 * beatLen, next - x.t - max(0.35 * songRate, 0.5 * beatLen)))
        } else if diff != .easy && since > 3 && x.step % bar == 0 && x.e >= 0.7 && before >= 0.3 && after >= 0.3
                    && rnd.next() < 0.55 {
            // the strongest bar starts: two lanes side by side at once
            let a = min(l, GAME_LANES - 2)
            g.lane = a
            g.lane2 = a + 1
            g.kind = .both
            l = rnd.next() < 0.5 ? a : a + 1
        }
        if g.kind != .tap {
            since = 0
            seen[g.kind, default: 0] += 1
            g.hint = seen[g.kind, default: 0] <= 2
        }
        lane = l
        out.append(g)
    }
    return out
}
