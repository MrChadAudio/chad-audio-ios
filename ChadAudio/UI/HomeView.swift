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
                BrandHeader()
                    .padding(.horizontal, DS.S.page)
                    .padding(.top, 8)
                    .padding(.bottom, -10)
                VStack(alignment: .leading, spacing: 4) {
                    EyebrowText(text: todayString())
                    HStack(spacing: 0) {
                        Text(greeting()).font(DS.F.display).kerning(-1.1)
                        AccentDot().font(DS.F.display)
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                    Text("„\(L(chadQuoteOfLaunch))“")
                        .font(.system(size: 16, weight: .semibold))
                        .italic()
                        .foregroundStyle(DS.C.text2)
                        .padding(.top, 2)
                }
                .padding(.horizontal, DS.S.page)

                if let s = featured { HeroCard(track: s) } else { WelcomeCard() }

                let listTracks = recent.filter { $0.id != featured?.id }
                if !listTracks.isEmpty {
                    SongListCard(title: L("Zuletzt gespielt"), tracks: Array(listTracks.prefix(3)), list: listTracks)
                }

                Loadable(key: seed.map { "fy:\($0.id)" } ?? "fy:new") {
                    if let s = seed { return try await YouTubeAPI.shared.related(s.id) }
                    return try await YouTubeAPI.shared.search("new music friday 2026", kind: .songs).tracks
                } content: { (list: [Track]) in
                    Shelf(title: seed != nil ? L("Für dich") : L("Neu & empfohlen"),
                          eyebrow: seed.map { L("Weil du {artist} gehört hast", ["artist": prettify($0).artist]) } ?? L("Empfohlen"),
                          icon: "sparkles") {
                        ForEach(Array(list.prefix(20).enumerated()), id: \.element.id) { i, t in
                            TrackCard(track: t, list: Array(list.prefix(20)), index: i, size: 116, mono: true)
                        }
                    }
                } placeholder: {
                    Shelf(title: L("Für dich"), icon: "sparkles") { SkeletonCards(size: 116) }
                }

                if recent.count > 3 {
                    Shelf(title: L("Verlauf"), icon: "clock.arrow.circlepath", actionTitle: L("Alle"), action: { store.open(.recent) }) {
                        ForEach(Array(recent.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: recent, index: i, size: 116, mono: true) }
                    }
                }

                if !store.favorites.isEmpty {
                    let favs = Array(store.favorites.prefix(20))
                    Shelf(title: L("Deine Lieblingssongs"), icon: "heart.fill", actionTitle: L("Alle"), action: { store.open(.favorites) }) {
                        ForEach(Array(favs.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: store.favorites, index: i, size: 116, mono: true) }
                    }
                }

                Loadable(key: "home:trending") {
                    try await YouTubeAPI.shared.search("top hits this week official music video", kind: .songs).tracks
                } content: { (list: [Track]) in
                    let l = Array(list.prefix(20))
                    Shelf(title: "Trending Music", eyebrow: L("Gerade angesagt"), icon: "flame.fill") {
                        ForEach(Array(l.enumerated()), id: \.element.id) { i, t in TrackCard(track: t, list: l, index: i, size: 116, mono: true) }
                    }
                } placeholder: {
                    Shelf(title: "Trending Music", icon: "flame.fill") { SkeletonCards(size: 116) }
                }

                Loadable(key: "home:charts") {
                    try await YouTubeAPI.shared.search("top 50 global charts 2026", kind: .playlists).playlists
                } content: { (list: [YtPlaylistRef]) in
                    Shelf(title: L("Entdecken: Charts & Playlists"), icon: "opticaldisc", actionTitle: nil, action: nil) {
                        ForEach(list.prefix(16)) { pl in PlaylistCard(pl: pl, size: 116, mono: true) }
                    }
                } placeholder: {
                    Shelf(title: L("Entdecken: Charts & Playlists"), icon: "opticaldisc") { SkeletonCards(size: 116) }
                }

                Shelf(title: L("Deine Playlists"), icon: "music.note.list") {
                    ForEach(store.playlists) { p in
                        Button { store.open(.playlist(id: p.id)) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                CardArt(radius: 14) { PlaylistArt(tracks: p.tracks, radius: 14) }
                                    .frame(width: 116, height: 116).saturation(store.coverSaturation)
                                Text(p.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).foregroundStyle(Color.ink)
                                Text("\(p.tracks.count) Songs").font(.system(size: 12.5)).foregroundStyle(Color.dim)
                            }
                            .frame(width: 116, alignment: .leading)
                        }
                        .buttonStyle(PlainPress())
                    }
                    Button { store.promptNewPlaylist(openAfter: true) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.03))
                                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.1), lineWidth: 1.5)
                                Image(systemName: "plus").font(.system(size: 34)).foregroundStyle(store.accentInk)
                            }
                            .frame(width: 116, height: 116)
                            Text(L("Neue Playlist")).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                            Text(L("Erstellen")).font(.system(size: 12.5)).foregroundStyle(Color.dim)
                        }
                        .frame(width: 116, alignment: .leading)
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

/** featured song: big square cover, status, title, artist, play + song radio */
struct HeroCard: View {
    @EnvironmentObject var store: AppStore
    var track: Track

    var body: some View {
        let isCur = store.current?.id == track.id
        let p = prettify(track)
        HStack(alignment: .center, spacing: 16) {
            CardArt(radius: DS.R.md) { CoverImage(id: track.id, radius: DS.R.md) }
                .frame(width: 128, height: 128).saturation(store.coverSaturation)
                .mixPulse(DS.R.md)
                // desktop .hero__art: the cover throws light in the accent colour (a shape in a texture, not a live shadow)
                .background {
                    RoundedRectangle(cornerRadius: DS.R.md, style: .continuous).fill(Color.black.opacity(0.4))
                        .shadow(color: store.accentColor.opacity(store.colorful ? 0.55 : 0.2), radius: 22, y: 12)
                        .padding(50).drawingGroup().padding(-50)
                        .allowsHitTesting(false)
                }
                .id(track.id).transition(.opacity)
            VStack(alignment: .leading, spacing: 6) {
                StatusPill(text: isCur ? (store.playing ? L("Wird abgespielt") : L("Pausiert")) : L("Weiterhören"),
                           live: isCur && store.playing)
                Text(p.title).font(.system(size: 20, weight: .heavy)).kerning(-0.5).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(p.artist).font(.system(size: 14)).foregroundStyle(DS.C.text2).lineLimit(1)
                HStack(spacing: 8) {
                    Button { isCur ? store.toggle() : store.playList([track]) } label: {
                        Image(systemName: isCur && store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 40, height: 40)
                            .glassButton(Circle(), tint: .white.opacity(0.92)) {
                                Circle().fill(LinearGradient(colors: [.white, Color(white: 0.91)], startPoint: .top, endPoint: .bottom))
                            }
                            .shadow(color: store.accentColor.opacity(store.colorful ? 0.75 : 0.45), radius: 12, y: 4)
                    }
                    .accessibilityLabel(isCur && store.playing ? L("Pause") : L("Abspielen"))
                    Button { Task { await store.songRadio(track) } } label: {
                        Label(L("Song-Radio"), systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 12).frame(height: 40).glass(20)
                    }
                    .foregroundStyle(DS.C.text)
                }
                .buttonStyle(PressScale())
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background {
            BlurredCover(id: track.id, amount: 0.16, saturation: store.colorful ? 1.6 : 0)
                .scaleEffect(1.3).opacity(0.35)
                .clipShape(RoundedRectangle(cornerRadius: DS.R.xl, style: .continuous))
        }
        .glass(DS.R.xl, lifted: true)
        .overlay {
            if isCur && store.mixFx != nil {
                MixFxOverlay(radius: DS.R.xl, variant: .card, rippleAt: UnitPoint(x: 0.22, y: 0.5), rippleBase: 60)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, DS.S.page)
        .animation(DS.A.smooth, value: track.id)
    }
}

/** compact glass song list: small cover, title, artist, play button */
struct SongListCard: View {
    @EnvironmentObject var store: AppStore
    var title: String
    var tracks: [Track]
    var list: [Track]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, icon: "clock.arrow.circlepath", actionTitle: L("Alle"), action: { store.open(.recent) })
            VStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    let p = prettify(t)
                    let isCur = store.current?.id == t.id
                    HStack(spacing: 12) {
                        CoverImage(id: t.id, radius: DS.R.xs).frame(width: 46, height: 46).saturation(store.coverSaturation)
                            .overlay(RoundedRectangle(cornerRadius: DS.R.xs, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                                .foregroundStyle(isCur ? store.accentInk : DS.C.text)
                            Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: isCur && store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(DS.C.text)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.1)))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .onTapGesture { Haptics.touch();
                        if isCur { store.toggle() }
                        else if let idx = list.firstIndex(where: { $0.id == t.id }) { store.playList(list, start: idx) }
                    }
                    .contextMenu { TrackMenuItems(track: t) }
                    if i < tracks.count - 1 {
                        Rectangle().fill(DS.C.hairline).frame(height: 0.5).padding(.leading, 70)
                    }
                }
            }
            .padding(.vertical, 4)
            .glass(DS.R.lg)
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
                Text(L("Willkommen bei Chad Audio Pro").uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.3).foregroundStyle(store.accentInk)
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
                    .foregroundStyle(isCur ? store.accentInk : Color.ink)
            }
            Spacer(minLength: 0)
            if isCur { EqBars(playing: store.playing, color: store.accentInk).padding(.trailing, 8) }
        }
        .frame(height: 52)
        .glass(12)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.touch(); isCur ? store.toggle() : store.playList(list, start: index) }
        .contextMenu { TrackMenuItems(track: track) }
    }
}
