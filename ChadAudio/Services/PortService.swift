import Foundation

// Playlist import (port of the desktop's "Playlist übertragen"): a public Spotify playlist / album / song or a
// YouTube playlist link becomes a Chad Audio playlist. Spotify songs are looked up on YouTube one by one –
// the official upload with the right length wins (same scoring as the desktop's portPick).

struct PortItem: Hashable {
    var key: String
    var title: String
    var artist: String
    var duration: Double
}

struct PortList {
    var kind: String        // spotify | youtube
    var title: String
    var owner: String
    var items: [PortItem]   // spotify
    var tracks: [Track]     // youtube (already YouTube songs)
}

enum PortError: LocalizedError {
    case unknownLink, notFound, unreadable, http(Int)
    var errorDescription: String? {
        switch self {
        case .unknownLink: return L("Link nicht erkannt – bitte einen Spotify- oder YouTube-Playlist-Link einfügen")
        case .notFound: return L("Spotify: Playlist nicht gefunden (ist sie öffentlich?)")
        case .unreadable: return L("Spotify: Playlist konnte nicht gelesen werden (ist sie öffentlich?)")
        case .http(let c): return L("Spotify antwortet mit {s}", ["s": c])
        }
    }
}

enum PortService {
    private static let UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    private static let SPOTIFY = "open\\.spotify\\.com/(?:intl-[\\w-]+/)?(?:embed/)?(playlist|album|track)/([A-Za-z0-9]{10,})"

    static func kind(_ url: String) -> String? {
        let u = url.trimmed
        if u.groups(SPOTIFY) != nil { return "spotify" }
        if let y = parseYouTubeURL(u), y.list != nil { return "youtube" }
        return nil
    }

    static func read(_ url: String) async throws -> PortList {
        let u = url.trimmed
        if let g = u.groups(SPOTIFY) { return try await spotify(kind: g[1], id: g[2]) }
        if let y = parseYouTubeURL(u), let list = y.list {
            let pl = try await YouTubeAPI.shared.playlist(list)
            return PortList(kind: "youtube", title: pl.title, owner: pl.owner, items: [], tracks: pl.tracks)
        }
        throw PortError.unknownLink
    }

    private static func spotify(kind: String, id: String) async throws -> PortList {
        var req = URLRequest(url: URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")!)
        req.setValue(UA, forHTTPHeaderField: "user-agent")
        req.setValue("en", forHTTPHeaderField: "accept-language")
        req.timeoutInterval = 15
        let (data, res) = try await URLSession.shared.data(for: req)
        let code = (res as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw PortError.notFound }
        if code != 200 { throw PortError.http(code) }
        let html = String(decoding: data, as: UTF8.self)
        guard let a = html.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">"),
              let b = html.range(of: "</script>", range: a.upperBound..<html.endIndex),
              let j = try? JSONSerialization.jsonObject(with: Data(html[a.upperBound..<b.lowerBound].utf8)) as? [String: Any],
              let e = (((j["props"] as? [String: Any])?["pageProps"] as? [String: Any])?["state"] as? [String: Any])
                .flatMap({ ($0["data"] as? [String: Any])?["entity"] as? [String: Any] })
        else { throw PortError.unreadable }
        func num(_ v: Any?) -> Double {
            if let d = v as? Double { return d }
            if let n = v as? NSNumber { return n.doubleValue }
            if let m = v as? [String: Any] { return num(m["totalMilliseconds"]) }
            return 0
        }
        var list: [[String: Any]] = []
        if kind == "track" {
            let artists = ((e["artists"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
            list = [["uri": e["uri"] ?? "", "title": e["name"] ?? e["title"] ?? "", "subtitle": artists.isEmpty ? ((e["subtitle"] as? String) ?? "") : artists, "duration": num(e["duration"])]]
        } else {
            list = (e["trackList"] as? [[String: Any]]) ?? []
        }
        let items: [PortItem] = list.compactMap { x in
            guard let title = x["title"] as? String, !title.isEmpty, ((x["entityType"] as? String) ?? "track") == "track" else { return nil }
            let artist = (x["subtitle"] as? String) ?? ""
            let d = num(x["duration"])
            let key = (x["uri"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "\(title)|\(artist)"
            return PortItem(key: key, title: title, artist: artist, duration: d > 1000 ? d / 1000 : 0)
        }
        let title = (e["name"] as? String) ?? (e["title"] as? String) ?? "Spotify"
        return PortList(kind: "spotify", title: title, owner: (e["subtitle"] as? String) ?? "", items: items, tracks: [])
    }

    // MARK: matching

    static func norm(_ s: String) -> String {
        var t = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        var prev = ""
        repeat { prev = t; t = t.re("\\([^()]*\\)|\\[[^\\[\\]]*\\]", " ") } while t != prev
        t = t.re("[|｜].*$", "").re("\\s(feat|ft|prod)\\.?\\s.*$", "")
        return t.re("[^a-z0-9ß]+", " ").trimmed
    }

    static func plain(_ s: String) -> String {
        " " + s.lowercased().folding(options: .diacriticInsensitive, locale: nil).re("[^a-z0-9ß]+", " ").trimmed + " "
    }

    static func firstArtist(_ a: String) -> String {
        let s = a.re("\\s*-\\s*Topic$", "").re("VEVO$", "").re(",|&| x | feat\\.?| ft\\.?| und | and ", "\u{1}")
        return norm(String(s.split(separator: "\u{1}", omittingEmptySubsequences: false).first ?? ""))
    }

    static func cleanTitle(_ title: String, _ artist: String) -> (title: String, artist: String) {
        var t = title
            .re("\\[[^\\]]*\\]|\\((?:[^)]*?(official|video|audio|lyric|visuali[sz]er|mv|hd|4k|remaster|live|explicit|clip)[^)]*)\\)", "")
            .re("\\b(official\\s+(music\\s+)?video|official\\s+audio|lyrics?\\s+video|lyrics?|audio|hd|4k)\\b", "")
            .re("[|｜].*$", "").re("\\s{2,}", " ").trimmed
        var a = artist.re("\\s*-\\s*Topic$", "").re("VEVO$", "").trimmed
        if let g = t.groups("^(.+?)(?:\\s+[-–—]\\s*|\\s*[-–—]\\s+)(.+)$") { a = g[1].trimmed; t = g[2].trimmed }
        t = t.re("\\s*\\((feat|ft)\\.?[^)]*\\)", "").re("\\s+(feat|ft)\\.?\\s.*$", "").trimmed
        return (t, a)
    }

    /** the YouTube upload of one ported song (official version, closest length) or nil */
    static func match(_ item: PortItem) async -> Track? {
        let title = item.title
            .re("\\s+-\\s+(\\d{4}\\s+)?(remaster(ed)?|mono|stereo|single|radio)( version| edit)?(\\s+\\d{4})?.*$", "")
            .re("\\s*\\((feat|ft|with)\\.?[^)]*\\)", "").trimmed
        let artist = String(item.artist.re(",| & | x ", "\u{1}").split(separator: "\u{1}").first ?? "").trimmed
        let query = "\(artist) \(title)".trimmed
        if query.isEmpty { return nil }
        let tracks = (try? await YouTubeAPI.shared.search(query, kind: .songs).tracks) ?? []
        let want = norm(title), who = firstArtist(artist)
        var best = pick(item, tracks, want, who)
        // not the artist's own upload, wrong length or another cut → look once more for the plain audio
        if best == nil || best!.s >= 30 {
            if let more = try? await YouTubeAPI.shared.search(query + " audio", kind: .songs).tracks {
                let seen = Set(tracks.map(\.id))
                if let again = pick(item, tracks + more.filter { !seen.contains($0.id) }, want, who), best == nil || again.s < best!.s { best = again }
            }
        }
        return best?.t
    }

    private static let BAD = ["listening party", "behind the scenes", "clean version", "super clean", "live", "reaction", "sped up", "slowed",
                              "nightcore", "8d", "cover", "karaoke", "instrumental", "remix", "lyrics", "lyric", "letra", "traducida",
                              "subtitulado", "deutsch", "bass boosted", "extended", "teaser", "snippet"]

    static func pick(_ item: PortItem, _ tracks: [Track], _ want: String, _ who: String) -> (t: Track, s: Double)? {
        func fits(_ t: Track) -> Bool {
            let c = cleanTitle(t.title, t.artist)
            let hay = " " + norm("\(c.artist) \(t.artist) \(t.title)") + " "
            let titleOk = want.isEmpty || norm(c.title).contains(want) || hay.contains(" \(want) ")
            let whoOk = who.isEmpty || hay.contains(" \(who) ") || hay.replacingOccurrences(of: " ", with: "").contains(who.replacingOccurrences(of: " ", with: ""))
            return titleOk && whoOk
        }
        let cand = Array(tracks.prefix(14)).filter { $0.duration <= 15 * 60 }
        let good = cand.filter(fits)
        let pool = good.isEmpty ? Array(cand.prefix(1)) : good
        if pool.isEmpty { return nil }
        // other cuts of the song (unless the original title asks for them) count against an upload
        let asked = plain(item.title)
        func bad(_ t: Track) -> Double {
            let pt = plain(t.title)
            return Double(BAD.filter { !asked.contains(" \($0) ") && pt.contains(" \($0) ") }.count)
        }
        // the artist's own channel or YouTube's "Artist - Topic" audio, not a fan / lyrics account
        func own(_ t: Track) -> Double {
            if t.artist.matches(" - Topic$") { return 0 }
            return !who.isEmpty && (" " + norm(t.artist) + " ").contains(" \(who) ") ? 2 : 60
        }
        func off(_ t: Track) -> Double { item.duration > 0 && t.duration > 0 ? abs(t.duration - item.duration) : 0 }
        // close enough in length (≤ 6 s) first, then own channel, then fewer wrong-cut words, then YouTube's order
        func score(_ t: Track, _ i: Int) -> Double {
            (off(t) <= 6 ? 0 : 1000 + off(t)) + own(t) + bad(t) * 40 + (good.isEmpty ? 200 : 0) + Double(i) * 0.5
        }
        return pool.enumerated().map { (t: $0.element, s: score($0.element, $0.offset)) }.min { $0.s < $1.s }
    }
}

// MARK: store side

struct PortProgress: Equatable {
    var done: Int
    var total: Int
    var found: Int
}

extension AppStore {
    /** ask for a link and import it */
    func promptImport() {
        prompt = PromptState(title: L("Playlist übertragen"), placeholder: L("Spotify- oder YouTube-Playlist-Link"), confirm: L("Übertragen")) { [weak self] url in
            Task { await self?.importPlaylist(url) }
        }
    }

    func importPlaylist(_ url: String) async {
        guard PortService.kind(url) != nil else { toast(PortError.unknownLink.localizedDescription, .error); return }
        toast(L("Playlist wird gelesen …"))
        do {
            let list = try await PortService.read(url)
            let now = Date().timeIntervalSince1970 * 1000
            let id = uid()
            var pl = Playlist(id: id, name: list.title.isEmpty ? L("Neue Playlist") : list.title, tracks: [], createdAt: now, updatedAt: now)
            pl.source = PlaylistSource(url: url.trimmed, kind: list.kind)
            if list.kind == "youtube" {
                var seen = Set<String>()
                pl.tracks = list.tracks.filter { seen.insert($0.id).inserted }
                pl.source?.seen = pl.tracks.map(\.id)
                playlists.append(pl)
                Haptics.success()
                toast(L("„{name}“ übertragen – {n} Songs", ["name": pl.name, "n": pl.tracks.count]), .success)
                open(.playlist(id: id))
                return
            }
            playlists.append(pl)
            open(.playlist(id: id))
            await portMatch(id, list.items)
        } catch {
            toast(error.localizedDescription, .error)
        }
    }

    /** looks the songs up on YouTube (3 at a time) and adds them in the source's order as they come in */
    func portMatch(_ id: String, _ items: [PortItem]) async {
        if items.isEmpty { toast(L("Keine neuen Songs")); return }
        porting[id] = PortProgress(done: 0, total: items.count, found: 0)
        var i = 0
        var missing: [String] = []
        var found = 0
        while i < items.count {
            let chunk = Array(items[i..<min(items.count, i + 3)])
            let results: [(Int, Track?)] = await withTaskGroup(of: (Int, Track?).self) { g in
                for (k, it) in chunk.enumerated() { g.addTask { (k, await PortService.match(it)) } }
                var out: [(Int, Track?)] = []
                for await r in g { out.append(r) }
                return out.sorted { $0.0 < $1.0 }
            }
            guard let pi = playlists.firstIndex(where: { $0.id == id }) else { porting[id] = nil; return } // deleted meanwhile
            var have = Set(playlists[pi].tracks.map(\.id))
            for (k, t) in results {
                let it = chunk[k]
                if let t, have.insert(t.id).inserted { playlists[pi].tracks.append(t); found += 1 }
                else if t == nil { missing.append("\(it.artist) – \(it.title)") }
                playlists[pi].source?.seen.append(it.key)
            }
            playlists[pi].source?.missing = Array(((playlists[pi].source?.missing ?? []) + missing).suffix(200))
            missing = []
            playlists[pi].updatedAt = Date().timeIntervalSince1970 * 1000
            i += chunk.count
            porting[id] = PortProgress(done: i, total: items.count, found: found)
        }
        porting[id] = nil
        let name = playlists.first { $0.id == id }?.name ?? ""
        let miss = items.count - found
        Haptics.success()
        toast(miss > 0 ? L("„{name}“: {n} Songs übertragen, {m} nicht gefunden", ["name": name, "n": found, "m": miss])
                       : L("„{name}“ übertragen – {n} Songs", ["name": name, "n": found]), .success)
    }

    /** imported playlist: add the songs that were added at the source since */
    func refreshImported(_ id: String) async {
        guard let p = playlists.first(where: { $0.id == id }), let src = p.source, porting[id] == nil else { return }
        toast(L("Playlist wird gelesen …"))
        do {
            let list = try await PortService.read(src.url)
            if list.kind == "youtube" {
                guard let pi = playlists.firstIndex(where: { $0.id == id }) else { return }
                let have = Set(playlists[pi].tracks.map(\.id))
                let seen = Set(src.seen)
                let add = list.tracks.filter { !have.contains($0.id) && !seen.contains($0.id) }
                playlists[pi].tracks += add
                playlists[pi].source?.seen = Array(seen.union(add.map(\.id)))
                toast(add.isEmpty ? L("Keine neuen Songs") : L("{n} neue Songs", ["n": add.count]), .success)
                if !add.isEmpty, Downloads.shared.allPinned(p.tracks) { Downloads.shared.download(add) }
                return
            }
            let seen = Set(src.seen)
            let fresh = list.items.filter { !seen.contains($0.key) }
            let before = Set(p.tracks.map(\.id))
            await portMatch(id, fresh)
            // a downloaded playlist keeps all its songs on the iPhone
            if Downloads.shared.allPinned(p.tracks), let now = playlists.first(where: { $0.id == id }) {
                Downloads.shared.download(now.tracks.filter { !before.contains($0.id) })
            }
        } catch {
            toast(error.localizedDescription, .error)
        }
    }
}
