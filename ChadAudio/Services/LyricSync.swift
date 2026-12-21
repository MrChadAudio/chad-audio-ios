import Foundation
import AVFoundation

// Synced lyrics on a music video with an intro or a scene without music (port of the desktop Pro's lib/lyricSync).
// lrclib's timings belong to the released audio. A video can be longer: an intro before the song (then every line
// comes too early) or an outro after it (then the lines are right). The lengths alone can't tell which, so the
// audio decides: the released audio (a YouTube upload with the lyrics' length) is laid over the video's audio,
// piece by piece, and the shift where their onsets line up best is the lyrics' lead.

struct LeadStep: Codable, Equatable {
    /** from this time of the lyrics on … */
    var at: Double
    /** … every line comes this much later */
    var lead: Double
}

enum LyricSync {
    /** seconds per onset frame */
    private static let FRAME = 0.05
    /** 15 s windows every 7.5 s */
    private static let WIN = 300, STEP = 150

    // MARK: lines

    /** the length of the video playing vs the lyrics' audio: how much longer the video is, if it should be checked */
    static func extra(_ l: Lyrics, played: Double) -> Double? {
        guard l.synced != nil, let len = l.length, len > 0, played > 30 else { return nil }
        let d = played - len
        return d >= 1 && d <= 90 ? d : nil
    }

    /** the lines right away: a shift found before, or else the plain length difference for short intros */
    static func quickLines(_ l: Lyrics, trackId: String, played: Double) -> [LyricLine] {
        let lines = l.synced.map { LyricsService.parseLrc($0) } ?? []
        guard let ex = extra(l, played: played) else { return lines }
        if let c = cached(trackId, l.length ?? 0) { return apply(lines, valid(c, ex)) }
        return apply(lines, guess(ex))
    }

    /** the lines with the shift the audio says (works out and keeps it the first time: ~2 downloads) */
    static func syncedLines(_ l: Lyrics, track: Track, played: Double) async -> [LyricLine] {
        let lines = l.synced.map { LyricsService.parseLrc($0) } ?? []
        guard let ex = extra(l, played: played), let len = l.length else { return lines }
        if let c = cached(track.id, len) { return apply(lines, valid(c, ex)) }
        let parts = l.match.components(separatedBy: " – ")
        let artist = parts.count == 2 ? parts[0] : track.artist
        let title = parts.count == 2 ? parts[1] : track.title
        let st = await Task.detached(priority: .utility) { await lead(track.id, title: title, artist: artist, lyricsLen: len) }.value
        store(track.id, len, st)
        return apply(lines, st.map { valid($0, ex) } ?? guess(ex))
    }

    /** a shift outside the video's extra time is a wrong match: then the lyrics stay as they are */
    private static func valid(_ st: [LeadStep]?, _ ex: Double) -> [LeadStep] {
        guard let st else { return guess(ex) }
        guard st.allSatisfy({ $0.lead >= -2 && $0.lead <= ex + 2 }) else { return [] }
        return st.map { LeadStep(at: $0.at, lead: max(0, $0.lead)) }
    }

    /** no audio answer: a video up to 15 s longer most likely has an intro of that length */
    private static func guess(_ ex: Double) -> [LeadStep] {
        ex <= 15 ? [LeadStep(at: 0, lead: (ex * 10).rounded() / 10)] : []
    }

    static func apply(_ lines: [LyricLine], _ steps: [LeadStep]) -> [LyricLine] {
        guard steps.contains(where: { $0.lead != 0 }) else { return lines }
        return lines.map { l in
            var d = 0.0
            for st in steps where l.t >= st.at { d = st.lead }
            return LyricLine(t: l.t + d, text: l.text)
        }
    }

    // MARK: cache (30 days; "no answer" is kept too)

    private struct Saved: Codable { var steps: [LeadStep]?; var at: Double }
    private static func key(_ id: String, _ len: Double) -> String { "lyrsync3:\(id):\(Int(len.rounded()))" }

    /** nil = not worked out yet; .some(nil) = worked out, no answer */
    private static func cached(_ id: String, _ len: Double) -> [LeadStep]?? {
        guard let d = UserDefaults.standard.data(forKey: key(id, len)),
              let s = try? JSONDecoder().decode(Saved.self, from: d),
              Date().timeIntervalSince1970 - s.at < 30 * 86400 else { return nil }
        return .some(s.steps)
    }

    private static func store(_ id: String, _ len: Double, _ st: [LeadStep]?) {
        if let d = try? JSONEncoder().encode(Saved(steps: st, at: Date().timeIntervalSince1970)) {
            UserDefaults.standard.set(d, forKey: key(id, len))
        }
    }

    // MARK: audio

    /** how far to move the lyrics on this video, as steps (a [{0,0}] = they fit), or nil when it can't be told */
    static func lead(_ videoId: String, title: String, artist: String, lyricsLen: Double) async -> [LeadStep]? {
        // the released audio: an upload with the lyrics' length (e.g. "Artist - Topic") and the song's title in its own
        guard let r = try? await YouTubeAPI.shared.search("\(artist) \(title)".trimmingCharacters(in: .whitespaces), kind: .songs) else { return nil }
        let want = norm(title.replacingOccurrences(of: "\\(.*?\\)|\\[.*?\\]|\\b(feat|ft)\\..*$", with: "", options: [.regularExpression, .caseInsensitive]))
        let refs = r.tracks
            .filter { $0.id != videoId && $0.duration > 0 && abs($0.duration - lyricsLen) <= 3 && (want.isEmpty || norm($0.title).contains(want)) }
            .sorted { abs($0.duration - lyricsLen) < abs($1.duration - lyricsLen) }
            .prefix(3)
        guard !refs.isEmpty else { return nil }
        guard let ob = await onsets(of: videoId) else { return nil }
        for ref in refs {
            guard let oa = await onsets(of: ref.id) else { continue }
            if let st = leadSteps(oa, ob, minLag: -60, maxLag: max(60, ob.count - oa.count + 60)) { return st }
        }
        return nil
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /** the onsets of a video's audio: the saved file, or else a download to a temp file */
    private static func onsets(of id: String) async -> [Float]? {
        if let u = await MainActor.run(body: { Downloads.shared.localURL(id) }) { return onsets(file: u) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lyrsync-\(id).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? await AudioFetcher.shared.download(id, to: tmp, progress: { _ in })) != nil else { return nil }
        return onsets(file: tmp)
    }

    /** onset strength per 50 ms frame: rise of the log loudness, mean removed */
    static func onsets(file: URL) -> [Float]? {
        guard let f = try? AVAudioFile(forReading: file) else { return nil }
        let fmt = f.processingFormat
        let hop = max(1, Int(fmt.sampleRate * FRAME))
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536) else { return nil }
        var e: [Float] = []
        e.reserveCapacity(Int(f.length) / hop + 2)
        var acc: Float = 0
        var cnt = 0
        while f.framePosition < f.length {
            do { try f.read(into: buf) } catch { break }
            let n = Int(buf.frameLength)
            guard n > 0, let d = buf.floatChannelData else { break }
            let a = d[0], b = fmt.channelCount > 1 ? d[1] : d[0]
            for i in 0..<n {
                let s = (a[i] + b[i]) * 0.5
                acc += s * s
                cnt += 1
                if cnt == hop {
                    let rms: Float = (acc / Float(hop)).squareRoot()
                    e.append(log(1e-5 + rms))
                    acc = 0
                    cnt = 0
                }
            }
        }
        guard e.count > 600 else { return nil }
        var o = [Float](repeating: 0, count: e.count)
        for i in 1..<e.count { o[i] = max(0, e[i] - e[i - 1]) }
        let mean: Float = o.reduce(0, +) / Float(o.count)
        for i in o.indices { o[i] -= mean }
        return o
    }

    /** frames by which `vid` runs behind `ref` inside [from, to) of `ref`, with how sure */
    private static func bestLag(_ ref: [Float], _ vid: [Float], _ minLag: Int, _ maxLag: Int, _ from: Int, _ to: Int) -> (lag: Int, best: Float, second: Float) {
        var score = [Float](repeating: 0, count: maxLag - minLag + 1)
        ref.withUnsafeBufferPointer { ra in
            vid.withUnsafeBufferPointer { va in
                for L in minLag...maxLag {
                    var s: Float = 0, xa: Float = 0, xb: Float = 0
                    let i0 = max(from, -L), i1 = min(to, va.count - L)
                    if i0 < i1 {
                        for i in i0..<i1 {
                            let p = ra[i], q = va[i + L]
                            s += p * q; xa += p * p; xb += q * q
                        }
                    }
                    score[L - minLag] = xa > 0 && xb > 0 ? s / (xa * xb).squareRoot() : 0
                }
            }
        }
        var bi = 0
        for i in 1..<score.count where score[i] > score[bi] { bi = i }
        // the next best shift that is not just the neighbour of the best one (beats repeat: a clear winner matters)
        var second: Float = 0
        for i in score.indices where abs(i - bi) > 6 && score[i] > second { second = score[i] }
        return (bi + minLag, score[bi], second)
    }

    /** where the video runs behind the released audio, piece by piece: each 15 s window is matched on its own; runs
        of sure windows with the same shift become a step, the switch between two steps is put where the audio fits
        best. Nil when too little of the song matched surely. */
    static func leadSteps(_ oa: [Float], _ ob: [Float], minLag: Int, maxLag: Int) -> [LeadStep]? {
        struct W { var f: Int; var lag: Int; var ok: Bool }
        var ws: [W] = []
        var f = 0
        while f + WIN <= oa.count {
            let w = bestLag(oa, ob, minLag, maxLag, f, f + WIN)
            ws.append(W(f: f, lag: w.lag, ok: w.best >= 0.45 && w.best >= w.second * 1.06))
            f += STEP
        }
        guard !ws.isEmpty else { return nil }
        struct G { var lag: Int; var first: Int; var last: Int; var n: Int }
        var gs: [G] = []
        for w in ws where w.ok {
            if var g = gs.last, abs(g.lag - w.lag) <= 6 {
                g.last = w.f; g.n += 1
                gs[gs.count - 1] = g
            } else {
                gs.append(G(lag: w.lag, first: w.f, last: w.f, n: 1))
            }
        }
        // a single window on its own is a chance hit (repeating beats); then join runs that are the same again
        var joined: [G] = []
        for g in gs where g.n >= 2 {
            if var p = joined.last, abs(p.lag - g.lag) <= 6 {
                p.last = g.last; p.n += g.n
                joined[joined.count - 1] = p
            } else {
                joined.append(g)
            }
        }
        let sure = joined.reduce(0) { $0 + $1.n }
        guard !joined.isEmpty, Double(sure) >= Double(ws.count) * 0.4 else { return nil }
        func at(_ i: Int, _ L: Int) -> Float { i + L >= 0 && i + L < ob.count ? oa[i] * ob[i + L] : 0 }
        var out: [(at: Int, lag: Int)] = [(0, joined[0].lag)]
        if joined.count > 1 {
            for k in 1..<joined.count {
                let L1 = joined[k - 1].lag, L2 = joined[k].lag
                let a = joined[k - 1].last, b = min(oa.count, joined[k].first + WIN)
                var sc: Float = 0
                if a < b { for i in a..<b { sc += at(i, L2) } }
                var bestT = a, bestS = sc
                if a + 1 <= b {
                    for T in (a + 1)...b {
                        sc += at(T - 1, L1) - at(T - 1, L2)
                        if sc > bestS { bestS = sc; bestT = T }
                    }
                }
                out.append((bestT, L2))
            }
        }
        func sec(_ fr: Int) -> Double { (Double(fr) * FRAME * 10).rounded() / 10 }
        return out.map { LeadStep(at: sec($0.at), lead: sec($0.lag)) }
    }
}
