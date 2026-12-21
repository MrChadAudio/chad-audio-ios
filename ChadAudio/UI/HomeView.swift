import SwiftUI

func greeting() -> String {
    let h = Calendar.current.component(.hour, from: Date())
    if h < 5 { return L("Gute Nacht, Chad") }
    if h < 11 { return L("Guten Morgen, Chad") }
    if h < 17 { return L("Guten Tag, Chad") }
    if h < 22 { return L("Guten Abend, Chad") }
    return L("Gute Nacht, Chad")
}

/** a random Chad line, picked once per app start */
let CHAD_QUOTES = [
    "Geboren zum Gewinnen.", "Skill Issue.", "Macher machen.", "Heute wieder Legende.",
    "Unbesiegbar seit Geburt.", "Chad bleibt Chad.", "Einfach überlegen.", "Main Character.",
    "Stärker als gestern.", "Kein Plan B nötig.", "Grindset aktiviert.", "Erst Musik, dann Weltherrschaft.",
]
let chadQuoteOfLaunch = CHAD_QUOTES.randomElement()!

func todayString() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: Lang.current == .de ? "de_DE" : "en_US")
    f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
    return f.string(from: Date())
}

struct HomeView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let recent = Array(store.history.prefix(20).map(\.track))
        let seed = recent.first ?? store.favorites.first
        // featured = what is playing now, else the last played / a favourite
        let featured = store.current ?? seed
        ScrollView {
            VStack(alignment: .leading, spacing: DS.S.section) {
                if let s = featured { StageHero(track: s) } else {
                    StageHello().padding(.horizontal, DS.S.page).padding(.top, 10)
                    WelcomeCard()
                }

                let listTracks = recent.filter { $0.id != featured?.id }
                if !listTracks.isEmpty { QuickTiles(tracks: Array(listTracks.prefix(6)), list: listTracks) }

                Loadable(key: seed.map { "fy:\($0.id)" } ?? "fy:new") {
                    if let s = seed { return try await YouTubeAPI.shared.related(s.id) }
                    return try await YouTubeAPI.shared.search("new music friday 2026", kind: .songs).tracks
                } content: { (list: [Track]) in
                    Shelf(title: seed != nil ? L("Für dich") : L("Neu & empfohlen"),
                          eyebrow: seed.map { L("Weil du {artist} gehört hast", ["artist": prettify($0).artist]) } ?? L("Empfohlen")) {
                        ForEach(Array(list.prefix(20).enumerated()), id: \.element.id) { i, t in
                            TrackCard(track: t, list: Array(list.prefix(20)), index: i, size: 150, mono: true)
                        }
                    }
                } placeholder: {
                    Shelf(title: L("Für dich")) { SkeletonCards(size: 150) }
                }

                if recent.count > 3 {
                    Shelf(title: L("Verlauf"), actionTitle: L("Alle"), action: { store.open(.recent) }) {
                        ForEach(Array(recent.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: recent, index: i, size: 150, mono: true) }
                    }
                }

                if !store.favorites.isEmpty {
                    let favs = Array(store.favorites.prefix(20))
                    Shelf(title: L("Deine Lieblingssongs"), actionTitle: L("Alle"), action: { store.open(.favorites) }) {
                        ForEach(Array(favs.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: store.favorites, index: i, size: 150, mono: true) }
                    }
                }

                Loadable(key: "home:trending") {
                    try await YouTubeAPI.shared.search("top hits this week official music video", kind: .songs).tracks
                } content: { (list: [Track]) in
                    let l = Array(list.prefix(20))
                    Shelf(title: "Trending Music", eyebrow: L("Gerade angesagt")) {
                        ForEach(Array(l.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: l, index: i, size: 150, mono: true) }
                    }
                } placeholder: {
                    Shelf(title: "Trending Music") { SkeletonCards(size: 150) }
                }

                Loadable(key: "home:charts") {
                    try await YouTubeAPI.shared.search("top 50 global charts 2026", kind: .playlists).playlists
                } content: { (list: [YtPlaylistRef]) in
                    Shelf(title: L("Entdecken: Charts & Playlists"), actionTitle: nil, action: nil) {
                        ForEach(list.prefix(16)) { pl in PlaylistCard(pl: pl, size: 150, mono: true) }
                    }
                } placeholder: {
                    Shelf(title: L("Entdecken: Charts & Playlists")) { SkeletonCards(size: 150) }
                }

                Shelf(title: L("Deine Playlists")) {
                    ForEach(store.playlists) { p in
                        Button { store.open(.playlist(id: p.id)) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                CardArt { PlaylistArt(tracks: p.tracks, radius: 10) }
                                    .frame(width: 150, height: 150).saturation(store.coverSaturation)
                                Text(p.name).font(.system(size: 14)).lineLimit(1).foregroundStyle(Color.ink)
                                Text("\(p.tracks.count) Songs").font(.system(size: 14)).foregroundStyle(Color.dim)
                            }
                            .frame(width: 150, alignment: .leading)
                        }
                        .buttonStyle(PlainPress())
                    }
                    Button { store.promptNewPlaylist(openAfter: true) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.09))
                                Image(systemName: "plus").font(.system(size: 30, weight: .medium)).foregroundStyle(Color.dim)
                            }
                            .frame(width: 150, height: 150)
                            Text(L("Neue Playlist")).font(.system(size: 14)).foregroundStyle(Color.ink)
                            Text(L("Erstellen")).font(.system(size: 14)).foregroundStyle(Color.dim)
                        }
                        .frame(width: 150, alignment: .leading)
                    }
                    .buttonStyle(PlainPress())
                }

                BottomSpacer()
            }
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
    }
}

struct WelcomeCard: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image("ChadFace").resizable().scaledToFill().frame(width: 54, height: 54).clipShape(Circle())
                Text(L("Willkommen bei Chad Audio Pro")).font(DS.F.eyebrow).foregroundStyle(Color.dim)
            }
            Text(L("Deine Musik. In einem neuen Licht.")).font(.stage(32))
            Text(L("Suche nach Songs, Künstlern und Playlists – und erlebe jeden Track in drei Modi: Normal, Slowed + Reverb und Nightcore."))
                .font(.system(size: 14.5)).foregroundStyle(Color.dim).lineSpacing(3)
            HStack(spacing: 10) {
                PillButton(title: L("Musik suchen"), icon: "magnifyingglass", primary: true) { store.tab = .search }
                PillButton(title: L("Genres entdecken"), icon: "square.grid.2x2") { store.tab = .search }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, DS.S.page)
    }
}

