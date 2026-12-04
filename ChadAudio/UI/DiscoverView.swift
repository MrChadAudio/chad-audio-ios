import SwiftUI

struct Genre: Identifiable {
    let id: String
    let name: String
    let sub: String
    let q: String
    let colors: [String]
    let icon: String
}

// same genres as the desktop Discover page
let GENRES: [Genre] = [
    Genre(id: "pop", name: "Pop", sub: "Die größten Hits", q: "pop hits 2026", colors: ["#ff5f9e", "#a855f7"], icon: "sparkles"),
    Genre(id: "hiphop", name: "Hip-Hop & Rap", sub: "Beats & Bars", q: "hip hop rap hits", colors: ["#f59e0b", "#ef4444"], icon: "mic.fill"),
    Genre(id: "deutschrap", name: "Deutschrap", sub: "Straße bis Charts", q: "deutschrap neu", colors: ["#f43f5e", "#7c3aed"], icon: "flame.fill"),
    Genre(id: "phonk", name: "Phonk", sub: "Drift & Cowbells", q: "phonk music", colors: ["#7c3aed", "#111827"], icon: "bolt.fill"),
    Genre(id: "lofi", name: "Lo-Fi", sub: "Chill & Fokus", q: "lofi hip hop chill beats", colors: ["#60a5fa", "#a78bfa"], icon: "cup.and.saucer.fill"),
    Genre(id: "house", name: "House", sub: "Four to the floor", q: "house music mix", colors: ["#06b6d4", "#3b82f6"], icon: "opticaldisc"),
    Genre(id: "techno", name: "Techno", sub: "Warehouse Energy", q: "techno music", colors: ["#334155", "#6366f1"], icon: "dot.radiowaves.left.and.right"),
    Genre(id: "edm", name: "EDM", sub: "Festival Anthems", q: "edm festival anthems", colors: ["#22d3ee", "#a855f7"], icon: "bolt.fill"),
    Genre(id: "rnb", name: "R&B", sub: "Smooth & Soulful", q: "r&b soul hits", colors: ["#be185d", "#f97316"], icon: "heart.fill"),
    Genre(id: "rock", name: "Rock", sub: "Riffs & Hymnen", q: "rock classics", colors: ["#dc2626", "#1f2937"], icon: "guitars.fill"),
    Genre(id: "indie", name: "Indie", sub: "Abseits des Mainstreams", q: "indie alternative songs", colors: ["#84cc16", "#0ea5e9"], icon: "sun.max.fill"),
    Genre(id: "jazz", name: "Jazz", sub: "Late Night Sessions", q: "jazz classics", colors: ["#b45309", "#78350f"], icon: "music.quarternote.3"),
    Genre(id: "classical", name: "Klassik", sub: "Zeitlose Meisterwerke", q: "classical music masterpieces", colors: ["#d4af37", "#57534e"], icon: "pianokeys"),
    Genre(id: "soundtracks", name: "Soundtracks", sub: "Film & Serien", q: "movie soundtrack score", colors: ["#0f766e", "#1e3a8a"], icon: "film.fill"),
    Genre(id: "instrumental", name: "Instrumentals", sub: "Ohne Worte", q: "instrumental music", colors: ["#14b8a6", "#6366f1"], icon: "headphones"),
    Genre(id: "slowed", name: "Slowed Vibes", sub: "Langsam & verhallt", q: "slowed reverb songs", colors: ["#312e81", "#db2777"], icon: "water.waves"),
    Genre(id: "night", name: "Late Night", sub: "Nachtfahrt", q: "late night drive music", colors: ["#0f172a", "#4f46e5"], icon: "moon.stars.fill"),
    Genre(id: "workout", name: "Workout", sub: "Mehr Power", q: "workout gym music", colors: ["#ea580c", "#facc15"], icon: "dumbbell.fill"),
    Genre(id: "chill", name: "Chill", sub: "Runterkommen", q: "chill vibes songs", colors: ["#0891b2", "#a7f3d0"], icon: "snowflake"),
    Genre(id: "remix", name: "Remixes", sub: "Neu gedacht", q: "best remixes", colors: ["#9333ea", "#22d3ee"], icon: "opticaldisc"),
]

/** the colours of a genre (grey while the app itself is kept in black and white) */
struct GenreFill: View {
    @EnvironmentObject var store: AppStore
    var genre: Genre
    var body: some View {
        LinearGradient(colors: genre.colors.map { Color(hex: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(Color.black.opacity(0.12))
            .saturation(store.coverSaturation)
    }
}

struct GenreTile: View {
    @EnvironmentObject var store: AppStore
    var genre: Genre
    var height: CGFloat = 110

    var body: some View {
        Button { store.open(.genre(id: genre.id)) } label: {
            ZStack(alignment: .bottomLeading) {
                GenreFill(genre: genre)
                Image(systemName: genre.icon)
                    .font(.system(size: height * 0.46, weight: .bold))
                    .foregroundStyle(.white.opacity(0.28))
                    .rotationEffect(.degrees(16))
                    .offset(x: 8, y: -2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                Text(L(genre.name)).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(12)
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressScale())
    }
}

struct DiscoverView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageTitle(title: "Discover", eyebrow: L("Genres & Stimmungen"))
                    .padding(.top, 12)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(GENRES) { g in GenreTile(genre: g) }
                }
                .padding(.horizontal, 18)
                BottomSpacer()
            }
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
    }
}

struct GenreView: View {
    @EnvironmentObject var store: AppStore
    var id: String

    var body: some View {
        let g = GENRES.first { $0.id == id } ?? GENRES[0]
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ZStack(alignment: .bottomLeading) {
                    GenreFill(genre: g)
                    Image(systemName: g.icon).font(.system(size: 120, weight: .bold)).foregroundStyle(.white.opacity(0.14))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing).padding(.trailing, 10)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L(g.name)).font(.system(size: 34, weight: .bold))
                        Text(L(g.sub)).font(.system(size: 15)).foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(20)
                }
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 18)

                Loadable(key: "g:songs:\(g.q)") {
                    try await YouTubeAPI.shared.search(g.q, kind: .songs).tracks
                } content: { (list: [Track]) in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(list) }
                            PillButton(title: "Shuffle", icon: "shuffle") { store.playList(list.shuffled()) }
                        }
                        SectionHeader(title: L("Top-Songs"))
                        LazyVStack(spacing: 10) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in TrackRow(track: t, list: list, index: i) }
                        }
                    }
                    .padding(.horizontal, 18)
                }

                Loadable(key: "g:pl:\(g.q)") {
                    try await YouTubeAPI.shared.search(g.q + " playlist", kind: .playlists).playlists
                } content: { (list: [YtPlaylistRef]) in
                    if !list.isEmpty {
                        Shelf(title: "Playlists") {
                            ForEach(list.prefix(16)) { p in PlaylistCard(pl: p) }
                        }
                    }
                }
                BottomSpacer()
            }
            .padding(.top, 8)
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}
