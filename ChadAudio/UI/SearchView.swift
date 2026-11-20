import SwiftUI

struct SearchView: View {
    @EnvironmentObject var store: AppStore
    @State private var text = ""
    @State private var query = ""
    @State private var filter: SearchKind = .all
    @State private var suggestions: [String] = []
    @FocusState private var focused: Bool

    private let filters: [(SearchKind, String)] = [(.all, "Alle"), (.songs, "Songs"), (.playlists, "Playlists"), (.artists, "Künstler")]

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageTitle(title: "Search")
                    .padding(.horizontal, -18)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                    TextField(L("Songs, Künstler, Playlists oder YouTube-Link"), text: $text)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { submit(text) }
                    if !text.isEmpty {
                        Button { text = ""; query = ""; suggestions = [] } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.faint)
                        }
                    }
                }
                .padding(.horizontal, 14).frame(height: 46)
                .glass(23)

                if !query.isEmpty && !focused {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(filters.indices, id: \.self) { fi in
                                let f = filters[fi]
                                Button { filter = f.0 } label: {
                                    Text(L(f.1)).font(.system(size: 14, weight: .semibold))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .foregroundStyle(filter == f.0 ? store.onAccent : Color.ink)
                                        .background {
                                            if filter == f.0 {
                                                Capsule().fill(store.accentColor)
                                                    .overlay(Capsule().strokeBorder(Color.white.opacity(store.accentIsDark ? 0.35 : 0), lineWidth: 1))
                                            }
                                        }
                                        .modifier(OptionalGlass(on: filter != f.0))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ScrollView {
                if focused && !text.trimmed.isEmpty && !suggestions.isEmpty {
                    suggestionList
                } else if query.isEmpty {
                    emptyState
                } else {
                    results
                }
                BottomSpacer()
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .task(id: text) {
            guard focused, !text.trimmed.isEmpty, parseYouTubeURL(text) == nil else { suggestions = []; return }
            try? await Task.sleep(nanoseconds: 180_000_000)
            if Task.isCancelled { return }
            let s = await YouTubeAPI.shared.suggest(text)
            if !Task.isCancelled { suggestions = s }
        }
    }

    private func submit(_ q: String) {
        let s = q.trimmed
        guard !s.isEmpty else { return }
        text = s
        focused = false
        suggestions = []
        if let link = parseYouTubeURL(s), link.video == nil, let list = link.list {
            store.open(.collection(id: list, title: "Playlist"))
            return
        }
        store.rememberSearch(s)
        query = s
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions, id: \.self) { s in
                Button { submit(s) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.faint)
                        Text(s).foregroundStyle(Color.ink)
                        Spacer()
                        Image(systemName: "arrow.up.left").foregroundStyle(Color.faint)
                    }
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().overlay(Color.white.opacity(0.06))
            }
        }
        .padding(.horizontal, 18)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !store.recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: L("Zuletzt gesucht"), icon: "clock", actionTitle: L("Löschen"), action: { store.recentSearches = [] })
                    FlowChips(items: store.recentSearches) { submit($0) }
                }
                .padding(.horizontal, 18)
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Genres entdecken"), icon: "square.grid.2x2")
                    .padding(.horizontal, 18)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(GENRES.prefix(8)) { g in GenreTile(genre: g, height: 84) }
                }
                .padding(.horizontal, 18)
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder private var results: some View {
        if let link = parseYouTubeURL(query), let vid = link.video {
            Loadable(key: "v:\(vid)") {
                try await YouTubeAPI.shared.video(vid)
            } content: { (t: Track) in
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: L("YouTube-Link"), icon: "link")
                    TrackRow(track: t, list: [t], index: 0)
                }
                .padding(.horizontal, 18)
            }
        } else {
            Loadable(key: "s:\(filter.rawValue):\(query)") {
                try await YouTubeAPI.shared.search(query, kind: filter)
            } content: { (r: SearchResult) in
                SearchResults(result: r, filter: filter) { filter = $0 }
            }
        }
    }
}

private struct SearchResults: View {
    @EnvironmentObject var store: AppStore
    var result: SearchResult
    var filter: SearchKind
    var setFilter: (SearchKind) -> Void

    var body: some View {
        let r = result
        if r.tracks.isEmpty && r.playlists.isEmpty && r.artists.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(Color.faint)
                Text(L("Keine Ergebnisse")).foregroundStyle(Color.dim)
            }
            .frame(maxWidth: .infinity).padding(.top, 60)
        } else {
            VStack(alignment: .leading, spacing: 26) {
                if !r.tracks.isEmpty {
                    let shown = filter == .all ? Array(r.tracks.prefix(8)) : r.tracks
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Songs", icon: "music.note",
                                      actionTitle: filter == .all && r.tracks.count > 8 ? L("Alle") : nil,
                                      action: filter == .all ? { setFilter(.songs) } : nil)
                        if filter != .all {
                            HStack(spacing: 10) {
                                PillButton(title: L("Alle abspielen"), icon: "play.fill", primary: true) { store.playList(r.tracks) }
                                PillButton(title: "Shuffle", icon: "shuffle") { store.playList(r.tracks.shuffled()) }
                            }
                        }
                        LazyVStack(spacing: 10) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                                TrackRow(track: t, list: shown, index: i)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                if !r.artists.isEmpty {
                    if filter == .artists {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 14)], spacing: 18) {
                            ForEach(r.artists) { a in ArtistCircle(a: a) }
                        }
                        .padding(.horizontal, 18)
                    } else {
                        Shelf(title: L("Künstler"), icon: "person.2.fill") {
                            ForEach(r.artists.prefix(12)) { a in ArtistCircle(a: a) }
                        }
                    }
                }
                if !r.playlists.isEmpty {
                    if filter == .playlists {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                            ForEach(r.playlists) { p in PlaylistCard(pl: p) }
                        }
                        .padding(.horizontal, 18)
                    } else {
                        Shelf(title: "Playlists", icon: "music.note.list") {
                            ForEach(r.playlists.prefix(16)) { p in PlaylistCard(pl: p) }
                        }
                    }
                }
            }
            .padding(.top, 6)
        }
    }
}

/** wrapping row of chips */
struct FlowChips: View {
    var items: [String]
    var onTap: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { s in
                Button { onTap(s) } label: {
                    Text(s).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glass(18)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 360
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            w = max(w, x)
        }
        return CGSize(width: min(maxW, w), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}
