import SwiftUI

func greeting() -> String {
    let h = Calendar.current.component(.hour, from: Date())
    if h < 5 { return L("Gute Nacht") }
    if h < 11 { return L("Guten Morgen") }
    if h < 17 { return L("Guten Tag") }
    if h < 22 { return L("Guten Abend") }
    return L("Gute Nacht")
}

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
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(todayString().uppercased()).font(.system(size: 12, weight: .bold)).tracking(1.4).foregroundStyle(Color.faint)
                    HStack(spacing: 0) {
                        Text(greeting()).font(.system(size: 36, weight: .heavy))
                        AccentDot().font(.system(size: 36, weight: .heavy))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)

                if let s = seed { HeroCard(track: s) } else { WelcomeCard() }

                if recent.count > 1 {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(Array(recent.prefix(6).enumerated()), id: \.element.id) { i, t in
                            QuickTile(track: t, list: recent, index: i)
                        }
                    }
                    .padding(.horizontal, 18)
                }

                Loadable(key: seed.map { "fy:\($0.id)" } ?? "fy:new") {
                    if let s = seed { return try await YouTubeAPI.shared.related(s.id) }
                    return try await YouTubeAPI.shared.search("new music friday 2026", kind: .songs).tracks
                } content: { (list: [Track]) in
                    Shelf(title: seed != nil ? L("Für dich") : L("Neu & empfohlen"),
                          eyebrow: seed.map { L("Weil du {artist} gehört hast", ["artist": prettify($0).artist]) } ?? L("Empfohlen"),
                          icon: "sparkles") {
                        ForEach(Array(list.prefix(20).enumerated()), id: \.element.id) { i, t in
                            TrackCard(track: t, list: Array(list.prefix(20)), index: i)
                        }
                    }
                } placeholder: {
                    Shelf(title: L("Für dich"), icon: "sparkles") { SkeletonCards() }
                }

                if !recent.isEmpty {
                    Shelf(title: L("Zuletzt gespielt"), icon: "clock.arrow.circlepath", actionTitle: L("Alle"), action: { store.open(.recent) }) {
                        ForEach(Array(recent.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: recent, index: i) }
                    }
                }

                if !store.favorites.isEmpty {
                    let favs = Array(store.favorites.prefix(20))
                    Shelf(title: L("Deine Lieblingssongs"), icon: "heart.fill", actionTitle: L("Alle"), action: { store.open(.favorites) }) {
                        ForEach(Array(favs.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: store.favorites, index: i) }
                    }
                }

                Loadable(key: "home:trending") {
                    try await YouTubeAPI.shared.search("top hits this week official music video", kind: .songs).tracks
                } content: { (list: [Track]) in
                    let l = Array(list.prefix(20))
                    Shelf(title: "Trending Music", eyebrow: L("Gerade angesagt"), icon: "flame.fill") {
                        ForEach(Array(l.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: l, index: i) }
                    }
                } placeholder: {
                    Shelf(title: "Trending Music", icon: "flame.fill") { SkeletonCards() }
                }

                Loadable(key: "home:charts") {
                    try await YouTubeAPI.shared.search("top 50 global charts 2026", kind: .playlists).playlists
                } content: { (list: [YtPlaylistRef]) in
                    Shelf(title: L("Entdecken: Charts & Playlists"), icon: "opticaldisc", actionTitle: "Discover", action: { store.tab = .discover }) {
                        ForEach(list.prefix(16)) { pl in PlaylistCard(pl: pl) }
                    }
                } placeholder: {
                    Shelf(title: L("Entdecken: Charts & Playlists"), icon: "opticaldisc") { SkeletonCards() }
                }

                Shelf(title: L("Deine Playlists"), icon: "music.note.list") {
                    ForEach(store.playlists) { p in
                        Button { store.open(.playlist(id: p.id)) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                PlaylistArt(tracks: p.tracks, radius: 16).frame(width: 150, height: 150)
                                Text(p.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).foregroundStyle(Color.ink)
                                Text("\(p.tracks.count) Songs").font(.system(size: 12.5)).foregroundStyle(Color.dim)
                            }
                            .frame(width: 150, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                    Button { store.promptNewPlaylist(openAfter: true) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.03))
                                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1), lineWidth: 1.5)
                                Image(systemName: "plus").font(.system(size: 34)).foregroundStyle(store.accentColor)
                            }
                            .frame(width: 150, height: 150)
                            Text(L("Neue Playlist")).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                            Text(L("Erstellen")).font(.system(size: 12.5)).foregroundStyle(Color.dim)
                        }
                        .frame(width: 150, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }

                BottomSpacer()
            }
        }
        .scrollIndicators(.hidden)
    }
}

struct HeroCard: View {
    @EnvironmentObject var store: AppStore
    var track: Track

    var body: some View {
        let isCur = store.current?.id == track.id
        let p = prettify(track)
        HStack(spacing: 16) {
            CoverImage(id: track.id, radius: 16).frame(width: 110, height: 110)
                .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
            VStack(alignment: .leading, spacing: 6) {
                Text((isCur ? (store.playing ? L("Läuft gerade") : L("Pausiert")) : L("Weiterhören")).uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(1.3).foregroundStyle(store.accentColor)
                Text(p.title).font(.system(size: 20, weight: .bold)).lineLimit(2)
                Text(p.artist).font(.system(size: 14)).foregroundStyle(Color.dim).lineLimit(1)
                HStack(spacing: 8) {
                    Button { isCur ? store.toggle() : store.playList([track]) } label: {
                        Image(systemName: isCur && store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 40, height: 40).background(Circle().fill(store.accentColor))
                    }
                    Button { Task { await store.songRadio(track) } } label: {
                        Label(L("Song-Radio"), systemImage: "sparkles").font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12).frame(height: 40).glass(20)
                    }
                    .foregroundStyle(Color.ink)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background {
            CoverImage(id: track.id, radius: 0).blur(radius: 40).opacity(0.45).saturation(1.4)
        }
        .glass(26)
        .padding(.horizontal, 18)
    }
}

struct WelcomeCard: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image("ChadFace").resizable().scaledToFill().frame(width: 54, height: 54).clipShape(Circle())
                Text(L("Willkommen bei Chad Audio").uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.3).foregroundStyle(store.accentColor)
            }
            Text(L("Deine Musik. In einem neuen Licht.")).font(.system(size: 24, weight: .heavy))
            Text(L("Suche nach Songs, Künstlern und Playlists – und erlebe jeden Track in drei Modi: Normal, Slowed + Reverb und Speed Up."))
                .font(.system(size: 14.5)).foregroundStyle(Color.dim).lineSpacing(3)
            HStack(spacing: 10) {
                PillButton(title: L("Musik suchen"), icon: "magnifyingglass", primary: true) { store.tab = .search }
                PillButton(title: L("Genres entdecken"), icon: "square.grid.2x2") { store.tab = .discover }
            }
            .padding(.top, 6)
        }
        .padding(20)
        .background {
            ZStack {
                RadialGradient(colors: [store.accentColor.opacity(0.55), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
                RadialGradient(colors: [Color(rgb: accent2(store.accent)).opacity(0.45), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 260)
            }
        }
        .glass(26)
        .padding(.horizontal, 18)
    }
}

struct QuickTile: View {
    @EnvironmentObject var store: AppStore
    var track: Track
    var list: [Track]
    var index: Int
    var body: some View {
        let isCur = store.current?.id == track.id
        let p = prettify(track)
        HStack(spacing: 10) {
            CoverImage(id: track.id, radius: 0).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    .foregroundStyle(isCur ? store.accentColor : Color.ink)
            }
            Spacer(minLength: 0)
            if isCur { EqBars(playing: store.playing, color: store.accentColor).padding(.trailing, 8) }
        }
        .frame(height: 52)
        .glass(12)
        .contentShape(Rectangle())
        .onTapGesture { isCur ? store.toggle() : store.playList(list, start: index) }
        .contextMenu { TrackMenuItems(track: track) }
    }
}
