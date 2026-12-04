import SwiftUI

// Daily Playlist: 30 songs mixed from YouTube's suggestions for what you really listen to, plus a few favourites.
// New every day by itself, and any time with "Neu mixen".

struct DailyMix: Codable, Equatable {
    var day: String
    var tracks: [Track]
}

@MainActor
final class DailyPlaylist: ObservableObject {
    static let shared = DailyPlaylist()
    private static let key = "chad.daily.v1"
    private static let size = 30

    @Published private(set) var tracks: [Track] = []
    @Published private(set) var mixing = false
    private var day = ""

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let m = try? JSONDecoder().decode(DailyMix.self, from: d) {
            tracks = m.tracks
            day = m.day
        }
    }

    private var today: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /** mixes today's playlist if there is none yet */
    func refresh(_ store: AppStore) {
        if day != today || tracks.isEmpty { mix(store, quiet: true) }
    }

    func mix(_ store: AppStore, quiet: Bool = false) {
        guard !mixing else { return }
        mixing = true
        Task {
            let found = await build(store)
            mixing = false
            if found.isEmpty {
                if !quiet { store.toast(L("Daily Playlist konnte nicht gemixt werden – bist du online?"), .error) }
                return
            }
            withAnimation(.easeOut(duration: 0.35)) { tracks = found }
            day = today
            if let d = try? JSONEncoder().encode(DailyMix(day: day, tracks: found)) { UserDefaults.standard.set(d, forKey: Self.key) }
            if !quiet { Haptics.soft() }
        }
    }

    private func build(_ store: AppStore) async -> [Track] {
        let recent = store.history.prefix(60).map(\.track)
        // the songs to start from: what you heard lately and what you like, without repeating one
        var pool: [Track] = []
        var ids = Set<String>()
        for t in recent.prefix(25) + store.favorites.shuffled().prefix(15) where ids.insert(t.id).inserted { pool.append(t) }
        let seeds = Array(pool.shuffled().prefix(6))

        var lists: [[Track]] = []
        if seeds.isEmpty {
            let year = Calendar.current.component(.year, from: Date())
            let hits = try? await YouTubeAPI.shared.search("top songs \(year)", kind: .songs)
            lists = [(hits?.tracks ?? []).shuffled()]
        } else {
            lists = await withTaskGroup(of: [Track].self) { g in
                for s in seeds { g.addTask { (try? await YouTubeAPI.shared.related(s.id)) ?? [] } }
                var all: [[Track]] = []
                // only lightly shuffled: the best suggestions stand first in every list
                for await l in g where !l.isEmpty { all.append(Array(l.prefix(18)).shuffled()) }
                return all
            }
        }

        // one song of every list in turn, at most two per artist, nothing you just heard, no song twice
        let heard = Set(recent.prefix(25).map(\.id))
        let before = Set(tracks.map(\.id))
        var used = Set<String>()
        var titles = Set<String>()
        var artists: [String: Int] = [:]
        var out: [Track] = []
        func take(_ t: Track) {
            guard out.count < Self.size, !store.unplayable.contains(t.id), !used.contains(t.id) else { return }
            let p = prettify(t)
            let title = p.title.lowercased()
            let artist = p.artist.lowercased()
            guard !titles.contains(title), artists[artist, default: 0] < 2 else { return }
            used.insert(t.id)
            titles.insert(title)
            artists[artist, default: 0] += 1
            out.append(t)
        }
        // first only songs that were not in the last mix, so mixing again really brings something new
        for old in [false, true] {
            for i in 0..<20 {
                for l in lists where i < l.count && !heard.contains(l[i].id) && before.contains(l[i].id) == old { take(l[i]) }
            }
        }
        if out.isEmpty { return [] }
        // a few favourites in between
        let liked = store.favorites.filter { !heard.contains($0.id) && !used.contains($0.id) && isSong($0) }.shuffled().prefix(4)
        for (k, t) in liked.enumerated() {
            let at = min(out.count, 4 + k * 7)
            out.insert(t, at: at)
        }
        return Array(out.prefix(Self.size))
    }
}

struct DailyPlaylistView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var daily = DailyPlaylist.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ListHero(title: "Daily Playlist", sub: L("Jeden Tag neu aus Songs, die zu dir passen")) {
                    PlaylistArt(tracks: daily.tracks, radius: 14)
                } detail: {
                    DownloadStatusLine(tracks: daily.tracks)
                }
                HStack(spacing: 10) {
                    PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(daily.tracks) }
                        .disabled(daily.tracks.isEmpty)
                    PillButton(title: daily.mixing ? L("Mixt …") : L("Neu mixen"), icon: "arrow.triangle.2.circlepath") {
                        Haptics.tap()
                        daily.mix(store)
                    }
                    .disabled(daily.mixing)
                    DownloadListButton(tracks: daily.tracks)
                }
                if daily.tracks.isEmpty {
                    HStack { Spacer(); if daily.mixing { ProgressView() }; Spacer() }.padding(.top, 30)
                }
                LazyVStack(spacing: 10) {
                    ForEach(Array(daily.tracks.enumerated()), id: \.element.id) { i, t in
                        TrackRow(track: t, list: daily.tracks, index: i)
                    }
                }
                .opacity(daily.mixing ? 0.45 : 1)
                BottomSpacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
        .onAppear { daily.refresh(store) }
    }
}
