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
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        EyebrowText(text: todayString())
                        Text(greeting()).font(DS.F.display).lineLimit(1).minimumScaleFactor(0.6)
                        Text(L(chadQuoteOfLaunch)).font(.system(size: 16)).foregroundStyle(DS.C.text2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { store.tab = .settings } label: {
                        Image("ChadFace").resizable().scaledToFill()
                            .scaleEffect(1.38, anchor: UnitPoint(x: 0.42, y: 0.56))
                            .frame(width: 44, height: 44)
                            .clipShape(Circle())
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel(L("Einstellungen"))
                }
                .padding(.horizontal, DS.S.page)
                .padding(.top, 12)
                .padding(.bottom, -14)

                if let s = featured { HeroCard(track: s) } else { WelcomeCard() }

                let listTracks = recent.filter { $0.id != featured?.id }
                if !listTracks.isEmpty {
                    SongListCard(title: L("Zuletzt gespielt"), tracks: Array(listTracks.prefix(4)), list: listTracks)
                }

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

/** featured song: its artwork across the whole width, name and buttons lie on it */
struct HeroCard: View {
    @EnvironmentObject var store: AppStore
    var track: Track

    var body: some View {
        let isCur = store.current?.id == track.id
        let on = isCur && store.playing
        let p = prettify(track)
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        CoverImage(id: track.id, radius: 0, big: true)
            .saturation(store.coverSaturation)
            .aspectRatio(1.02, contentMode: .fit)
            .id(track.id).transition(.opacity)
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.55), location: 0.72), .init(color: .black.opacity(0.85), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isCur ? (on ? L("Wird abgespielt") : L("Pausiert")) : L("Weiterhören"))
                            .font(DS.F.eyebrow).foregroundStyle(.white.opacity(0.75))
                        Text(p.title).font(.system(size: 26, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
                        Text(p.artist).font(.system(size: 16)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { Task { await store.songRadio(track) } } label: {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .glassButton(Circle()) { Circle().fill(Material.ultraThinMaterial) }
                    }
                    .accessibilityLabel(L("Song-Radio"))
                    Button { isCur ? store.toggle() : store.playList([track]) } label: {
                        Image(systemName: on ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold)).foregroundStyle(.black)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 54, height: 54)
                            .background(Circle().fill(.white))
                    }
                    .accessibilityLabel(on ? L("Pause") : L("Abspielen"))
                }
                .buttonStyle(PressScale())
                .padding(18)
            }
            .clipShape(shape)
            .overlay {
                if isCur && store.mixFx != nil {
                    MixFxOverlay(radius: 24, variant: .card).transition(.opacity)
                }
            }
            .contentShape(shape)
            .onTapGesture { Haptics.touch(); if isCur { store.nowPlayingOpen = true } else { store.playList([track]) } }
            .padding(.horizontal, DS.S.page)
            .animation(DS.A.smooth, value: track.id)
    }
}

struct SongListCard: View {
    @EnvironmentObject var store: AppStore
    var title: String
    var tracks: [Track]
    var list: [Track]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, actionTitle: L("Alle"), action: { store.open(.recent) })
            VStack(spacing: 10) {
                ForEach(tracks) { t in
                    TrackRow(track: t, list: list, index: list.firstIndex { $0.id == t.id } ?? 0)
                }
            }
        }
        .padding(.horizontal, DS.S.page)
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
            Text(L("Deine Musik. In einem neuen Licht.")).font(.system(size: 24, weight: .heavy))
            Text(L("Suche nach Songs, Künstlern und Playlists – und erlebe jeden Track in drei Modi: Normal, Slowed + Reverb und Nightcore."))
                .font(.system(size: 14.5)).foregroundStyle(Color.dim).lineSpacing(3)
            HStack(spacing: 10) {
                PillButton(title: L("Musik suchen"), icon: "magnifyingglass", primary: true) { store.tab = .search }
                PillButton(title: L("Genres entdecken"), icon: "square.grid.2x2") { store.tab = .search }
            }
            .padding(.top, 6)
        }
        .padding(20)
        .background {
            ZStack {
                RadialGradient(colors: [store.accentInk.opacity(0.28), .clear], center: .topLeading, startRadius: 0, endRadius: 280)
            }
        }
        .glass(26)
        .padding(.horizontal, 18)
    }
}

