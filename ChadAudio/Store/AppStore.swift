import Foundation
import SwiftUI

// App state + actions – port of src/store.ts (queue, transport, library, settings, persistence).

struct Toast: Identifiable, Equatable {
    enum Kind { case info, error, success }
    let id = UUID()
    let text: String
    let kind: Kind
}

struct PromptState: Identifiable {
    let id = UUID()
    var title: String
    var placeholder: String
    var initial: String = ""
    var confirm: String
    var onSubmit: (String) -> Void
}

struct MixFxState: Equatable {
    let id: Int
    let bpm: Double
    let len: Double
    let start: Date
    var swapAt: Date? = nil
}

struct ConfirmState: Identifiable {
    let id = UUID()
    var title: String
    var text: String
    var confirm: String
    var danger: Bool = false
    var onConfirm: () -> Void
}

enum AppTab: Hashable { case home, search, discover, library, games, settings }

enum Route: Hashable {
    case artist(id: String, title: String)
    case collection(id: String, title: String)
    case playlist(id: String)
    case genre(id: String)
    case favorites
    case recent
    case daily
    case settings(SettingsPage)
}

@MainActor
final class PlaybackClock: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0
}

@MainActor
final class AppStore: ObservableObject {
    // persisted
    @Published var settings = Settings() { didSet { if settings != oldValue { settingsChanged(oldValue) } } }
    @Published var favorites: [Track] = [] { didSet { scheduleSave() } }
    @Published var playlists: [Playlist] = [] { didSet { scheduleSave() } }
    @Published var history: [HistoryEntry] = [] { didSet { scheduleSave() } }
    @Published var queue: [Track] = [] { didSet { scheduleSave() } }
    @Published var index: Int = -1 { didSet { if index != oldValue { scheduleSave(); trackChanged() } } }
    @Published var recentSearches: [String] = [] { didSet { scheduleSave() } }
    var unshuffled: [Track]? = nil

    // playback
    @Published var playing = false
    @Published var buffering = false
    /// position/duration tick every 0.5 s – they live in their own object so only the progress bars
    /// and lyrics re-render, not every view that observes the store
    let clock = PlaybackClock()
    var position: Double { get { clock.position } set { if clock.position != newValue { clock.position = newValue } } }
    var duration: Double { get { clock.duration } set { if clock.duration != newValue { clock.duration = newValue } } }
    @Published var autoplayLoading = false

    // ui
    @Published var accent: [Double] = [255, 255, 255]
    @Published var toasts: [Toast] = []
    @Published var unplayable: Set<String> = []
    @Published var nowPlayingOpen = false
    @Published var videoRect: CGRect = .zero
    @Published var tab: AppTab = .home
    @Published var paths: [AppTab: [Route]] = [:]
    @Published var prompt: PromptState? = nil
    @Published var confirm: ConfirmState? = nil
    @Published var sheet: SheetKind? = nil
    /** playlists being imported right now (id → progress) */
    @Published var porting: [String: PortProgress] = [:]
    /** AI transition running right now (drives the liquid-glass mix animation) */
    @Published var mixFx: MixFxState? = nil
    /** the cover's own colour (also when the accent is white / black) - the background glow uses it */
    @Published var coverRGB: [Double]? = nil
    /** AI Enhance: how sure and steady it is right now (0–100, nil = off / still analysing) */
    @Published var enhLock: Int? = nil
    /** lyrics game open: no AI transition, and at the song end the next song waits until the game closes */
    var gameHold = false
    /** the song ran out while the game held it */
    var gameEnded = false
    private var mixSeq = 0

    func mixStarted(bpm: Double, len: Double) {
        mixSeq += 1
        withAnimation(.easeOut(duration: 0.6)) {
            mixFx = MixFxState(id: mixSeq, bpm: bpm > 0 ? bpm : 80, len: max(4, len), start: Date())
        }
    }
    func mixSwapped() {
        guard var m = mixFx else { return }
        m.swapAt = Date()
        mixFx = m
        Haptics.soft()
    }
    func mixEnded() {
        guard mixFx != nil else { return }
        withAnimation(.easeOut(duration: 0.9)) { mixFx = nil }
    }

    enum SheetKind: String, Identifiable { case queue, lyrics; var id: String { rawValue } }

    let engine = PlayerEngine()
    /** Pro: downloaded songs play here (effects, 8D, AI transition) */
    let local = LocalEngine()
    let nowPlaying = NowPlayingCenter()
    /** the current song plays from the downloaded file (not the YouTube player) */
    @Published private(set) var isLocal = false
    /** a song YouTube refused to embed – it starts as soon as its download is done */
    private var awaitingDownload: String?

    private var resumeAt: Double = 0
    private var saveTask: Task<Void, Never>? = nil
    private var lastSavedPos: Double = 0
    private var historyPushedFor = ""
    private var lastNowPlayingUpdate = Date.distantPast

    var current: Track? { index >= 0 && index < queue.count ? queue[index] : nil }
    /** accent as a fill (white / black / cover colour) */
    var accentColor: Color { Color(rgb: accent) }
    private var accentLuma: Double {
        guard accent.count >= 3 else { return 1 }
        return (0.2126 * accent[0] + 0.7152 * accent[1] + 0.0722 * accent[2]) / 255
    }
    /** accent for text, icons, progress and glows – never invisible on the dark UI (black → white) */
    /// like --accent-ink on the desktop: the colour lifted towards white so it stays readable on frosted glass
    var accentInk: Color {
        if accentLuma < 0.3 { return .white }
        let c = accent.count >= 3 ? accent : [255, 255, 255]
        return Color(rgb: c.map { $0 * 0.55 + 255 * 0.45 })
    }
    /** second accent (hue-shifted, like --accent-2) for gradients and the ambient nebula */
    var accent2Color: Color { Color(rgb: design?.b ?? accent2(accent)) }
    /** background reaction colours: the design's colour, else the cover's (never plain white) */
    var glowRGB: (a: [Double], b: [Double]) {
        if let d = design {
            if d.id == "stars" { return ([150, 140, 255], [90, 120, 255]) }
            return (d.a, zip(d.a, d.deep).map { $0 * 0.72 + $1 * 0.28 })
        }
        var c = coverRGB ?? accent
        if c.count < 3 { c = [140, 150, 255] }
        // too grey: there is no colour to glow in
        let mx = max(c[0], c[1], c[2]), mn = min(c[0], c[1], c[2])
        if mx - mn < 18 { c = [110, 120, 255] }
        return (vivid(c), vivid(accent2(c)))
    }
    var glowA: Color { Color(rgb: glowRGB.a) }
    var glowB: Color { Color(rgb: glowRGB.b) }
    /** third colour (like the desktop's --accent-3): the cover colour turned the other way round the wheel */
    var glowC: Color { Color(rgb: vivid(hueShift(glowRGB.a, -48)).map { $0 * 0.82 + 255 * 0.18 }) }
    /** Auto accent without a design: several contrasting colours in the backdrop and the panels (desktop data-multi) */
    var multiColor: Bool { settings.accent == "auto" && design == nil }
    /** the current song's exact position (the file engine's own clock; the web player's last report) */
    var livePosition: Double { isLocal ? local.position : position }
    /** the active desktop design (Polar, Flamingo, Crimson, Forest, Stars) */
    var design: Design? { designById(settings.design) }
    /** desktop look: covers and backdrop in colour when the accent follows the cover (or a design), monochrome otherwise */
    var colorful: Bool { settings.accent == "auto" || design != nil }
    var coverSaturation: Double { colorful ? 1 : 0 }
    /** text / icon colour on top of an accent fill */
    var onAccent: Color { accentLuma > 0.6 ? .black : .white }
    /** black accent: filled elements get a white rim so they stay visible */
    var accentIsDark: Bool { accentLuma < 0.3 }

    /** UI language: 'auto' = German when the iPhone region is Austria / Germany, English elsewhere */
    var lang: AppLang {
        switch settings.language {
        case .auto: return Lang.system
        case .de: return .de
        case .en: return .en
        }
    }

    var fxConfig: FxConfig {
        switch settings.mode {
        case .normal: return FxConfig(rate: 1, pitch: true, wet: 0)
        // no reverb: on iPhone YouTube streams HLS, and WebKit gives Web Audio no access to HLS audio
        // (WebKit bug 180696) – the reverb chain stayed silent, so it is switched off instead of faked
        case .slowed: return FxConfig(rate: settings.slowedRate, pitch: false, wet: 0)
        case .speed: return FxConfig(rate: settings.speedRate, pitch: false, wet: 0)
        }
    }

    /** reverb of the downloaded-file engine: Slowed + Reverb uses the reverb setting (desktop: 30 %) */
    var localWet: Double { settings.mode == .slowed ? settings.reverb : 0 }

    func applyEnhance() {
        local.setEnhance(on: settings.enhance, ultra: settings.enhMode != "realtime", max: settings.ultraMax, strength: settings.enhStrength / 100)
    }

    private func applyLocalFx() {
        local.setMode(rate: fxConfig.rate, reverb: localWet)
        local.set8D(settings.eightD)
        local.setDistortion(settings.distortion)
    }

    /** the hearing profile of the headphones that play right now (none for the speaker or other headphones) */
    func applyHearing() {
        let p = HearRoute.current.flatMap { settings.hearing[$0.id] }
        local.setHearing(settings.hearingOn ? p?.curve(strength: settings.hearingStrength) : nil)
    }
    /** fine tuning: listen to a candidate */
    func previewHearing(_ p: HearingProfile) { local.setHearing(p.curve(strength: settings.hearingStrength)) }

    init() {
        load()
        Lang.current = lang
        engine.store = self
        local.store = self
        nowPlaying.setup(self)
        engine.setFx(fxConfig)
        applyLocalFx()
        applyHearing()
        applyEnhance()
        FrameRate.shared.low = settings.lowPerf
        Downloads.shared.onFinished = { [weak self] id in self?.downloadFinished(id) }
        Downloads.shared.onFailed = { [weak self] id in self?.downloadFailed(id) }
        if let cur = current {
            startTrack(cur, autoplay: false, at: resumeAt)
            position = resumeAt
            duration = cur.duration
            updateAccent()
        }
        // searched songs: deleted 12 hours after they were last played (shortly after start, then hourly)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            while true {
                guard let self else { return }
                self.cleanSearched()
                try? await Task.sleep(nanoseconds: 3600 * 1_000_000_000)
            }
        }
        // persist the playback position every few seconds
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                if abs(self.position - self.lastSavedPos) >= 5 { self.lastSavedPos = self.position; self.saveNow() }
            }
        }
    }

    // MARK: navigation

    func open(_ r: Route) {
        nowPlayingOpen = false
        sheet = nil
        var p = paths[tab] ?? []
        if p.last == r { return }
        p.append(r)
        paths[tab] = p
    }

    func pathBinding(_ t: AppTab) -> Binding<[Route]> {
        Binding(get: { self.paths[t] ?? [] }, set: { self.paths[t] = $0 })
    }

    // MARK: queue / transport

    func playList(_ tracks: [Track], start: Int = 0) {
        guard !tracks.isEmpty else { return }
        Haptics.soft()
        let s = max(0, min(start, tracks.count - 1))
        if settings.shuffle {
            let first = tracks[s]
            var rest = tracks
            rest.remove(at: s)
            unshuffled = tracks
            queue = [first] + rest.shuffled()
            playAt(0)
        } else {
            unshuffled = nil
            queue = tracks
            playAt(s)
        }
    }

    func playAt(_ i: Int, autoplay: Bool = true) {
        guard i >= 0, i < queue.count else { return }
        let t = queue[i]
        let same = i == index
        index = i
        position = 0
        duration = t.duration
        buffering = true
        resumeAt = 0
        startTrack(t, autoplay: autoplay, at: 0)
        if same { trackChanged() }
    }

    /** downloaded → own engine (effects); otherwise the YouTube player plays while the download runs */
    private func startTrack(_ t: Track, autoplay: Bool, at: Double) {
        awaitingDownload = nil
        if let url = Downloads.shared.localURL(t.id), local.load(t, url: url, at: at, autoplay: autoplay) {
            setLocal(true)
            Downloads.shared.ensure(t) // marks it as recently used
            buffering = false
        } else {
            setLocal(false)
            engine.load(t, autoplay: autoplay, startAt: at)
            Downloads.shared.ensure(t, urgent: true)
        }
        prefetch()
    }

    private func setLocal(_ on: Bool) {
        if on {
            if !isLocal { isLocal = true }
            engine.suspend()
            // the engine reported its state before the flag was set – take it over now
            localState(playing: local.playing)
        } else {
            if isLocal { isLocal = false }
            local.stop()
        }
    }

    /** the next songs are saved ahead, so they start from the file (and the AI transition can mix them) */
    private func prefetch() {
        guard index >= 0 else { return }
        var n = 0
        var i = index + 1
        if AudioFetcher.shared.botBlocked { return }
        while n < 1 && i < queue.count {
            if !unplayable.contains(queue[i].id) { Downloads.shared.ensure(queue[i]); n += 1 }
            i += 1
        }
    }

    /** a download is done: if it is the song that plays right now, switch to the file at the exact second */
    private func downloadFinished(_ id: String) {
        guard let cur = current, cur.id == id, !isLocal, let url = Downloads.shared.localURL(id) else { return }
        if awaitingDownload == id {
            // YouTube would not play it embedded – the file can
            awaitingDownload = nil
            unplayable.remove(id)
            if local.load(cur, url: url, at: 0, autoplay: true) { setLocal(true) }
            return
        }
        engine.currentTime { [weak self] pos, audible in
            guard let self, self.current?.id == id, !self.isLocal else { return }
            let at = pos >= 0 ? pos : self.position
            // a few ms ahead: the web player keeps going while the file engine starts
            if self.local.load(cur, url: url, at: audible ? at + 0.05 : at, autoplay: audible, fadeIn: audible ? 0.12 : 0) {
                self.setLocal(true)
                self.buffering = false
                if !audible { self.position = at }
            }
        }
    }

    /** YouTube flagged this connection: stop, say so once, don't skip or mark songs */
    private var botWallAt = Date.distantPast
    private var botToastAt = Date.distantPast
    func botWall() {
        botWallAt = Date()
        AudioFetcher.shared.markBot()
        guard !isLocal else { return }
        awaitingDownload = nil
        buffering = false
        if playing { pauseIt() }
        if Date().timeIntervalSince(botToastAt) > 60 {
            botToastAt = Date()
            toast(L("YouTube blockiert gerade dieses Netz (Bot-Schutz). Wechsle zu mobilen Daten oder warte etwas."), .error)
        }
    }
    private var walled: Bool { Date().timeIntervalSince(botWallAt) < 10 || AudioFetcher.shared.botBlocked }

    private func downloadFailed(_ id: String) {
        guard awaitingDownload == id, current?.id == id else { return }
        if AudioFetcher.shared.botBlocked { botWall(); return }
        awaitingDownload = nil
        let why = current.map { Downloads.shared.isTooLong($0) } == true ? L("Länger als 10 Minuten – wird nicht gespeichert") : L("Dieses Video darf nicht eingebettet werden")
        toast(why + " – " + L("nächster Song"), .error)
        Task { await next(auto: true) }
    }

    /** deletes downloaded songs that were only searched and haven't been played for 12 hours –
        songs in playlists, favourites and the songs around the current one stay */
    func cleanSearched() {
        guard settings.autoCleanSearched else { return }
        var keep = libraryIds
        if index >= 0 { for i in max(0, index - 1)..<min(queue.count, index + 4) { keep.insert(queue[i].id) } }
        Downloads.shared.cleanSearched(keep: keep)
    }

    /** songs in playlists and favourites */
    private var libraryIds: Set<String> {
        var ids = Set(favorites.map(\.id))
        for p in playlists { for t in p.tracks { ids.insert(t.id) } }
        return ids
    }

    /** saved songs the settings button removes: all but playlists, favourites, the playing song and the next one */
    var searchedSaved: [DownloadedTrack] {
        var keep = libraryIds
        if let c = current { keep.insert(c.id) }
        if let n = peekNext() { keep.insert(n.id) }
        return Downloads.shared.saved(except: keep)
    }

    func deleteSearched() {
        Downloads.shared.remove(searchedSaved.map(\.track))
    }

    /** the song after the current one (what the AI transition mixes into) */
    func peekNext() -> Track? {
        if settings.repeatMode == .one { return nil }
        if index + 1 < queue.count { return queue[index + 1] }
        if settings.repeatMode == .all && !queue.isEmpty { return queue[0] }
        return nil
    }

    // MARK: local engine callbacks

    func localState(playing p: Bool) {
        guard isLocal else { return }
        playing = p
        buffering = false
        if p, let cur = current, historyPushedFor != cur.id { historyPushedFor = cur.id; pushHistory(cur) }
        nowPlaying.update()
    }

    func localTime(_ pos: Double, _ dur: Double) {
        guard isLocal else { return }
        engineTimeCommon(pos, dur)
    }

    func localEnded() {
        guard isLocal else { return }
        playing = false
        Task { await next(auto: true) }
    }

    /** the AI transition reached its swap point: the next song is now the current one (without reloading) */
    func transitionCommitted(to t: Track) {
        var i = -1
        if index + 1 < queue.count && queue[index + 1].id == t.id { i = index + 1 }
        else if let j = queue.indices.first(where: { $0 > index && queue[$0].id == t.id }) {
            // a song was queued while the transition was running: it stays up next instead of being skipped
            let moved = queue.remove(at: j)
            queue.insert(moved, at: index + 1)
            i = index + 1
        }
        else if let j = queue.firstIndex(where: { $0.id == t.id }) { i = j }
        else { queue.insert(t, at: index + 1); i = index + 1 }
        index = i
        resumeAt = 0
        duration = local.duration > 0 ? local.duration : t.duration
        position = local.position
        historyPushedFor = t.id
        pushHistory(t)
        Downloads.shared.ensure(t)
        prefetch()
        nowPlaying.update()
    }

    func playNext(_ t: Track) {
        guard index >= 0 else { playList([t]); return }
        queue.insert(t, at: index + 1)
        Haptics.soft()
        toast(L("„{title}“ wird als Nächstes gespielt", ["title": String(t.title.prefix(40))]), .success)
    }

    /** queued songs go to the top of the queue: they play right after the current song */
    func addToQueue(_ list: [Track]) {
        guard index >= 0 else { playList(list); return }
        queue.insert(contentsOf: list, at: index + 1)
        prefetch()
        Haptics.soft()
        toast(list.count == 1 ? L("Zur Warteschlange hinzugefügt") : L("{n} Songs zur Warteschlange hinzugefügt", ["n": list.count]), .success)
    }

    func removeFromQueue(_ i: Int) {
        guard i != index, i >= 0, i < queue.count else { return }
        queue.remove(at: i)
        if i < index { index -= 1 }
    }

    func moveUpcoming(from: IndexSet, to: Int) {
        var up = Array(queue.suffix(from: index + 1))
        up.move(fromOffsets: from, toOffset: to)
        queue = Array(queue.prefix(index + 1)) + up
    }

    func removeUpcoming(at offsets: IndexSet) {
        var up = Array(queue.suffix(from: index + 1))
        up.remove(atOffsets: offsets)
        queue = Array(queue.prefix(index + 1)) + up
    }

    func clearUpcoming() {
        queue = Array(queue.prefix(index + 1))
        unshuffled = nil
    }

    func next(auto: Bool = false) async {
        // the lyrics game holds the song: it moves on when the game is closed
        if auto && gameHold { gameEnded = true; playing = false; return }
        if auto && settings.repeatMode == .one {
            if isLocal { local.seek(0); local.play() } else { engine.seek(0); engine.play() }
            return
        }
        if !auto { Haptics.soft() }
        // skipped while the AI transition already brings the next song in: it simply takes over now (no restart)
        if !auto && isLocal && local.hurryTransition() { return }
        if index + 1 < queue.count { playAt(index + 1); return }
        if settings.repeatMode == .all && !queue.isEmpty { playAt(0); return }
        if settings.autoplay, current != nil, !autoplayLoading {
            let at = queue.count
            if await extendAutoplay(), at < queue.count { playAt(at) } else { pauseIt() }
            return
        }
        if !auto { toast(L("Ende der Warteschlange")) } else { pauseIt() }
    }

    @discardableResult
    func extendAutoplay() async -> Bool {
        guard let cur = current, !autoplayLoading else { return false }
        autoplayLoading = true
        defer { autoplayLoading = false }
        do {
            let r = try await YouTubeAPI.shared.related(cur.id)
            let recent = Set(queue.map(\.id) + history.prefix(60).map(\.track.id))
            let fresh = Array(r.filter { !recent.contains($0.id) && !unplayable.contains($0.id) }.prefix(12))
            if fresh.isEmpty { throw YTError.other(L("Keine passenden Songs gefunden")) }
            queue += fresh
            return true
        } catch {
            toast("Autoplay: " + error.localizedDescription, .error)
            return false
        }
    }

    func prev() {
        Haptics.soft()
        if position > 3 || index <= 0 {
            seek(0)
            return
        }
        playAt(index - 1)
    }

    func toggle() {
        guard index >= 0, !queue.isEmpty else { return }
        Haptics.tap()
        if playing { pauseIt() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        if isLocal { local.play() } else { engine.play() }
    }

    func pauseIt() {
        if isLocal { local.pause() } else { engine.pause() }
    }

    func seek(_ s: Double) {
        if isLocal { local.seek(s) } else { engine.seek(s) }
        position = s
        nowPlaying.update()
    }

    func setMode(_ m: PlayMode) {
        if settings.mode != m { Haptics.select() }
        settings.mode = m
    }

    func toggleShuffle() {
        let on = !settings.shuffle
        Haptics.select()
        settings.shuffle = on
        guard index >= 0 else { return }
        let head = Array(queue.prefix(index + 1))
        if on {
            unshuffled = queue
            queue = head + Array(queue.suffix(from: index + 1)).shuffled()
        } else if let un = unshuffled, let cur = current {
            let pos = un.firstIndex { $0.id == cur.id }
            let played = Set(head.map(\.id))
            let rest = (pos != nil ? Array(un.suffix(from: pos! + 1)) : un).filter { !played.contains($0.id) }
            let extra = queue.suffix(from: index + 1).filter { t in !un.contains { $0.id == t.id } }
            queue = head + rest + extra
            unshuffled = nil
        }
    }

    func cycleRepeat() {
        Haptics.select()
        switch settings.repeatMode {
        case .off: settings.repeatMode = .all
        case .all: settings.repeatMode = .one
        case .one: settings.repeatMode = .off
        }
    }

    func songRadio(_ t: Track) async {
        do {
            let r = try await YouTubeAPI.shared.related(t.id)
            let more = r.filter { $0.id != t.id }
            // the song that is playing just goes on, only what comes after it is new
            if current?.id == t.id { queue = [t] + more; index = 0 } else { playList([t] + more) }
        } catch {
            toast(error.localizedDescription, .error)
        }
    }

    // MARK: engine callbacks

    func engineState(_ s: Int) {
        // -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued
        if isLocal || awaitingDownload != nil { return }
        switch s {
        case 1:
            playing = true; buffering = false
            if let cur = current, historyPushedFor != cur.id { historyPushedFor = cur.id; pushHistory(cur) }
        case 2: playing = false; buffering = false
        case 3: buffering = true
        case 0:
            playing = false
            Task { await next(auto: true) }
        case 5: buffering = false; playing = false
        default: break
        }
        nowPlaying.update()
    }

    func engineTime(_ pos: Double, _ dur: Double) {
        if isLocal || awaitingDownload != nil { return }
        engineTimeCommon(pos, dur)
    }

    private func engineTimeCommon(_ pos: Double, _ dur: Double) {
        position = pos
        if dur > 0 && abs(dur - duration) > 0.5 {
            duration = dur
            if let cur = current, cur.duration == 0 { patchTrack(cur.id, duration: dur) }
        }
        if Date().timeIntervalSince(lastNowPlayingUpdate) > 4 {
            lastNowPlayingUpdate = Date()
            nowPlaying.update()
        }
    }

    func engineError(_ code: Int) {
        // the frame's wall notice can come a moment after the error
        if [101, 150, 152, 153].contains(code), !walled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.handleEngineError(code) }
            return
        }
        handleEngineError(code)
    }

    private func handleEngineError(_ code: Int) {
        guard let cur = current, !isLocal, awaitingDownload == nil else { return }
        if walled {
            if let url = Downloads.shared.localURL(cur.id), local.load(cur, url: url, at: 0, autoplay: true) { setLocal(true); return }
            botWall()
            return
        }
        // not allowed embedded: the song can still be saved and played from the file
        if [101, 150, 152, 153].contains(code) {
            if let url = Downloads.shared.localURL(cur.id), local.load(cur, url: url, at: 0, autoplay: true) {
                setLocal(true)
                return
            }
            awaitingDownload = cur.id
            buffering = true
            Downloads.shared.ensure(cur, urgent: true)
            return
        }
        unplayable.insert(cur.id)
        let msg: String
        switch code {
        case 101, 150, 152, 153: msg = L("Dieses Video darf nicht eingebettet werden")
        case 100: msg = L("Video nicht gefunden")
        default: msg = L("Wiedergabefehler ({code})", ["code": code])
        }
        toast(msg + " – " + L("nächster Song"), .error)
        Task { await next(auto: true) }
    }

    private func trackChanged() {
        updateAccent()
        nowPlaying.update()
    }

    private func updateAccent() {
        if let id = current?.id {
            Task { @MainActor in
                let c = await ColorExtractor.accent(for: id)
                if self.current?.id == id, self.coverRGB != c { withAnimation(.easeInOut(duration: 0.8)) { self.coverRGB = c } }
            }
        }
        if let d = design {
            if accent != d.a { withAnimation(.easeInOut(duration: 0.6)) { accent = d.a } }
            return
        }
        if settings.accent != "auto" {
            accent = hexToRgb(settings.accent)
            return
        }
        guard let id = current?.id else { return }
        Task { @MainActor in
            if let c = await ColorExtractor.accent(for: id), self.current?.id == id, self.settings.accent == "auto", self.design == nil {
                withAnimation(.easeInOut(duration: 0.8)) { self.accent = c }
            }
        }
    }

    // MARK: library

    func isFav(_ id: String) -> Bool { favorites.contains { $0.id == id } }

    func toggleFavorite(_ t: Track) {
        if isFav(t.id) {
            favorites.removeAll { $0.id == t.id }
            Haptics.soft()
            toast(L("Aus Favoriten entfernt"))
        } else {
            favorites.insert(t, at: 0)
            Haptics.like()
            toast(L("Zu Favoriten hinzugefügt"), .success)
        }
    }

    @discardableResult
    func createPlaylist(_ name: String, tracks: [Track] = []) -> String {
        let id = uid()
        let now = Date().timeIntervalSince1970 * 1000
        let n = name.trimmed
        playlists.append(Playlist(id: id, name: n.isEmpty ? L("Neue Playlist") : n, tracks: tracks, createdAt: now, updatedAt: now))
        Haptics.success()
        return id
    }

    func renamePlaylist(_ id: String, _ name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }), !name.trimmed.isEmpty else { return }
        playlists[i].name = name.trimmed
        playlists[i].updatedAt = Date().timeIntervalSince1970 * 1000
    }

    func deletePlaylist(_ id: String) {
        playlists.removeAll { $0.id == id }
    }

    func addToPlaylist(_ id: String, _ tracks: [Track]) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        let have = Set(playlists[i].tracks.map(\.id))
        let add = tracks.filter { !have.contains($0.id) }
        playlists[i].tracks += add
        playlists[i].updatedAt = Date().timeIntervalSince1970 * 1000
        let name = playlists[i].name
        if add.isEmpty { Haptics.soft() } else { Haptics.success() }
        toast(add.isEmpty ? L("Bereits in „{name}“", ["name": name]) : L("Zu „{name}“ hinzugefügt", ["name": name]), add.isEmpty ? .info : .success)
    }

    func removeFromPlaylist(_ id: String, at offsets: IndexSet) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].tracks.remove(atOffsets: offsets)
        playlists[i].updatedAt = Date().timeIntervalSince1970 * 1000
    }

    func movePlaylist(_ id: String, from: IndexSet, to: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].tracks.move(fromOffsets: from, toOffset: to)
        playlists[i].updatedAt = Date().timeIntervalSince1970 * 1000
    }

    func pushHistory(_ t: Track) {
        var h = history.filter { $0.track.id != t.id }
        h.insert(HistoryEntry(track: t, at: Date().timeIntervalSince1970 * 1000), at: 0)
        history = Array(h.prefix(300))
    }

    func clearHistory() { history = [] }

    func rememberSearch(_ q: String) {
        let s = q.trimmed
        guard !s.isEmpty else { return }
        recentSearches = Array(([s] + recentSearches.filter { $0.lowercased() != s.lowercased() }).prefix(12))
    }

    func patchTrack(_ id: String, duration: Double) {
        for i in queue.indices where queue[i].id == id { queue[i].duration = duration }
    }

    // MARK: dialogs

    func promptNewPlaylist(with tracks: [Track] = [], openAfter: Bool = false) {
        prompt = PromptState(title: L("Neue Playlist"), placeholder: L("Name der Playlist"), confirm: L("Erstellen")) { [weak self] name in
            guard let self else { return }
            let id = self.createPlaylist(name, tracks: tracks)
            if !tracks.isEmpty {
                self.toast(L("Zu „{name}“ hinzugefügt", ["name": self.playlists.first { $0.id == id }?.name ?? name]), .success)
            }
            if openAfter { self.open(.playlist(id: id)) }
        }
    }

    // MARK: ui

    func toast(_ text: String, _ kind: Toast.Kind = .info) {
        let t = Toast(text: text, kind: kind)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { toasts = Array((toasts + [t]).suffix(3)) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: kind == .error ? 4_500_000_000 : 2_800_000_000)
            withAnimation(.easeOut(duration: 0.25)) { self.toasts.removeAll { $0.id == t.id } }
        }
    }

    private func settingsChanged(_ old: Settings) {
        scheduleSave()
        Lang.current = lang
        let fxKeys = old.mode != settings.mode || old.slowedRate != settings.slowedRate || old.speedRate != settings.speedRate || old.reverb != settings.reverb
        if fxKeys {
            engine.setFx(fxConfig)
            nowPlaying.update()
        }
        if fxKeys || old.eightD != settings.eightD || old.distortion != settings.distortion { applyLocalFx() }
        if old.eightD != settings.eightD || old.distortion != settings.distortion || old.onePlayer != settings.onePlayer { nowPlaying.update() }
        if old.hearing != settings.hearing || old.hearingOn != settings.hearingOn || old.hearingStrength != settings.hearingStrength { applyHearing() }
        if old.enhance != settings.enhance || old.enhMode != settings.enhMode || old.enhStrength != settings.enhStrength || old.ultraMax != settings.ultraMax { applyEnhance() }
        if old.design != settings.design { updateAccent() }
        if old.accent != settings.accent { updateAccent() }
        if old.lowPerf != settings.lowPerf { FrameRate.shared.low = settings.lowPerf }
    }

    // MARK: persistence

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("chad-audio-state.json")
    }

    private var loading = false

    private func load() {
        loading = true
        defer { loading = false }
        guard let data = try? Data(contentsOf: fileURL),
              let s = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        settings = s.settings
        // → v3: clean black & white look; only white, black or auto remain as accent options
        if s.v < 3 && !ACCENT_OPTIONS.contains(settings.accent) { settings.accent = DS.C.defaultAccent }
        // → v4: desktop look – the accent follows the cover by default (white / black stay selectable)
        if s.v < 4 { settings.accent = "auto" }
        favorites = s.favorites
        playlists = s.playlists
        history = s.history.filter { isSong($0.track) }
        // hour-long videos from before also leave the queue
        var at = (s.index >= 0 && s.index < s.queue.count) ? s.index : (s.queue.isEmpty ? -1 : 0)
        let playable = s.queue.filter(isSong)
        if playable.count < s.queue.count {
            let ahead = s.queue.prefix(max(0, at)).filter(isSong).count
            at = playable.isEmpty ? -1 : min(ahead, playable.count - 1)
        }
        queue = playable
        index = at
        unshuffled = s.unshuffled
        recentSearches = s.recentSearches
        resumeAt = s.position
        lastSavedPos = s.position
    }

    private static let saveQueue = DispatchQueue(label: "chad.save", qos: .utility)

    private func scheduleSave() {
        guard !loading else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            self.saveNow()
        }
    }

    func saveNow() {
        var s = PersistedState()
        s.settings = settings
        s.favorites = favorites
        s.playlists = playlists
        s.history = history
        s.queue = Array(queue.prefix(500))
        s.index = index < 500 ? index : -1
        s.unshuffled = unshuffled
        s.position = floor(position)
        s.recentSearches = recentSearches
        let url = fileURL
        if let data = try? JSONEncoder().encode(s) {
            // one serial queue: two saves close together can't land in the wrong order (older state last)
            Self.saveQueue.async { try? data.write(to: url, options: .atomic) }
        }
    }
}

func hexToRgb(_ hex: String) -> [Double] {
    var h = hex.replacingOccurrences(of: "#", with: "")
    if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
    let n = Int(h, radix: 16) ?? 0x8A9AFF
    return [Double((n >> 16) & 255), Double((n >> 8) & 255), Double(n & 255)]
}
