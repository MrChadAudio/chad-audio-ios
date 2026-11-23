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

struct ConfirmState: Identifiable {
    let id = UUID()
    var title: String
    var text: String
    var confirm: String
    var danger: Bool = false
    var onConfirm: () -> Void
}

enum AppTab: Hashable { case home, search, discover, library, settings }

enum Route: Hashable {
    case artist(id: String, title: String)
    case collection(id: String, title: String)
    case playlist(id: String)
    case genre(id: String)
    case favorites
    case recent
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
    /** result of the reverb test in Settings */
    @Published var diagResult: String = ""
    @Published var diagRunning = false

    func runDiagnostics() {
        guard current != nil else { diagResult = L("Starte zuerst einen Song."); return }
        diagRunning = true
        diagResult = ""
        engine.runDiagnostics()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, self.diagRunning else { return }
            self.diagRunning = false
            self.diagResult = L("Keine Antwort vom Player. Läuft gerade ein Song?")
        }
    }

    func diagnosticsDone(_ b: [String: Any]) {
        diagRunning = false
        func v(_ k: String) -> String { b[k].map { "\($0)" } ?? "–" }
        let signal = (b["signal"] as? Bool) == true
        var lines = [
            "Modus: \(v("ua") == "desktop" ? "Desktop" : "iPhone")",
            "Stream: \(v("kind"))",
            "MediaSource: \(v("ms")) · ManagedMediaSource: \(v("mms"))",
            "AudioContext: \(v("ctx")) · Pegel: \(v("rms"))",
            "Läuft: \(v("playing"))",
        ]
        if let e = b["err"] as? String { lines.append("Fehler: \(e)") }
        lines.append(signal ? "✅ Web Audio bekommt ein Signal – echter Reverb ist möglich."
                            : "❌ Kein Signal – Web Audio hört diesen Stream nicht.")
        diagResult = lines.joined(separator: "\n")
    }
    @Published var unplayable: Set<String> = []
    @Published var nowPlayingOpen = false
    @Published var videoRect: CGRect = .zero
    @Published var tab: AppTab = .home
    @Published var paths: [AppTab: [Route]] = [:]
    @Published var prompt: PromptState? = nil
    @Published var confirm: ConfirmState? = nil
    @Published var sheet: SheetKind? = nil

    enum SheetKind: String, Identifiable { case queue, lyrics; var id: String { rawValue } }

    let engine = PlayerEngine()
    let nowPlaying = NowPlayingCenter()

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
    var accent2Color: Color { Color(rgb: accent2(accent)) }
    /** desktop look: covers and backdrop in colour when the accent follows the cover, monochrome otherwise */
    var colorful: Bool { settings.accent == "auto" }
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
        // experimental (Settings → Reverb-Test): real Web Audio reverb, only if the test found a signal
        case .slowed: return FxConfig(rate: settings.slowedRate, pitch: false, wet: UserDefaults.standard.bool(forKey: "expReverb") ? settings.reverb : 0)
        case .speed: return FxConfig(rate: settings.speedRate, pitch: false, wet: 0)
        }
    }

    init() {
        load()
        Lang.current = lang
        engine.store = self
        nowPlaying.setup(self)
        engine.setFx(fxConfig)
        if let cur = current {
            engine.load(cur, autoplay: false, startAt: resumeAt)
            position = resumeAt
            duration = cur.duration
            updateAccent()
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
        engine.load(t, autoplay: autoplay, startAt: 0)
        if same { trackChanged() }
    }

    func playNext(_ t: Track) {
        guard index >= 0 else { playList([t]); return }
        queue.insert(t, at: index + 1)
        Haptics.soft()
        toast(L("„{title}“ wird als Nächstes gespielt", ["title": String(t.title.prefix(40))]), .success)
    }

    func addToQueue(_ list: [Track]) {
        guard index >= 0 else { playList(list); return }
        queue += list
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
        if auto && settings.repeatMode == .one {
            engine.seek(0)
            engine.play()
            return
        }
        if !auto { Haptics.soft() }
        if index + 1 < queue.count { playAt(index + 1); return }
        if settings.repeatMode == .all && !queue.isEmpty { playAt(0); return }
        if settings.autoplay, current != nil, !autoplayLoading {
            let at = queue.count
            if await extendAutoplay() { playAt(at) } else { engine.pause() }
            return
        }
        if !auto { toast(L("Ende der Warteschlange")) } else { engine.pause() }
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
            engine.seek(0)
            position = 0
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
        engine.play()
    }

    func pauseIt() { engine.pause() }

    func seek(_ s: Double) {
        engine.seek(s)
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
            playList([t] + r)
        } catch {
            toast(error.localizedDescription, .error)
        }
    }

    // MARK: engine callbacks

    func engineState(_ s: Int) {
        // -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued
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
        guard let cur = current else { return }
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
        if settings.accent != "auto" {
            accent = hexToRgb(settings.accent)
            return
        }
        guard let id = current?.id else { return }
        Task { @MainActor in
            if let c = await ColorExtractor.accent(for: id), self.current?.id == id, self.settings.accent == "auto" {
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
        if old.accent != settings.accent { updateAccent() }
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
        history = s.history
        queue = s.queue
        index = (s.index >= 0 && s.index < s.queue.count) ? s.index : (s.queue.isEmpty ? -1 : 0)
        unshuffled = s.unshuffled
        recentSearches = s.recentSearches
        resumeAt = s.position
        lastSavedPos = s.position
    }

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
            DispatchQueue.global(qos: .utility).async { try? data.write(to: url, options: .atomic) }
        }
    }
}

func hexToRgb(_ hex: String) -> [Double] {
    var h = hex.replacingOccurrences(of: "#", with: "")
    if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
    let n = Int(h, radix: 16) ?? 0x8A9AFF
    return [Double((n >> 16) & 255), Double((n >> 8) & 255), Double(n & 255)]
}
