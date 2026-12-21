import SwiftUI

// Lyrics game statistics (like the desktop's Game-Statistik page): overall accuracy over all runs, runs and
// finished runs, every song tried with its best run per difficulty, best songs first.

private let GS_DIFFS = ["easy", "normal", "nightcore", "extreme"]
private let GS_LABEL = ["easy": "Easy", "normal": "Normal", "nightcore": "Nightcore", "extreme": "Extreme"]
/** harder difficulties weigh more when two runs reach the same progress and accuracy */
private let GS_WEIGHT = ["easy": 0.85, "normal": 1.0, "nightcore": 1.1, "extreme": 1.25]

private func gsPct(_ v: Double) -> String { String(format: "%.1f %%", (v * 1000).rounded() / 10) }

private struct GSRun: Hashable { let diff: String; let p: Double; let a: Double }
private struct GSSong: Identifiable { let track: Track; let runs: [GSRun]; let best: GSRun; let score: Double; var id: String { track.id } }

/** a song the game opens with (its synced lyrics already loaded) */
struct GSLaunch: Identifiable {
    let track: Track
    let lines: [LyricLine]
    var id: String { track.id }

    /** loads the synced lyrics of the playing song; says why if the game can't open */
    @MainActor static func load(_ t: Track, _ store: AppStore) async -> GSLaunch? {
        let played = store.current?.id == t.id && store.duration > 0 ? store.duration : t.duration
        let l = try? await LyricsService.fetch(title: t.title, artist: t.artist, duration: played)
        // on a music video with an intro the lines are moved onto the video (found once, then kept)
        var lines: [LyricLine] = []
        if let l {
            if LyricSync.extra(l, played: played) != nil {
                lines = await LyricSync.syncedLines(l, track: t, played: played)
            } else {
                lines = LyricSync.quickLines(l, trackId: t.id, played: played)
            }
        }
        // the beat mode plays the drums, it can do without lyrics
        let drums = store.isLocal && (store.settings.gameMode == "beat" || store.settings.gameMode == "tiles")
        guard !lines.isEmpty || drums else {
            store.toast(L("Für diesen Song gibt es keine synchronen Lyrics – das Game braucht sie."), .error)
            return nil
        }
        guard store.current?.id == t.id else { return nil }
        let len = t.duration > 0 ? t.duration : store.duration
        if drums && lines.isEmpty {
            store.toast(L("Keine synchronen Lyrics gefunden – im Takt-Modus kommen nur die Drums."))
            return GSLaunch(track: t, lines: [])
        }
        if lyricsMismatch(lines, duration: len) {
            if drums {
                store.toast(L("Die Lyrics passen nicht zu diesem Song – im Takt-Modus kommen nur die Drums."))
                return GSLaunch(track: t, lines: [])
            }
            store.toast(L("Keine passenden synchronen Lyrics gefunden – sie passen nicht zur Songlänge."), .error)
            return nil
        }
        return GSLaunch(track: t, lines: lines)
    }
}

struct GameStatsView: View {
    @EnvironmentObject var store: AppStore
    @State private var query = ""
    @State private var web: [Track] = []
    @State private var searching = false
    @State private var loadingId: String? = nil
    @State private var launch: GSLaunch? = nil
    @FocusState private var focused: Bool

    /** tap a song: it plays, its lyrics load, and the game opens right away */
    private func startGame(_ t: Track) {
        guard loadingId == nil else { return }
        Haptics.touch()
        focused = false
        loadingId = t.id
        if store.current?.id != t.id { store.playList([t], start: 0) }
        Task {
            defer { loadingId = nil }
            launch = await GSLaunch.load(t, store)
        }
    }

    /** every song of the library once: played in the game, history, favourites, playlists */
    private var library: [Track] {
        var seen = Set<String>(), out: [Track] = []
        func add(_ t: Track) { if seen.insert(t.id).inserted { out.append(t) } }
        store.settings.gameTracks.values.forEach(add)
        store.history.forEach { add($0.track) }
        store.favorites.forEach(add)
        store.playlists.forEach { $0.tracks.forEach(add) }
        return out
    }

    private func matches(_ t: Track, _ q: String) -> Bool {
        let p = prettify(t)
        return p.title.localizedCaseInsensitiveContains(q) || p.artist.localizedCaseInsensitiveContains(q)
    }

    /** the song behind an id: kept by the game, else anywhere in the library (runs from before the game kept it) */
    private func find(_ id: String) -> Track? {
        if let t = store.settings.gameTracks[id] { return t }
        if let t = store.favorites.first(where: { $0.id == id }) { return t }
        if let h = store.history.first(where: { $0.track.id == id }) { return h.track }
        for p in store.playlists { if let t = p.tracks.first(where: { $0.id == id }) { return t } }
        if let t = store.queue.first(where: { $0.id == id }) { return t }
        return nil
    }

    private var songs: [GSSong] {
        var by: [String: [GSRun]] = [:]
        for (k0, v) in store.settings.gameBest {
            // keys mode runs are saved as "id:diff:keys" – counted with the same difficulty, the better run wins
            let k = k0.hasSuffix(":tiles") ? String(k0.dropLast(6)) : k0.hasSuffix(":keys") || k0.hasSuffix(":beat") ? String(k0.dropLast(5)) : k0
            guard let i = k.lastIndex(of: ":") else { continue }
            let id = String(k[..<i]), diff = String(k[k.index(after: i)...])
            guard !id.isEmpty, GS_DIFFS.contains(diff) else { continue }
            let run = GSRun(diff: diff, p: v.p, a: v.a)
            if let j = by[id]?.firstIndex(where: { $0.diff == diff }) {
                let old = by[id]![j]
                if run.p * 0.6 + run.a * 0.4 > old.p * 0.6 + old.a * 0.4 { by[id]![j] = run }
            } else {
                by[id, default: []].append(run)
            }
        }
        var out: [GSSong] = []
        for (id, runs) in by {
            guard let track = find(id) else { continue }
            let scored = runs.map { r in (r, (r.p * 0.6 + r.a * 0.4) * (GS_WEIGHT[r.diff] ?? 1)) }.sorted { $0.1 > $1.1 }
            let ordered = runs.sorted { (GS_DIFFS.firstIndex(of: $0.diff) ?? 0) < (GS_DIFFS.firstIndex(of: $1.diff) ?? 0) }
            out.append(GSSong(track: track, runs: ordered, best: scored[0].0, score: scored[0].1))
        }
        return out.sorted { $0.score > $1.score }
    }

    var body: some View {
        let songs = self.songs
        let totals = store.settings.gameTotals
        let overall = totals.judged > 0 ? Double(totals.points) / Double(totals.judged * 300)
            : songs.isEmpty ? 0 : songs.reduce(0) { $0 + $1.best.a } / Double(songs.count)
        let cleared = songs.filter { $0.runs.contains { $0.p >= 1 } }.count
        let top = songs.first

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    PageTitle(title: L("Lyrics Game")).padding(.top, 12)
                }

                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                    TextField(L("Song suchen und direkt spielen"), text: $query)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if searching { ProgressView().controlSize(.small).tint(.white) }
                    if !query.isEmpty {
                        Button { query = ""; web = [] } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.faint)
                        }
                    }
                }
                .padding(.horizontal, 12).frame(height: 46)
                .glass(14)
                .padding(.horizontal, 18)

                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    results(songs)
                } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    GSCard(icon: "scope", label: L("Gesamt-Genauigkeit"),
                           value: songs.isEmpty && totals.judged == 0 ? "–" : gsPct(overall),
                           sub: totals.judged > 0 ? L("{n} Wörter gewertet", ["n": totals.judged]) : L("Über alle besten Läufe"))
                    GSCard(icon: "gamecontroller.fill", label: L("Läufe"),
                           value: "\(totals.runs > 0 ? totals.runs : songs.reduce(0) { $0 + $1.runs.count })",
                           sub: L("{n} geschafft", ["n": totals.runs > 0 ? totals.done : cleared]))
                    GSCard(icon: "music.note", label: L("Songs probiert"), value: "\(songs.count)",
                           sub: L("{n} durchgespielt", ["n": cleared]))
                    GSCard(icon: "trophy.fill", label: L("Bester Song"),
                           value: top.map { prettify($0.track).title } ?? "–",
                           sub: top.map { "\(GS_LABEL[$0.best.diff] ?? "") · \(Int(($0.best.p * 100).rounded(.down))) % · \(gsPct($0.best.a))" } ?? L("Noch keine Daten"),
                           art: top?.track.id)
                }
                .padding(.horizontal, 18)

                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: L("Deine Songs"))
                    if songs.isEmpty {
                        HStack(spacing: 12) {
                            Image(systemName: "gamecontroller.fill").font(.system(size: 20)).foregroundStyle(store.accentInk)
                            Text(L("Spiel das Lyrics Game mit dem Controller-Knopf im Player, dann erscheinen hier deine Songs und Ergebnisse."))
                                .font(.system(size: 13.5)).foregroundStyle(DS.C.text2)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glass(DS.R.md)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                                GSRow(n: i + 1, song: s, rank: store.settings.gameRank[s.track.id],
                                      loading: loadingId == s.track.id) { startGame(s.track) }
                                if i < songs.count - 1 {
                                    Rectangle().fill(DS.C.hairline).frame(height: 0.5).padding(.leading, 92)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .glass(DS.R.md)
                    }
                }
                .padding(.horizontal, 18)
                }

                BottomSpacer()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .pausesBackdrop()
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { web = []; searching = false; return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            searching = true
            let r = try? await YouTubeAPI.shared.search(q, kind: .songs)
            if Task.isCancelled { return }
            web = r?.tracks ?? []
            searching = false
        }
        .fullScreenCover(item: $launch) { g in
            LyricsGameView(lines: g.lines, trackId: g.track.id)
                .environmentObject(store)
                .environmentObject(store.clock)
        }
    }

    /** search hits: your songs first (with their best run), then YouTube */
    @ViewBuilder private func results(_ songs: [GSSong]) -> some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let mine = Array(library.filter { matches($0, q) }.prefix(25))
        let ids = Set(mine.map(\.id))
        let more = web.filter { !ids.contains($0.id) }
        let bestOf = Dictionary(songs.map { ($0.track.id, $0.best) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 10) {
            if mine.isEmpty && more.isEmpty {
                Text(searching ? L("Suche …") : L("Nichts gefunden"))
                    .font(.system(size: 13.5)).foregroundStyle(DS.C.text2)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .glass(DS.R.md)
            }
            if !mine.isEmpty {
                SectionHeader(title: L("Deine Songs"))
                hitList(mine, bestOf)
            }
            if !more.isEmpty {
                SectionHeader(title: "YouTube")
                hitList(Array(more.prefix(20)), bestOf)
            }
        }
        .padding(.horizontal, 18)
    }

    private func hitList(_ list: [Track], _ bestOf: [String: GSRun]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                GSHit(track: t, best: bestOf[t.id], loading: loadingId == t.id) { startGame(t) }
                if i < list.count - 1 {
                    Rectangle().fill(DS.C.hairline).frame(height: 0.5).padding(.leading, 70)
                }
            }
        }
        .padding(.vertical, 4)
        .glass(DS.R.md)
    }
}

/** the game button of a row: a controller, a spinner while the lyrics load */
private struct GSPlayButton: View {
    let loading: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                if loading { ProgressView().controlSize(.small).tint(.white) }
                else { Image(systemName: "gamecontroller.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(DS.C.text) }
            }
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(PressScale())
    }
}

/** a search hit: cover, title, artist (+ the best run if played) – a tap opens the game */
private struct GSHit: View {
    @EnvironmentObject var store: AppStore
    let track: Track
    let best: GSRun?
    let loading: Bool
    let action: () -> Void

    var body: some View {
        let p = prettify(track)
        HStack(spacing: 12) {
            CoverImage(id: track.id, radius: DS.R.xs).frame(width: 46, height: 46).saturation(store.coverSaturation)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                Text(best.map { "\(GS_LABEL[$0.diff] ?? "") · \(Int(($0.p * 100).rounded(.down))) % · \(gsPct($0.a))" } ?? p.artist)
                    .font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            GSPlayButton(loading: loading, action: action)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }
}

/** one stat tile (desktop StatCard): icon + label, the big value, a small line under it */
private struct GSCard: View {
    @EnvironmentObject var store: AppStore
    let icon: String
    let label: String
    let value: String
    let sub: String
    var art: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(store.accentInk)
                Text(label).font(DS.F.eyebrow).foregroundStyle(DS.C.text2).lineLimit(1).minimumScaleFactor(0.8)
            }
            HStack(spacing: 8) {
                if let art {
                    CoverImage(id: art, radius: 6).frame(width: 28, height: 28).saturation(store.coverSaturation)
                }
                Text(value).font(.system(size: art == nil ? 28 : 16, weight: .bold)).kerning(-0.5)
                    .lineLimit(art == nil ? 1 : 2).minimumScaleFactor(0.6)
            }
            .frame(minHeight: 34, alignment: .leading)
            Text(sub).font(.system(size: 11.5, weight: .medium)).foregroundStyle(DS.C.text2).lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(DS.R.md)
    }
}

/** a song: place, cover, title (+ its game rank), and a chip for every difficulty played */
private struct GSRow: View {
    @EnvironmentObject var store: AppStore
    let n: Int
    let song: GSSong
    let rank: String?
    let loading: Bool
    let action: () -> Void

    var body: some View {
        let p = prettify(song.track)
        let isCur = store.current?.id == song.track.id
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.system(size: 13, weight: .heavy).monospacedDigit()).foregroundStyle(DS.C.text2)
                .frame(width: 18).padding(.top, 15)
            CoverImage(id: song.track.id, radius: DS.R.xs).frame(width: 46, height: 46).saturation(store.coverSaturation)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(isCur ? store.accentInk : DS.C.text)
                        if let rank {
                            Text(rank).font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                    }
                    Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
                }
                GSChips(runs: song.runs, best: song.best)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            GSPlayButton(loading: loading, action: action)
                .padding(.top, 6)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .contextMenu { TrackMenuItems(track: song.track) }
    }
}

/** the difficulty chips: cleared runs get a bright rim, the best run is filled */
private struct GSChips: View {
    @EnvironmentObject var store: AppStore
    let runs: [GSRun]
    let best: GSRun

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(runs, id: \.self) { r in
                let isBest = r == best
                let clear = r.p >= 1
                HStack(spacing: 4) {
                    Text(GS_LABEL[r.diff] ?? r.diff).font(.system(size: 10.5, weight: .heavy))
                    Text("\(Int((r.p * 100).rounded(.down))) % · \(gsPct(r.a))").font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(isBest ? DS.C.text : DS.C.text2)
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(isBest ? 0.14 : 0.05)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(clear ? 0.45 : 0.12), lineWidth: clear ? 1 : 0.6))
            }
        }
    }
}
