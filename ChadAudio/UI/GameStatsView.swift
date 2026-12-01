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

struct GameStatsView: View {
    @EnvironmentObject var store: AppStore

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
        for (k, v) in store.settings.gameBest {
            guard let i = k.lastIndex(of: ":") else { continue }
            let id = String(k[..<i]), diff = String(k[k.index(after: i)...])
            guard !id.isEmpty, GS_DIFFS.contains(diff) else { continue }
            by[id, default: []].append(GSRun(diff: diff, p: v.p, a: v.a))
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
                    PageTitle(title: L("Game-Statistik"), eyebrow: L("Lyrics Game")).padding(.top, 12)
                    Text(L("Deine Genauigkeit, alle gespielten Songs und deine besten Läufe."))
                        .font(.system(size: 13.5)).foregroundStyle(DS.C.text2)
                        .padding(.horizontal, 18)
                }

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
                    SectionHeader(title: L("Deine Songs"), icon: "trophy.fill")
                    if songs.isEmpty {
                        HStack(spacing: 12) {
                            Image(systemName: "gamecontroller.fill").font(.system(size: 20)).foregroundStyle(store.accentInk)
                            Text(L("Spiel das Lyrics Game im Player unter Lyrics → Game, dann erscheinen hier deine Songs und Ergebnisse."))
                                .font(.system(size: 13.5)).foregroundStyle(DS.C.text2)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glass(DS.R.md)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                                GSRow(n: i + 1, song: s, rank: store.settings.gameRank[s.track.id])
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

                BottomSpacer()
            }
        }
        .pausesBackdrop()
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
                Text(label.uppercased()).font(DS.F.eyebrow).tracking(1.1).foregroundStyle(DS.C.text2).lineLimit(1).minimumScaleFactor(0.8)
            }
            HStack(spacing: 8) {
                if let art {
                    CoverImage(id: art, radius: 6).frame(width: 28, height: 28).saturation(store.coverSaturation)
                }
                Text(value).font(.system(size: art == nil ? 24 : 16, weight: .heavy)).kerning(-0.5)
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

    var body: some View {
        let p = prettify(song.track)
        let isCur = store.current?.id == song.track.id
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.system(size: 13, weight: .heavy).monospacedDigit()).foregroundStyle(DS.C.text2)
                .frame(width: 18).padding(.top, 15)
            CoverImage(id: song.track.id, radius: DS.R.xs).frame(width: 46, height: 46).saturation(store.coverSaturation)
                .overlay(RoundedRectangle(cornerRadius: DS.R.xs, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                            .foregroundStyle(isCur ? store.accentInk : DS.C.text)
                        if let rank {
                            Text(rank.uppercased()).font(.system(size: 8.5, weight: .heavy)).tracking(0.8)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6))
                        }
                    }
                    Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
                }
                FlowChips(runs: song.runs, best: song.best)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Haptics.touch()
                if isCur { store.nowPlayingOpen = true } else { store.playList([song.track], start: 0); store.nowPlayingOpen = true }
            } label: {
                Image(systemName: "play.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(DS.C.text)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(PressScale())
            .padding(.top, 7)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contextMenu { TrackMenuItems(track: song.track) }
    }
}

/** the difficulty chips: cleared runs get a bright rim, the best run is filled */
private struct FlowChips: View {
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
