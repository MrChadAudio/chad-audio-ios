import Foundation

// Pro: every song that is played is saved as an audio file in the background (and whole playlists on
// request). Once a song is on the iPhone it plays through the app's own audio engine (LocalEngine), so
// reverb, 8D and the AI transition work on it. Files: Application Support/Audio/<videoId>.m4a.

struct DownloadedTrack: Codable, Hashable {
    var track: Track
    var bytes: Int
    var at: Double          // saved (ms)
    var usedAt: Double      // last played (ms) – unpinned songs are cleaned up oldest first
    var pinned: Bool        // part of a downloaded playlist / favourites → never cleaned up
}

/** videos longer than this are never saved */
let MAX_DOWNLOAD_SECONDS: Double = 600

enum DLError: LocalizedError {
    case noAudio(String), http(Int), tooLong, bot
    var errorDescription: String? {
        switch self {
        case .bot: return L("YouTube blockiert gerade dieses Netz")
        case .tooLong: return L("Länger als 10 Minuten – wird nicht gespeichert")
        case .noAudio(let r): return r.isEmpty ? L("Kein Audio gefunden") : r
        case .http(let c): return L("YouTube antwortet mit {s}", ["s": c])
        }
    }
}

@MainActor
final class Downloads: ObservableObject {
    static let shared = Downloads()

    @Published private(set) var done: [String: DownloadedTrack] = [:]
    /** running / waiting downloads: id → progress 0…1 */
    @Published private(set) var progress: [String: Double] = [:]
    /** called when a file is complete (the store switches the playing song over to it) */
    var onFinished: ((String) -> Void)?
    /** called when a song can't be saved */
    var onFailed: ((String) -> Void)?

    private var waiting: [(track: Track, pin: Bool, urgent: Bool)] = []
    private var running = Set<String>()
    private var failed: [String: Date] = [:]
    private let maxParallel = 1
    /** ids that turned out to be longer than 10 minutes (the track had no duration) */
    private var tooLong = Set<String>()
    /** unpinned songs kept at most (≈ 4 MB each) */
    private let keepUnpinned = 400

    private let dir: URL = {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? d.setResourceValues(rv)
        return d
    }()
    private var indexURL: URL { dir.appendingPathComponent("index.json") }

    private init() {
        if let data = try? Data(contentsOf: indexURL), let d = try? JSONDecoder().decode([String: DownloadedTrack].self, from: data) {
            // drop entries whose file is gone
            done = d.filter { FileManager.default.fileExists(atPath: file($0.key).path) }
        }
    }

    // MARK: queries

    func file(_ id: String) -> URL { dir.appendingPathComponent("\(id).m4a") }
    func has(_ id: String) -> Bool { done[id] != nil }
    func localURL(_ id: String) -> URL? { has(id) ? file(id) : nil }
    var totalBytes: Int { done.values.reduce(0) { $0 + $1.bytes } }
    func count(of tracks: [Track]) -> Int { tracks.filter { has($0.id) }.count }
    /** every song of the list that may be saved (≤ 10 min) is pinned */
    func allPinned(_ tracks: [Track]) -> Bool {
        let s = savable(tracks)
        return !s.isEmpty && s.allSatisfy { done[$0.id]?.pinned == true }
    }
    func savable(_ tracks: [Track]) -> [Track] { tracks.filter { !isTooLong($0) } }
    /** longer than 10 minutes → never downloaded (mixes, podcasts, full albums would only fill the storage) */
    func isTooLong(_ t: Track) -> Bool { t.duration > MAX_DOWNLOAD_SECONDS || tooLong.contains(t.id) }

    // MARK: actions

    /** save a song; urgent = the song that is playing right now (goes first) */
    func ensure(_ t: Track, pin: Bool = false, urgent: Bool = false) {
        if var d = done[t.id] {
            d.usedAt = now()
            if pin { d.pinned = true }
            done[t.id] = d
            save()
            return
        }
        // over 10 minutes: never saved (the playing song just keeps streaming)
        if isTooLong(t) {
            if urgent { let id = t.id; Task { @MainActor in self.onFailed?(id) } }
            return
        }
        // a song that failed just now is not retried for a while (geo block, age gate …)
        if let f = failed[t.id], Date().timeIntervalSince(f) < 600, !pin {
            if urgent { let id = t.id; Task { @MainActor in self.onFailed?(id) } }
            return
        }
        if running.contains(t.id) { return }
        if let i = waiting.firstIndex(where: { $0.track.id == t.id }) {
            let w = waiting.remove(at: i)
            waiting.insert((t, pin || w.pin, urgent || w.urgent), at: urgent ? 0 : min(i, waiting.count))
        } else if urgent {
            waiting.insert((t, pin, true), at: 0)
        } else {
            waiting.append((t, pin, false))
        }
        if progress[t.id] == nil { progress[t.id] = 0 }
        pump()
    }

    func download(_ tracks: [Track]) {
        for t in tracks { ensure(t, pin: true) }
    }

    /** keep the files, but let them be cleaned up again */
    func unpin(_ tracks: [Track]) {
        for t in tracks { done[t.id]?.pinned = false }
        waiting.removeAll { w in tracks.contains { $0.id == w.track.id } && !w.urgent }
        for t in tracks where !running.contains(t.id) && done[t.id] == nil { progress[t.id] = nil }
        save()
    }

    func remove(_ id: String) {
        done[id] = nil
        try? FileManager.default.removeItem(at: file(id))
        SongAnalyzer.shared.forget(id)
        save()
    }

    /** remove the saved files of these songs (a song that is playing from its file right now is kept) */
    func remove(_ tracks: [Track], except keep: String? = nil) {
        for t in tracks where t.id != keep { remove(t.id) }
        unpin(tracks.filter { $0.id == keep })
    }

    func removeAll(except keep: String? = nil) {
        for id in done.keys where id != keep {
            try? FileManager.default.removeItem(at: file(id))
            SongAnalyzer.shared.forget(id)
        }
        if let k = keep, var d = done[k] { d.pinned = false; done = [k: d] } else { done = [:] }
        waiting = []
        progress = progress.filter { running.contains($0.key) }
        save()
    }

    // MARK: worker

    private func pump() {
        while running.count < maxParallel, !waiting.isEmpty {
            let w = waiting.removeFirst()
            if done[w.track.id] != nil { progress[w.track.id] = nil; continue }
            running.insert(w.track.id)
            Task { await self.run(w.track, pin: w.pin) }
        }
    }

    private func run(_ t: Track, pin: Bool) async {
        let id = t.id
        defer {
            running.remove(id)
            progress[id] = nil
            pump()
        }
        do {
            let bytes = try await AudioFetcher.shared.download(id, to: file(id)) { [weak self] p in
                Task { @MainActor in
                    guard let self, self.running.contains(id) else { return }
                    if p >= 1 || abs(p - (self.progress[id] ?? 0)) >= 0.02 { self.progress[id] = p }
                }
            }
            let n = now()
            done[id] = DownloadedTrack(track: t, bytes: bytes, at: n, usedAt: n, pinned: pin)
            failed[id] = nil
            cleanup()
            save()
            onFinished?(id)
        } catch {
            if case DLError.tooLong = error { tooLong.insert(id) }
            failed[id] = Date()
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(".\(id).part"))
            NSLog("[ChadAudio] download \(id) failed: \(error.localizedDescription)")
            onFailed?(id)
        }
    }

    /** deletes unpinned songs that were last played more than 12 hours ago, except the ids in `keep`
        (songs in playlists / favourites / the one playing). Returns how many were removed. */
    @discardableResult
    func cleanSearched(keep: Set<String>, olderThan hours: Double = 12) -> Int {
        let limit = now() - hours * 3600 * 1000
        let old = done.values.filter { !$0.pinned && $0.usedAt < limit && !keep.contains($0.track.id) && !running.contains($0.track.id) }
        for d in old { remove(d.track.id) }
        return old.count
    }

    /** every saved song except these ids (the ones being written right now stay out too) */
    func saved(except keep: Set<String>) -> [DownloadedTrack] {
        done.values.filter { !keep.contains($0.track.id) && !running.contains($0.track.id) }
    }

    private func cleanup() {
        let loose = done.values.filter { !$0.pinned }.sorted { $0.usedAt < $1.usedAt }
        guard loose.count > keepUnpinned else { return }
        for d in loose.prefix(loose.count - keepUnpinned) { remove(d.track.id) }
    }

    private func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    private var saveTask: Task<Void, Never>?
    private func save() {
        saveTask?.cancel()
        let snapshot = done, url = indexURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}

/** Finds the audio file of a YouTube video (AAC / m4a, itag 140) and downloads it in pieces. */
final class AudioFetcher {
    static let shared = AudioFetcher()

    private let UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()
    private var visitor: (id: String, at: Date)? = {
        // the same visitor across launches: a new anonymous visitor for every session looks like a bot to YouTube
        let d = UserDefaults.standard
        if let id = d.string(forKey: "yt.visitor"), let at = d.object(forKey: "yt.visitorAt") as? Date { return (id, at) }
        return nil
    }()
    private let lock = NSLock()
    /** YouTube flagged this connection ("confirm you're not a bot"): no more requests for a while */
    private var botUntil = Date.distantPast
    var botBlocked: Bool { lock.withLock { Date() < botUntil } }
    func markBot() { lock.withLock { botUntil = Date().addingTimeInterval(15 * 60) } }

    private func visitorData() async throws -> String {
        if let v = lock.withLock({ visitor }), Date().timeIntervalSince(v.at) < 30 * 24 * 3600 { return v.id }
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(UA, forHTTPHeaderField: "user-agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["context": ["client": ["clientName": "WEB", "clientVersion": "2.20251101.00.00"]]])
        let (data, _) = try await session.data(for: req)
        let j = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let id = (j?["responseContext"] as? [String: Any])?["visitorData"] as? String else { throw DLError.noAudio("") }
        let at = Date()
        lock.withLock { visitor = (id, at) }
        UserDefaults.standard.set(id, forKey: "yt.visitor")
        UserDefaults.standard.set(at, forKey: "yt.visitorAt")
        return id
    }

    /** direct link + size of the best AAC stream */
    func audioURL(_ videoId: String, retry: Bool = true) async throws -> (url: URL, size: Int) {
        if botBlocked { throw DLError.bot }
        let vd = try await visitorData()
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(UA, forHTTPHeaderField: "user-agent")
        req.setValue("101", forHTTPHeaderField: "x-youtube-client-name")
        req.setValue("1.02", forHTTPHeaderField: "x-youtube-client-version")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "origin")
        req.setValue(vd, forHTTPHeaderField: "x-goog-visitor-id")
        let client: [String: Any] = ["clientName": "VISIONOS", "clientVersion": "1.02", "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
                                     "userAgent": UA, "osName": "visionOS", "osVersion": "26.5.23O471", "hl": "en", "timeZone": "UTC",
                                     "utcOffsetMinutes": 0, "visitorData": vd]
        req.httpBody = try JSONSerialization.data(withJSONObject: ["context": ["client": client], "videoId": videoId, "contentCheckOk": true, "racyCheckOk": true])
        let (data, res) = try await session.data(for: req)
        let code = (res as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { throw DLError.http(code) }
        let j = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let ps = j["playabilityStatus"] as? [String: Any]
        let status = (ps?["status"] as? String) ?? ""
        if status != "OK" {
            // bot check: the connection is flagged – stop asking for a while (more requests only make it worse)
            let why = ((ps?["reason"] as? String) ?? "") + String(describing: ps?["errorScreen"] ?? "")
            if status == "LOGIN_REQUIRED", why.range(of: "bot", options: .caseInsensitive) != nil {
                markBot()
                throw DLError.bot
            }
            throw DLError.noAudio((ps?["reason"] as? String) ?? status)
        }
        // the track may not have known its length (playlist imports) – checked before anything is downloaded
        if let len = Double(((j["videoDetails"] as? [String: Any])?["lengthSeconds"] as? String) ?? ""), len > MAX_DOWNLOAD_SECONDS {
            throw DLError.tooLong
        }
        let formats = ((j["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [[String: Any]]) ?? []
        for itag in [140, 139] {
            if let f = formats.first(where: { ($0["itag"] as? Int) == itag }), let s = f["url"] as? String, let u = URL(string: s) {
                return (u, Int((f["contentLength"] as? String) ?? "") ?? 0)
            }
        }
        throw DLError.noAudio("")
    }

    /** downloads in 4 MB pieces (one long request gets throttled), writes atomically; returns the size */
    func download(_ videoId: String, to dest: URL, progress: @escaping (Double) -> Void) async throws -> Int {
        let (url, size) = try await audioURL(videoId)
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".\(videoId).part")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let h = try FileHandle(forWritingTo: tmp)
        defer { try? h.close() }
        let chunk = 4 << 20
        var got = 0
        let total = size > 0 ? size : Int.max
        while got < total {
            let end = min(total, got + chunk) - 1
            var comp = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            comp.queryItems = (comp.queryItems ?? []) + [URLQueryItem(name: "range", value: "\(got)-\(end)")]
            var req = URLRequest(url: comp.url!)
            req.setValue(UA, forHTTPHeaderField: "user-agent")
            var tries = 0
            var piece = Data()
            while true {
                do {
                    let (d, r) = try await session.data(for: req)
                    let c = (r as? HTTPURLResponse)?.statusCode ?? 0
                    if c != 200 && c != 206 { throw DLError.http(c) }
                    piece = d
                    break
                } catch {
                    tries += 1
                    if tries >= 3 { throw error }
                    try await Task.sleep(nanoseconds: 700_000_000)
                }
            }
            if piece.isEmpty { break }
            try h.write(contentsOf: piece)
            got += piece.count
            if size > 0 { progress(Double(got) / Double(size)) }
            if size <= 0 && piece.count < chunk { break }
        }
        try h.close()
        if size > 0 && got < size { throw DLError.noAudio("") }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return got
    }
}
