import Foundation

// Data model – mirrors src/types.ts of the desktop app so the JSON shapes stay compatible.

struct Track: Codable, Identifiable, Hashable {
    var id: String          // YouTube video id
    var title: String
    var artist: String
    var channelId: String?
    var duration: Double    // seconds (0 = unknown)
    var thumb: String?
}

struct YtPlaylistRef: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var owner: String
    var thumb: String
    var count: String?
}

struct ArtistRef: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var thumb: String
    var subs: String?
}

struct SearchResult {
    var tracks: [Track] = []
    var playlists: [YtPlaylistRef] = []
    var artists: [ArtistRef] = []
}

struct YtPlaylist {
    var id: String
    var title: String
    var owner: String
    var thumb: String
    var tracks: [Track]
}

struct ArtistPage {
    var id: String
    var name: String
    var avatar: String
    var banner: String
    var subs: String
    var tracks: [Track]
    var playlists: [YtPlaylistRef]
}

struct Lyrics {
    var synced: String?
    var plain: String?
    var source: String
    var match: String
    /** length of the audio the synced lyrics were made on (s) */
    var length: Double? = nil
}

enum PlayMode: String, Codable, CaseIterable, Identifiable {
    case normal, slowed, speed
    var id: String { rawValue }
}

enum RepeatMode: String, Codable {
    case off, all, one
}

enum ThemeName: String, Codable, CaseIterable, Identifiable {
    case deep, oled, space
    var id: String { rawValue }
}

enum LanguageSetting: String, Codable, CaseIterable, Identifiable {
    case auto, de, en
    var id: String { rawValue }
}

struct Playlist: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var tracks: [Track]
    var createdAt: Double
    var updatedAt: Double
    /** imported playlist: where it came from (for "update") */
    var source: PlaylistSource? = nil
}

struct PlaylistSource: Codable, Hashable {
    var url: String
    var kind: String          // spotify | youtube
    /** source items already handled (so an update only adds new songs) */
    var seen: [String] = []
    /** songs that could not be found on YouTube */
    var missing: [String] = []
}

struct HistoryEntry: Codable, Hashable {
    var track: Track
    var at: Double
}

struct GameBest: Codable, Hashable {
    var p: Double
    var a: Double
    /** keys mode: the highest score */
    var s: Int? = nil
}

/** every run of the lyrics game counted together (desktop gameTotals) */
struct GameTotals: Codable, Hashable {
    var runs = 0
    var done = 0
    var judged = 0
    var points = 0
}

struct Settings: Codable, Equatable {
    var mode: PlayMode = .normal
    var accent: String = "auto"          // "#ffffff" white, "#000000" black, "auto" = derived from the cover
    var theme: ThemeName = .deep
    var autoplay: Bool = true
    var shuffle: Bool = false
    var repeatMode: RepeatMode = .off
    var slowedRate: Double = 0.85
    var speedRate: Double = 1.2
    /** reverb amount of Slowed + Reverb (desktop: 30 %) – 0 turns the reverb off */
    var reverb: Double = 0.3
    var showVideo: Bool = true
    var language: LanguageSetting = .auto
    /** lyrics cinema mode (like the desktop): the lyrics tab gets a button for full-screen live lyrics */
    var lyricsCinema: Bool = true
    /** how strongly the background glow pulses (0 = calm, 100 = strongest; 50 = the original look) */
    var bgReact: Double = 50
    /** Pro: AI transition between downloaded songs (tempo matched, on the beat – like the desktop) */
    var aiTransition: Bool = true
    /** Pro: which AI transition runs – 2 (strategy mix), 3 (song maps: phrase blend, filter blend, vocal handover) or 4 (3 with flowing handovers) */
    var transitionVersion: Int = 4
    /** 4.0: "mix" (dynamic: blend or flowing handover) or "blend" ("cut" of the first 4.0 counts as "mix") */
    var transitionCold: String = "mix"
    /** 4.0 was offered once: who was on 3.0 moved up */
    var tv4: Bool = true
    /** Pro: 8D audio on downloaded songs */
    var eightD: Bool = false
    /** Pro: distortion on downloaded songs (tap the button) and how much (long press, 0.05 … 1) */
    var distortion: Bool = false
    var distAmount: Double = 0.4
    /** one player on the lock screen: the Live Activity (mode, 8D, BP) instead of Apple's player next to it */
    var onePlayer: Bool = true
    /** Low Performance Mode: background effects at 24 fps instead of 60 (saves battery on older iPhones) */
    var lowPerf: Bool = false
    /** lyrics game: "classic" (tap the words) | "keys" (four keys, the words fall down onto them) */
    var gameMode: String = "classic"
    /** beat mode: how much later the sound arrives than the phone reports (ms) */
    var gameOffset: Int = 0
    /** desktop colour design (polar, flamingo, crimson, forest, stars) – nil = the normal look */
    var design: String? = nil
    /** Pro: searched songs (not in a playlist / favourites) are deleted 12 hours after they were last played */
    var autoCleanSearched: Bool = true
    /** Pro: Intelligent Mixing Engine – adaptive EQ per song */
    var smartEq: Bool = true
    /** Pro: AI Enhance on downloaded songs (the desktop's engine) – Lite ("realtime") or Ultra, strength 0…100 */
    var enhance: Bool = false
    var enhMode: String = "realtime"
    var enhStrength: Double = 60
    /** Ultra Max: drop boost, punch, de-esser, saturation, concert hall (desktop ultraMax) */
    var ultraMax: Bool = false
    /** Pro: a riser climbs into the AI transition and stops when the new song takes over */
    var riser: Bool = true
    /** hearing profiles, one per pair of headphones (key = the device's id) */
    var hearing: [String: HearingProfile] = [:]
    var hearingOn: Bool = true
    var hearingStrength: Double = 1
    /** lyrics game difficulty: easy | normal | nightcore | extreme */
    var gameDiff: String = "normal"
    /** lyrics game: best run per song + difficulty (key "id:diff"), p = progress 0...1, a = accuracy */
    var gameBest: [String: GameBest] = [:]
    /** lyrics game: the songs played (so the statistics can show them later), all runs counted, the song ranks */
    var gameTracks: [String: Track] = [:]
    var gameTotals = GameTotals()
    var gameRank: [String: String] = [:]

    init() {}

    // tolerant decoding: unknown / missing keys fall back to the defaults
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        mode = (try? c.decodeIfPresent(PlayMode.self, forKey: .mode)) ?? d.mode
        accent = (try? c.decodeIfPresent(String.self, forKey: .accent)) ?? d.accent
        theme = (try? c.decodeIfPresent(ThemeName.self, forKey: .theme)) ?? d.theme
        autoplay = (try? c.decodeIfPresent(Bool.self, forKey: .autoplay)) ?? d.autoplay
        shuffle = (try? c.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? d.shuffle
        repeatMode = (try? c.decodeIfPresent(RepeatMode.self, forKey: .repeatMode)) ?? d.repeatMode
        slowedRate = (try? c.decodeIfPresent(Double.self, forKey: .slowedRate)) ?? d.slowedRate
        speedRate = (try? c.decodeIfPresent(Double.self, forKey: .speedRate)) ?? d.speedRate
        reverb = (try? c.decodeIfPresent(Double.self, forKey: .reverb)) ?? d.reverb
        showVideo = (try? c.decodeIfPresent(Bool.self, forKey: .showVideo)) ?? d.showVideo
        language = (try? c.decodeIfPresent(LanguageSetting.self, forKey: .language)) ?? d.language
        lyricsCinema = (try? c.decodeIfPresent(Bool.self, forKey: .lyricsCinema)) ?? d.lyricsCinema
        bgReact = (try? c.decodeIfPresent(Double.self, forKey: .bgReact)) ?? d.bgReact
        aiTransition = (try? c.decodeIfPresent(Bool.self, forKey: .aiTransition)) ?? d.aiTransition
        transitionVersion = (try? c.decodeIfPresent(Int.self, forKey: .transitionVersion)) ?? d.transitionVersion
        transitionCold = (try? c.decodeIfPresent(String.self, forKey: .transitionCold)) ?? d.transitionCold
        tv4 = true
        if ((try? c.decodeIfPresent(Bool.self, forKey: .tv4)) ?? false) == false, transitionVersion == 3 { transitionVersion = 4 }
        eightD = (try? c.decodeIfPresent(Bool.self, forKey: .eightD)) ?? d.eightD
        distortion = (try? c.decodeIfPresent(Bool.self, forKey: .distortion)) ?? d.distortion
        distAmount = (try? c.decodeIfPresent(Double.self, forKey: .distAmount)) ?? d.distAmount
        onePlayer = (try? c.decodeIfPresent(Bool.self, forKey: .onePlayer)) ?? d.onePlayer
        lowPerf = (try? c.decodeIfPresent(Bool.self, forKey: .lowPerf)) ?? d.lowPerf
        gameOffset = (try? c.decodeIfPresent(Int.self, forKey: .gameOffset)) ?? d.gameOffset
        gameMode = (try? c.decodeIfPresent(String.self, forKey: .gameMode)) ?? d.gameMode
        design = (try? c.decodeIfPresent(String.self, forKey: .design)) ?? d.design
        autoCleanSearched = (try? c.decodeIfPresent(Bool.self, forKey: .autoCleanSearched)) ?? d.autoCleanSearched
        smartEq = (try? c.decodeIfPresent(Bool.self, forKey: .smartEq)) ?? d.smartEq
        enhance = (try? c.decodeIfPresent(Bool.self, forKey: .enhance)) ?? d.enhance
        enhMode = (try? c.decodeIfPresent(String.self, forKey: .enhMode)) ?? d.enhMode
        enhStrength = (try? c.decodeIfPresent(Double.self, forKey: .enhStrength)) ?? d.enhStrength
        ultraMax = (try? c.decodeIfPresent(Bool.self, forKey: .ultraMax)) ?? d.ultraMax
        riser = (try? c.decodeIfPresent(Bool.self, forKey: .riser)) ?? d.riser
        hearing = (try? c.decodeIfPresent([String: HearingProfile].self, forKey: .hearing)) ?? d.hearing
        hearingOn = (try? c.decodeIfPresent(Bool.self, forKey: .hearingOn)) ?? d.hearingOn
        hearingStrength = (try? c.decodeIfPresent(Double.self, forKey: .hearingStrength)) ?? d.hearingStrength
        gameDiff = (try? c.decodeIfPresent(String.self, forKey: .gameDiff)) ?? d.gameDiff
        gameBest = (try? c.decodeIfPresent([String: GameBest].self, forKey: .gameBest)) ?? d.gameBest
        gameTracks = (try? c.decodeIfPresent([String: Track].self, forKey: .gameTracks)) ?? d.gameTracks
        gameTotals = (try? c.decodeIfPresent(GameTotals.self, forKey: .gameTotals)) ?? d.gameTotals
        gameRank = (try? c.decodeIfPresent([String: String].self, forKey: .gameRank)) ?? d.gameRank
    }
}

let RATE_RANGE: [PlayMode: ClosedRange<Double>] = [.slowed: 0.75...0.9, .speed: 1.1...1.4]

/** Everything that is saved between app starts. */
struct PersistedState: Codable {
    /** 3 = black & white redesign (accent: white / black / auto) · 4 = desktop look, accent from the cover by default */
    var v: Int = 4
    var settings: Settings = Settings()
    var favorites: [Track] = []
    var playlists: [Playlist] = []
    var history: [HistoryEntry] = []
    var queue: [Track] = []
    var index: Int = -1
    var unshuffled: [Track]? = nil
    var position: Double = 0
    var recentSearches: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = (try? c.decodeIfPresent(Int.self, forKey: .v)) ?? 1
        settings = (try? c.decodeIfPresent(Settings.self, forKey: .settings)) ?? Settings()
        favorites = (try? c.decodeIfPresent([Track].self, forKey: .favorites)) ?? []
        playlists = (try? c.decodeIfPresent([Playlist].self, forKey: .playlists)) ?? []
        history = (try? c.decodeIfPresent([HistoryEntry].self, forKey: .history)) ?? []
        queue = (try? c.decodeIfPresent([Track].self, forKey: .queue)) ?? []
        index = (try? c.decodeIfPresent(Int.self, forKey: .index)) ?? -1
        unshuffled = (try? c.decodeIfPresent([Track].self, forKey: .unshuffled)) ?? nil
        position = (try? c.decodeIfPresent(Double.self, forKey: .position)) ?? 0
        recentSearches = (try? c.decodeIfPresent([String].self, forKey: .recentSearches)) ?? []
    }
}

// MARK: - helpers

func uid() -> String {
    let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    return String((0..<10).map { _ in chars.randomElement()! })
}

func fmtTime(_ s: Double) -> String {
    var t = s
    if !t.isFinite || t < 0 { t = 0 }
    let total = Int(t)
    let h = total / 3600
    let m = (total % 3600) / 60
    let sec = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

/** longer than this is no song but an hour-long mix or a whole playlist in one video – such videos show up nowhere */
let MAX_SONG: Double = 12 * 60
func isSong(_ t: Track) -> Bool { t.duration <= MAX_SONG }

func coverURL(_ id: String, big: Bool = false) -> URL? {
    // mqdefault is 16:9 without black bars; hqdefault is sharper but letterboxed (4:3)
    URL(string: "https://i.ytimg.com/vi/\(id)/\(big ? "hqdefault" : "mqdefault").jpg")
}

/** 1280 × 720; not every video has it */
func coverURLMax(_ id: String) -> URL? { URL(string: "https://i.ytimg.com/vi/\(id)/maxresdefault.jpg") }

func ytWatchURL(_ id: String) -> URL {
    URL(string: "https://www.youtube.com/watch?v=\(id)")!
}

extension String {
    /** regex replace (case-insensitive by default) */
    func re(_ pattern: String, _ template: String, caseInsensitive: Bool = true) -> String {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return self }
        return rx.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template)
    }

    func matches(_ pattern: String, caseInsensitive: Bool = true) -> Bool {
        range(of: pattern, options: caseInsensitive ? [.regularExpression, .caseInsensitive] : [.regularExpression]) != nil
    }

    /** capture groups of the first match (index 0 = whole match) */
    func groups(_ pattern: String) -> [String]? {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = rx.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            guard let r = Range(m.range(at: i), in: self) else { return "" }
            return String(self[r])
        }
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/** "Artist - Song (Official Video)" → (title: "Song", artist: "Artist") – port of prettify() */
func prettify(_ t: Track) -> (title: String, artist: String) {
    var artist = t.artist.re("\\s*-\\s*Topic$", "").re("VEVO$", "").trimmed
    var title = t.title
        .re("\\s*[\\[(](?:[^\\])]*?\\b(official|video|audio|lyrics?|visuali[sz]er|mv|hd|4k|clip|remaster(ed)?)\\b[^\\])]*)[\\])]", "")
        .re("\\s*[|｜].*$", "")
        .re("\\s{2,}", " ")
        .trimmed
    if let g = title.groups("^(.+?)\\s+[-–—]\\s+(.+)$") {
        let a = g[1].trimmed
        let firstWord = artist.lowercased().split(separator: " ").first.map(String.init) ?? ""
        if artist.isEmpty || a.lowercased().contains(firstWord) || artist.count < 2 || artist.matches("records|music|official") || a.count < 40 {
            artist = a
            title = g[2].trimmed
        }
    }
    return (title.isEmpty ? t.title : title, artist.isEmpty ? L("Unbekannt") : artist)
}

/** parse a pasted YouTube link (video and / or playlist) */
func parseYouTubeURL(_ s: String) -> (video: String?, list: String?)? {
    guard let u = URLComponents(string: s.trimmed), let host = u.host?.lowercased(),
          host.hasSuffix("youtube.com") || host.hasSuffix("youtu.be") else { return nil }
    let list = u.queryItems?.first(where: { $0.name == "list" })?.value
    var video = u.queryItems?.first(where: { $0.name == "v" })?.value
    if host.hasSuffix("youtu.be") {
        let p = String(u.path.dropFirst())
        video = p.isEmpty ? nil : p
    }
    if let g = u.path.groups("^/(?:shorts|embed|live)/([\\w-]{11})") { video = g[1] }
    if video == nil && list == nil { return nil }
    return (video, list)
}

func shuffled<T>(_ a: [T]) -> [T] { a.shuffled() }
