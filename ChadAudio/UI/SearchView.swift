import SwiftUI

struct SearchView: View {
    @EnvironmentObject var store: AppStore
    @State private var text = ""
    @State private var query = ""
    @State private var filter: SearchKind = .all
    /** podcast mode: long videos only, streamed and never saved */
    @AppStorage("searchPodcasts") private var podcasts = false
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
                    TextField(podcasts ? L("Podcasts und lange Videos") : L("Songs, Künstler, Playlists oder YouTube-Link"), text: $text)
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
                .padding(.horizontal, 12).frame(height: 46)
                .glass(14)
                .padding(.trailing, 56)
                .overlay(alignment: .trailing) { pmButton }

                if !query.isEmpty && !focused && !podcasts {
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
                                .buttonStyle(PlainPress())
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
                    if podcasts { podcastHint }
                    emptyState
                } else {
                    results
                }
                BottomSpacer()
            }
            .pausesBackdrop()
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
                .buttonStyle(PlainPress())
                Divider().overlay(Color.white.opacity(0.06))
            }
        }
        .padding(.horizontal, 18)
    }

    /** PM: switches the search to podcasts and long videos */
    private var pmButton: some View {
        Button {
            Haptics.touch()
            withAnimation(.easeOut(duration: 0.2)) { podcasts.toggle() }
        } label: {
            Text("PM").font(.system(size: 15, weight: .heavy))
                .foregroundStyle(podcasts ? store.onAccent : Color.ink)
                .frame(width: 46, height: 46)
                .background {
                    if podcasts { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(store.accentColor) }
                }
                .modifier(OptionalGlass(on: !podcasts))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PlainPress())
        .accessibilityLabel(L("Podcast-Modus"))
        .accessibilityValue(podcasts ? L("An") : L("Aus"))
    }

    private var podcastHint: some View {
        HStack(spacing: 12) {
            Image(systemName: "mic.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(store.accentInk)
                .frame(width: 42, height: 42)
                .background(Circle().fill(store.accentInk.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Podcast-Modus")).font(.system(size: 16, weight: .bold))
                Text(L("Nur lange Videos und Podcasts. Sie werden gestreamt, nicht gespeichert."))
                    .font(.system(size: 13)).foregroundStyle(Color.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(16)
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !store.recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: L("Zuletzt gesucht"), actionTitle: L("Löschen"), action: { store.recentSearches = [] })
                    FlowChips(items: store.recentSearches) { submit($0) }
                }
                .padding(.horizontal, 18)
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Genres entdecken"))
                    .padding(.horizontal, 18)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(GENRES) { g in GenreTile(genre: g, height: 100) }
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
                    SectionHeader(title: L("YouTube-Link"))
                    TrackRow(track: t, list: [t], index: 0)
                }
                .padding(.horizontal, 18)
            }
        } else {
            let kind: SearchKind = podcasts ? .podcasts : filter
            Loadable(key: "s:\(kind.rawValue):\(query)") {
                try await YouTubeAPI.shared.search(query, kind: kind)
            } content: { (r: SearchResult) in
                SearchResults(result: r, filter: kind) { filter = $0 }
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
                    // same layout as a genre page: play / shuffle, then the full song list
                    let shown = r.tracks
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(r.tracks) }
                            PillButton(title: "Shuffle", icon: "shuffle") { store.playList(r.tracks.shuffled()) }
                        }
                        SectionHeader(title: filter == .podcasts ? "Podcasts" : "Songs")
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
                        Shelf(title: L("Künstler")) {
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
                        Shelf(title: "Playlists") {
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
                .buttonStyle(PlainPress())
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
