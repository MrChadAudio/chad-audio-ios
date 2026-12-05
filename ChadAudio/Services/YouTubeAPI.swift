import Foundation

// YouTube catalogue access (search, playlists, artists, related, suggestions) – port of
// electron/youtube.cjs. Only metadata is requested here; playback always happens through the
// official embedded YouTube player (see PlayerEngine).

enum YTError: LocalizedError {
    case http(Int), timeout, notEmbeddable, notFound, other(String)
    var errorDescription: String? {
        switch self {
        case .http(let s): return L("YouTube antwortet mit {s}", ["s": s])
        case .timeout: return L("Zeitüberschreitung – bist du online?")
        case .notEmbeddable: return L("Dieses Video darf nicht eingebettet werden")
        case .notFound: return L("Video nicht gefunden")
        case .other(let m): return m
        }
    }
}

enum SearchKind: String { case all, songs, playlists, artists, podcasts }

final class YouTubeAPI {
    static let shared = YouTubeAPI()

    private let UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    private let filter: [SearchKind: String] = [.songs: "EgIQAQ%3D%3D", .playlists: "EgIQAw%3D%3D", .artists: "EgIQAg%3D%3D", .podcasts: "EgQQARgC"]
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 12
        return URLSession(configuration: c)
    }()

    // simple in-memory cache (15 min) like src/lib/api.ts
    private var cache: [String: (at: Date, data: Any)] = [:]
    private let lock = NSLock()

    func cached<T>(_ key: String, ttl: TimeInterval = 15 * 60, _ fn: () async throws -> T) async throws -> T {
        let hit: T? = lock.withLock {
            if let h = cache[key], Date().timeIntervalSince(h.at) < ttl { return h.data as? T }
            return nil
        }
        if let hit { return hit }
        let d = try await fn()
        lock.withLock { cache[key] = (Date(), d) }
        return d
    }

    func invalidate(_ key: String) { lock.withLock { cache[key] = nil } }

    private var client: [String: Any] {
        let de = Lang.current == .de
        return ["clientName": "WEB", "clientVersion": "2.20251101.00.00", "hl": de ? "de" : "en", "gl": Locale.current.region?.identifier ?? (de ? "DE" : "US")]
    }

    private func innertube(_ endpoint: String, _ body: [String: Any], attempt: Int = 0) async throws -> Any {
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(UA, forHTTPHeaderField: "user-agent")
        req.setValue(Lang.current == .de ? "de-DE,de;q=0.9,en;q=0.8" : "en-US,en;q=0.9", forHTTPHeaderField: "accept-language")
        var payload = body
        payload["context"] = ["client": client]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, res) = try await session.data(for: req)
            let code = (res as? HTTPURLResponse)?.statusCode ?? 0
            if code != 200 { throw YTError.http(code) }
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            if attempt < 1 { return try await innertube(endpoint, body, attempt: attempt + 1) }
            if let u = error as? URLError, u.code == .timedOut { throw YTError.timeout }
            throw error
        }
    }

    // MARK: generic JSON helpers

    /** visit every key/value pair; returning false stops descending into that value */
    private func walk(_ o: Any?, _ visit: (String, Any) -> Bool) {
        if let a = o as? [Any] { for x in a { walk(x, visit) }; return }
        guard let d = o as? [String: Any] else { return }
        for (k, v) in d {
            if visit(k, v) == false { continue }
            walk(v, visit)
        }
    }

    private func text(_ t: Any?) -> String {
        if t == nil { return "" }
        if let s = t as? String { return s }
        guard let d = t as? [String: Any] else { return "" }
        if let s = d["simpleText"] as? String { return s }
        if let s = d["content"] as? String { return s }
        if let runs = d["runs"] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
        return ""
    }

    private func dig(_ o: Any?, _ path: String...) -> Any? {
        var cur = o
        for p in path {
            if let i = Int(p), let a = cur as? [Any] { cur = i < a.count ? a[i] : nil }
            else if let d = cur as? [String: Any] { cur = d[p] }
            else { return nil }
        }
        return cur
    }

    private func parseDur(_ s: String) -> Double {
        let t = s.trimmed
        guard t.matches("^\\d+(:\\d+)+$") else { return 0 }
        return t.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
    }

    private func thumbFor(_ id: String) -> String { "https://i.ytimg.com/vi/\(id)/hqdefault.jpg" }

    private func bestThumb(_ list: Any?) -> String {
        guard let arr = list as? [[String: Any]], !arr.isEmpty else { return "" }
        let best = arr.max { (($0["width"] as? Double) ?? 0) < (($1["width"] as? Double) ?? 0) }
        let u = (best?["url"] as? String) ?? ""
        return u.hasPrefix("//") ? "https:" + u : u
    }

    private func browseId(_ o: Any?) -> String {
        (dig(o, "runs", "0", "navigationEndpoint", "browseEndpoint", "browseId") as? String) ?? ""
    }

    private struct LockupMeta { var title: String; var parts: [[String]]; var channelId: String; var badges: [String]; var thumb: String }

    private func lockupMeta(_ lk: [String: Any]) -> LockupMeta {
        let md = dig(lk, "metadata", "lockupMetadataViewModel")
        let rows = (dig(md, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]]) ?? []
        let parts: [[String]] = rows.map { r in
            ((r["metadataParts"] as? [[String: Any]]) ?? []).compactMap { dig($0, "text", "content") as? String }
        }
        var channelId = ""
        walk(lk["metadata"]) { k, v in
            if k == "browseEndpoint", channelId.isEmpty, let id = (v as? [String: Any])?["browseId"] as? String, id.hasPrefix("UC") { channelId = id }
            return true
        }
        var badges: [String] = []
        walk(lk["contentImage"]) { k, v in
            if k == "thumbnailBadgeViewModel", let t = (v as? [String: Any])?["text"] as? String { badges.append(t) }
            return true
        }
        var sources: Any? = nil
        walk(lk["contentImage"]) { k, v in
            if k == "image", sources == nil, let s = (v as? [String: Any])?["sources"] as? [Any] { sources = s }
            return true
        }
        return LockupMeta(title: (dig(md, "title", "content") as? String) ?? "", parts: parts, channelId: channelId, badges: badges, thumb: bestThumb(sources))
    }

    /** Extract tracks / playlists / artists from any innertube response. */
    /** long: podcast mode – only videos over the song limit, songs are left out */
    private func extract(_ json: Any?, long: Bool = false) -> SearchResult {
        var tracks: [Track] = [], seenT = Set<String>()
        var playlists: [YtPlaylistRef] = [], seenP = Set<String>()
        var artists: [ArtistRef] = [], seenA = Set<String>()
        func addTrack(_ t: Track) {
            guard !t.id.isEmpty, !t.title.isEmpty, long ? t.duration > MAX_SONG : isSong(t), !seenT.contains(t.id) else { return }
            seenT.insert(t.id); tracks.append(t)
        }

        walk(json) { k, val in
            guard let v = val as? [String: Any] else { return true }
            switch k {
            case "videoRenderer", "compactVideoRenderer", "gridVideoRenderer":
                let badges = (v["badges"] as? [[String: Any]]) ?? []
                let live = badges.contains { ((dig($0, "metadataBadgeRenderer", "style") as? String) ?? "").contains("LIVE") } || v["lengthText"] == nil
                if live { return false }
                let owner = v["ownerText"] ?? v["longBylineText"] ?? v["shortBylineText"]
                let id = (v["videoId"] as? String) ?? ""
                addTrack(Track(id: id, title: text(v["title"]), artist: text(owner), channelId: browseId(owner), duration: parseDur(text(v["lengthText"])), thumb: thumbFor(id)))
                return false
            case "playlistVideoRenderer", "playlistPanelVideoRenderer":
                guard let id = v["videoId"] as? String else { return false }
                let owner = v["shortBylineText"] ?? v["longBylineText"]
                let secs = Double((v["lengthSeconds"] as? String) ?? "") ?? 0
                addTrack(Track(id: id, title: text(v["title"]), artist: text(owner), channelId: browseId(owner), duration: secs > 0 ? secs : parseDur(text(v["lengthText"])), thumb: thumbFor(id)))
                return false
            case "lockupViewModel":
                let m = lockupMeta(v)
                let type = (v["contentType"] as? String) ?? ""
                let cid = (v["contentId"] as? String) ?? ""
                if type == "LOCKUP_CONTENT_TYPE_VIDEO" {
                    let dur = m.badges.map(parseDur).first { $0 > 0 } ?? 0
                    if dur == 0 { return false }
                    let first = m.parts.first?.first ?? ""
                    let artist = first.matches("Aufrufe|views|vor \\d|ago|Zuschauer|watching") ? "" : first
                    addTrack(Track(id: cid, title: m.title, artist: artist, channelId: m.channelId, duration: dur, thumb: thumbFor(cid)))
                } else if ["LOCKUP_CONTENT_TYPE_PLAYLIST", "LOCKUP_CONTENT_TYPE_ALBUM"].contains(type), !seenP.contains(cid) {
                    seenP.insert(cid)
                    let count = m.badges.first { $0.matches("\\d") } ?? ""
                    // a "playlist" with a single video is one long mix
                    if count.matches("^1\\s") || count == "1" { return false }
                    playlists.append(YtPlaylistRef(id: cid, title: m.title, owner: m.parts.first?.first ?? "", thumb: m.thumb, count: count))
                }
                return false
            case "playlistRenderer":
                let pid = (v["playlistId"] as? String) ?? ""
                if !pid.isEmpty, !seenP.contains(pid) {
                    seenP.insert(pid)
                    let thumbs = dig(v, "thumbnails", "0", "thumbnails") ?? dig(v, "thumbnail", "thumbnails")
                    var count = text(v["videoCountText"])
                    if count.isEmpty, let c = v["videoCount"] { count = "\(c)" }
                    if count.matches("^1\\s") || count == "1" { return false }
                    playlists.append(YtPlaylistRef(id: pid, title: text(v["title"]), owner: text(v["shortBylineText"] ?? v["longBylineText"]), thumb: bestThumb(thumbs), count: count))
                }
                return false
            case "channelRenderer":
                let cid = (v["channelId"] as? String) ?? ""
                if !cid.isEmpty, !seenA.contains(cid) {
                    seenA.insert(cid)
                    let vc = text(v["videoCountText"])
                    artists.append(ArtistRef(id: cid, name: text(v["title"]), thumb: bestThumb(dig(v, "thumbnail", "thumbnails")),
                                             subs: (vc.contains("Abonn") || vc.lowercased().contains("subscriber")) ? vc : text(v["subscriberCountText"])))
                }
                return false
            default:
                return true
            }
        }
        return SearchResult(tracks: tracks, playlists: playlists, artists: artists)
    }

    private func trySearch(_ q: String, _ k: SearchKind) async -> SearchResult? {
        try? await search(q, kind: k)
    }

    private func tryInnertube(_ endpoint: String, _ body: [String: Any]) async -> Any? {
        try? await innertube(endpoint, body)
    }

    // MARK: public API

    func search(_ query: String, kind: SearchKind = .all) async throws -> SearchResult {
        let q = query.trimmed
        if q.isEmpty { return SearchResult() }
        return try await cached("s:\(kind.rawValue):\(q)") {
            if kind == .all {
                async let s = self.trySearch(q, .songs)
                async let p = self.trySearch(q, .playlists)
                async let a = self.trySearch(q, .artists)
                let (rs, rp, ra) = await (s, p, a)
                if rs == nil && rp == nil {
                    _ = try await self.search(q, kind: .songs) // rethrow the real error
                }
                return SearchResult(tracks: rs?.tracks ?? [], playlists: rp?.playlists ?? [], artists: ra?.artists ?? [])
            }
            let json = try await self.innertube("search", ["query": q, "params": self.filter[kind] ?? ""])
            let out = self.extract(json, long: kind == .podcasts)
            switch kind {
            case .songs, .podcasts: return SearchResult(tracks: out.tracks)
            case .playlists: return SearchResult(playlists: out.playlists)
            default: return SearchResult(artists: out.artists)
            }
        }
    }

    func playlist(_ id: String) async throws -> YtPlaylist {
        try await cached("p:\(id)") {
            let json = try await self.innertube("browse", ["browseId": id.hasPrefix("VL") ? id : "VL" + id])
            var title = "", owner = ""
            self.walk(json) { k, v in
                if k == "pageHeaderViewModel", title.isEmpty { title = self.text(self.dig(v, "title", "dynamicTextViewModel", "text")) }
                if k == "playlistHeaderRenderer", title.isEmpty { title = self.text(self.dig(v, "title")); owner = self.text(self.dig(v, "ownerText")) }
                if k == "microformatDataRenderer", title.isEmpty { title = (self.dig(v, "title") as? String) ?? "" }
                return true
            }
            let contents = self.dig(json, "contents") ?? json
            var tracks = self.extract(contents).tracks
            var token: String? = nil
            self.walk(contents) { k, v in
                if k == "continuationCommand", token == nil { token = self.dig(v, "token") as? String }
                return true
            }
            if let token, tracks.count >= 70 {
                if let more = try? await self.innertube("browse", ["continuation": token]) {
                    let seen = Set(tracks.map(\.id))
                    tracks += self.extract(more).tracks.filter { !seen.contains($0.id) }
                }
            }
            if owner.isEmpty, let f = tracks.first { owner = f.artist }
            return YtPlaylist(id: id, title: title.isEmpty ? "Playlist" : title, owner: owner, thumb: tracks.first?.thumb ?? "", tracks: tracks)
        }
    }

    func artist(_ channelId: String) async throws -> ArtistPage {
        try await cached("a:\(channelId)") {
            async let videosR = self.tryInnertube("browse", ["browseId": channelId, "params": "EgZ2aWRlb3PyBgQKAjoA"])
            async let homeR = self.tryInnertube("browse", ["browseId": channelId])
            let (videos, home) = await (videosR, homeR)
            guard let src = home ?? videos else { throw YTError.other(L("Künstler konnte nicht geladen werden")) }
            var name = "", avatar = "", banner = "", subs = ""
            self.walk(src) { k, v in
                if k == "pageHeaderViewModel", name.isEmpty {
                    name = self.text(self.dig(v, "title", "dynamicTextViewModel", "text"))
                    self.walk(self.dig(v, "image")) { k2, v2 in if k2 == "sources", avatar.isEmpty { avatar = self.bestThumb(v2) }; return true }
                    self.walk(self.dig(v, "banner")) { k2, v2 in if k2 == "sources", banner.isEmpty { banner = self.bestThumb(v2) }; return true }
                    self.walk(self.dig(v, "metadata")) { k2, v2 in
                        if k2 == "content", subs.isEmpty, let s = v2 as? String, s.matches("Abonn|subscriber") { subs = s }
                        return true
                    }
                }
                if k == "channelMetadataRenderer", name.isEmpty {
                    name = (self.dig(v, "title") as? String) ?? ""
                    if avatar.isEmpty { avatar = self.bestThumb(self.dig(v, "avatar", "thumbnails")) }
                }
                return true
            }
            let vids = videos.map { self.extract($0).tracks.map { t -> Track in var x = t; x.artist = name; x.channelId = channelId; return x } } ?? []
            let homeX = home.map { self.extract($0) } ?? SearchResult()
            var seen = Set<String>()
            let tracks = (vids + homeX.tracks).filter { seen.insert($0.id).inserted }.map { t -> Track in
                var x = t
                if x.artist.isEmpty { x.artist = name }
                if (x.channelId ?? "").isEmpty { x.channelId = channelId }
                return x
            }
            return ArtistPage(id: channelId, name: name, avatar: avatar, banner: banner, subs: subs, tracks: tracks, playlists: Array(homeX.playlists.prefix(18)))
        }
    }

    /** Radio-style related tracks (YouTube "Mix"), falling back to the watch-next list. */
    func related(_ videoId: String) async throws -> [Track] {
        try await cached("r:\(videoId)") {
            let json = try await self.innertube("next", ["videoId": videoId, "playlistId": "RD" + videoId])
            var tracks: [Track] = []
            self.walk(json) { k, v in
                if k == "playlist", let c = self.dig(v, "contents") { tracks = self.extract(c).tracks; return false }
                return true
            }
            if tracks.count < 5 { tracks = self.extract(json).tracks }
            return tracks.filter { $0.id != videoId && $0.duration > 45 }
        }
    }

    func video(_ id: String) async throws -> Track {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)")]
        let (data, res) = try await session.data(from: c.url!)
        let code = (res as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { throw (code == 401 || code == 403) ? YTError.notEmbeddable : YTError.notFound }
        let j = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return Track(id: id, title: (j["title"] as? String) ?? id, artist: (j["author_name"] as? String) ?? "", channelId: "", duration: 0, thumb: thumbFor(id))
    }

    func suggest(_ q: String) async -> [String] {
        let s = q.trimmed
        guard !s.isEmpty else { return [] }
        var c = URLComponents(string: "https://suggestqueries-clients6.youtube.com/complete/search")!
        let hl = Lang.current == .de ? "de" : "en"
        c.queryItems = [URLQueryItem(name: "client", value: "youtube"), URLQueryItem(name: "ds", value: "yt"),
                        URLQueryItem(name: "hl", value: hl), URLQueryItem(name: "gl", value: hl == "de" ? "de" : "us"),
                        URLQueryItem(name: "oe", value: "utf8"), URLQueryItem(name: "q", value: s)]
        var req = URLRequest(url: c.url!)
        req.setValue(UA, forHTTPHeaderField: "user-agent")
        guard let r = try? await session.data(for: req) else { return [] }
        let data = r.0
        let body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        guard let g = body.groups("\\(\\s*(\\[[\\s\\S]*\\])\\s*\\)\\s*$"), let jd = g[1].data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: jd)) as? [Any], arr.count > 1,
              let list = arr[1] as? [Any] else { return [] }
        return Array(list.compactMap { ($0 as? [Any])?.first as? String }.prefix(8))
    }
}
