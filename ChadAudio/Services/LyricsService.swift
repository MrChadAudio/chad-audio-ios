import Foundation

// Lyrics from lrclib.net (free & open lyrics database) – port of lyrics() in electron/youtube.cjs.

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let t: Double
    let text: String
}

enum LyricsService {
    static func cleanTitle(_ title: String, _ artist: String) -> (title: String, artist: String) {
        var t = title
            .re("\\[[^\\]]*\\]|\\((?:[^)]*?(official|video|audio|lyric|visuali[sz]er|mv|hd|4k|remaster|live|explicit|clip)[^)]*)\\)", "")
            .re("\\b(official\\s+(music\\s+)?video|official\\s+audio|lyrics?\\s+video|lyrics?|audio|hd|4k)\\b", "")
            .re("[|｜].*$", "")
            .re("\\s{2,}", " ")
            .trimmed
        var a = artist.re("\\s*-\\s*Topic$", "").re("VEVO$", "").trimmed
        if let g = t.groups("^(.+?)\\s+[-–—]\\s+(.+)$") {
            a = g[1].trimmed
            t = g[2].trimmed
        }
        t = t.re("\\s*\\((feat|ft)\\.?[^)]*\\)", "").re("\\s+(feat|ft)\\.?\\s.*$", "").trimmed
        return (t, a)
    }

    static func fetch(title: String, artist: String, duration: Double) async throws -> Lyrics? {
        let c = cleanTitle(title, artist)

        func words(_ s: String) -> [String] {
            s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let titleW = words(c.title), artistW = Set(words(c.artist))
        /** does the entry's track name name this song? lrclib often writes "Artist - Title": the artist part is left out */
        func titleFit(_ track: String) -> Double {
            guard !titleW.isEmpty else { return 1 }
            var parts = track.components(separatedBy: " - ").map(words).filter { !$0.isEmpty }
            if parts.count > 1 { parts = parts.filter { !$0.allSatisfy(artistW.contains) } }
            let tw = Set(parts.flatMap { $0 })
            guard !tw.isEmpty else { return 0 }
            return Double(titleW.filter(tw.contains).count) / Double(titleW.count)
        }

        func pick(_ list: [[String: Any]]) -> [String: Any]? {
            guard !list.isEmpty else { return nil }
            let firstArtist = c.artist.lowercased().split(whereSeparator: { $0 == "," || $0 == "&" }).first.map { String($0).trimmed } ?? ""
            let scored = list.map { l -> ([String: Any], Double) in
                var s = 0.0
                // another song of the same artist with a similar length is no match (it was picked before:
                // the words then fell at the wrong places, or the game dropped them)
                let fit = titleFit((l["trackName"] as? String) ?? "")
                let close = duration > 0 && abs(((l["duration"] as? Double) ?? 0) - duration) < 2.5
                if fit >= 0.99 { s += 2 } else if fit < 0.5 { s -= close ? 3 : 12 }
                if let v = l["syncedLyrics"] as? String, !v.isEmpty { s += 3 }
                if let v = l["plainLyrics"] as? String, !v.isEmpty { s += 1 }
                if duration > 0, let d = l["duration"] as? Double { s -= min(6, abs(d - duration) / 4) }
                if !firstArtist.isEmpty, let an = l["artistName"] as? String, an.lowercased().contains(firstArtist) { s += 2 }
                if (l["instrumental"] as? Bool) == true { s -= 10 }
                return (l, s)
            }.sorted { $0.1 > $1.1 }
            return scored[0].1 > -4 ? scored[0].0 : nil
        }

        func get(_ items: [URLQueryItem]) async -> [[String: Any]] {
            var u = URLComponents(string: "https://lrclib.net/api/search")!
            u.queryItems = items
            var req = URLRequest(url: u.url!)
            req.setValue("Chad Audio Pro 2.0 (iOS app)", forHTTPHeaderField: "user-agent")
            req.timeoutInterval = 12
            guard let r = try? await URLSession.shared.data(for: req),
                  (r.1 as? HTTPURLResponse)?.statusCode == 200,
                  let arr = (try? JSONSerialization.jsonObject(with: r.0)) as? [[String: Any]] else { return [] }
            return arr
        }

        var hit: [String: Any]? = nil
        if !c.artist.isEmpty {
            hit = pick(await get([URLQueryItem(name: "track_name", value: c.title), URLQueryItem(name: "artist_name", value: c.artist)]))
        }
        if hit == nil {
            hit = pick(await get([URLQueryItem(name: "q", value: (c.artist + " " + c.title).trimmed)]))
        }
        guard let h = hit else { return nil }
        let synced = (h["syncedLyrics"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let plain = (h["plainLyrics"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Lyrics(synced: synced, plain: plain, source: "lrclib.net",
                      match: "\((h["artistName"] as? String) ?? "") – \((h["trackName"] as? String) ?? "")",
                      length: (h["duration"] as? Double) ?? (h["duration"] as? Int).map(Double.init))
    }

    static func parseLrc(_ lrc: String) -> [LyricLine] {
        var out: [LyricLine] = []
        guard let rx = try? NSRegularExpression(pattern: "\\[(\\d+):(\\d+(?:\\.\\d+)?)\\]") else { return [] }
        for line in lrc.components(separatedBy: .newlines) {
            let ns = line as NSString
            let ms = rx.matches(in: line, range: NSRange(location: 0, length: ns.length))
            if ms.isEmpty { continue }
            let text = line.re("\\[[^\\]]*\\]", "").trimmed
            for m in ms {
                let mm = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let ss = Double(ns.substring(with: m.range(at: 2))) ?? 0
                out.append(LyricLine(t: mm * 60 + ss, text: text))
            }
        }
        return out.sorted { $0.t < $1.t }
    }
}
