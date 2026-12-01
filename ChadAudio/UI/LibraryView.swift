import SwiftUI

func relTime(_ ms: Double) -> String {
    let d = Date().timeIntervalSince1970 - ms / 1000
    if d < 60 { return L("gerade eben") }
    if d < 3600 { return L("vor {n} Min.", ["n": Int(d / 60)]) }
    if d < 86400 { return L("vor {n} Std.", ["n": Int(d / 3600)]) }
    let days = Int(d / 86400)
    return days == 1 ? L("gestern") : L("vor {n} Tagen", ["n": days])
}

func dayBucket(_ ms: Double) -> String {
    let start = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000
    if ms >= start { return L("Heute") }
    if ms >= start - 86_400_000 { return L("Gestern") }
    if ms >= start - 6 * 86_400_000 { return L("Diese Woche") }
    return L("Früher")
}

struct LibraryView: View {
    @EnvironmentObject var store: AppStore

    // one simple list: favourites and history are built-in playlists, followed by your own playlists
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTitle(title: "Playlists", eyebrow: L("Deine Sammlung"))
                    .padding(.top, 12)
                PlaylistsContent()
                BottomSpacer()
            }
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
    }
}

struct EmptyHint: View {
    var icon: String
    var title: String
    var text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(Color.faint)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(Color.dim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 50).padding(.horizontal, 30)
    }
}

struct FavoritesContent: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        if store.favorites.isEmpty {
            EmptyHint(icon: "heart", title: L("Noch keine Lieblingssongs"), text: L("Tippe beim Abspielen auf das Herz, um Songs hier zu sammeln."))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(store.favorites) }
                    PillButton(title: "Shuffle", icon: "shuffle") { store.playList(store.favorites.shuffled()) }
                    Spacer()
                    DownloadListButton(tracks: store.favorites)
                }
                HStack(spacing: 10) {
                    Text("\(store.favorites.count) Songs").font(.footnote).foregroundStyle(Color.dim)
                    DownloadStatusLine(tracks: store.favorites)
                }
                LazyVStack(spacing: 10) {
                    ForEach(Array(store.favorites.enumerated()), id: \.element.id) { i, t in
                        TrackRow(track: t, list: store.favorites, index: i)
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }
}

struct PlaylistsContent: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(spacing: 10) {
            Button { store.promptNewPlaylist(openAfter: true) } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(store.accentInk.opacity(0.18))
                        Image(systemName: "plus").font(.title2.weight(.bold)).foregroundStyle(store.accentInk)
                    }
                    .frame(width: 60, height: 60)
                    Text(L("Neue Playlist")).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPress())
            Button { store.promptImport() } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08))
                        Image(systemName: "square.and.arrow.down.on.square").font(.title3.weight(.bold)).foregroundStyle(store.accentInk)
                    }
                    .frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Playlist übertragen")).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink)
                        Text(L("Von Spotify oder YouTube")).font(.system(size: 13)).foregroundStyle(Color.dim)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPress())
            smartRow(title: L("Lieblingssongs"), icon: "heart.fill", count: store.favorites.count, cover: store.favorites) {
                store.open(.favorites)
            }
            smartRow(title: L("Verlauf"), icon: "clock.arrow.circlepath", count: store.history.count, cover: store.history.map(\.track)) {
                store.open(.recent)
            }
            ForEach(store.playlists) { p in
                Button { store.open(.playlist(id: p.id)) } label: {
                    HStack(spacing: 14) {
                        PlaylistArt(tracks: p.tracks, radius: 12).frame(width: 60, height: 60)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(p.tracks.count) Songs").font(.system(size: 13)).foregroundStyle(Color.dim)
                                if Downloads.shared.allPinned(p.tracks) {
                                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).foregroundStyle(Color.dim)
                                }
                                if store.porting[p.id] != nil { ProgressView().controlSize(.mini) }
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Color.faint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainPress())
                .contextMenu {
                    Button { store.playList(p.tracks) } label: { Label(L("Abspielen"), systemImage: "play.fill") }
                    Button(role: .destructive) { confirmDelete(p) } label: { Label(L("Playlist löschen"), systemImage: "trash") }
                }
            }
        }
        .padding(.horizontal, 18)
    }

    /** built-in playlist row (favourites / history): cover mosaic with a glass badge icon */
    private func smartRow(title: String, icon: String, count: Int, cover: [Track], open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 14) {
                ZStack {
                    if cover.isEmpty {
                        RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08))
                    } else {
                        PlaylistArt(tracks: Array(cover.prefix(8)), radius: 12).saturation(store.coverSaturation).opacity(0.55)
                    }
                    Image(systemName: icon).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 4)
                }
                .frame(width: 60, height: 60)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                    Text("\(count) Songs").font(.system(size: 13)).foregroundStyle(Color.dim)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Color.faint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPress())
    }

    private func confirmDelete(_ p: Playlist) {
        store.confirm = ConfirmState(title: L("Playlist löschen?"), text: L("„{name}“ wird endgültig gelöscht.", ["name": p.name]), confirm: L("Löschen"), danger: true) {
            store.deletePlaylist(p.id)
        }
    }
}

struct RecentContent: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        if store.history.isEmpty {
            EmptyHint(icon: "clock", title: L("Noch nichts gehört"), text: L("Songs, die du abspielst, erscheinen hier."))
        } else {
            let all = store.history.map(\.track)
            let groups = Dictionary(grouping: Array(store.history.enumerated()), by: { dayBucket($0.element.at) })
            let order = [L("Heute"), L("Gestern"), L("Diese Woche"), L("Früher")].filter { groups[$0] != nil }
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(all) }
                    Spacer()
                    Button(L("Verlauf löschen")) {
                        store.confirm = ConfirmState(title: L("Verlauf löschen?"), text: L("Dein gesamter Hörverlauf wird entfernt."), confirm: L("Löschen"), danger: true) {
                            store.clearHistory()
                        }
                    }
                    .font(.footnote.weight(.semibold))
                }
                ForEach(order, id: \.self) { key in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(key).font(.system(size: 13, weight: .bold)).foregroundStyle(Color.faint)
                        ForEach(groups[key] ?? [], id: \.element.track.id) { item in
                            HStack(alignment: .center) {
                                TrackRow(track: item.element.track, list: all, index: item.offset)
                            }
                            .overlay(alignment: .bottomTrailing) {
                                Text(relTime(item.element.at)).font(.system(size: 10)).foregroundStyle(Color.faint).offset(y: 2).padding(.trailing, 36)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }
}

/** standalone pages (opened from Home "All") */
struct FavoritesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTitle(title: L("Lieblingssongs")).padding(.top, 8)
                FavoritesContent()
                BottomSpacer()
            }
        }
        .pausesBackdrop()
    }
}

struct RecentView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageTitle(title: L("Verlauf")).padding(.top, 8)
                RecentContent()
                BottomSpacer()
            }
        }
        .pausesBackdrop()
    }
}

// MARK: local playlist

struct PlaylistDetailView: View {
    @EnvironmentObject var store: AppStore
    var id: String
    @State private var editing = false

    var body: some View {
        if let p = store.playlists.first(where: { $0.id == id }) {
            List {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        PlaylistArt(tracks: p.tracks, radius: 18).frame(width: 130, height: 130)
                            .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("PLAYLIST").font(.system(size: 11, weight: .bold)).tracking(1.3).foregroundStyle(store.accentInk)
                            Text(p.name).font(.system(size: 24, weight: .heavy)).lineLimit(2)
                            Text("\(p.tracks.count) Songs · \(fmtTime(p.tracks.reduce(0) { $0 + $1.duration }))")
                                .font(.footnote).foregroundStyle(Color.dim)
                            DownloadStatusLine(tracks: p.tracks)
                        }
                    }
                    HStack(spacing: 10) {
                        PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(p.tracks) }
                        PillButton(title: "Shuffle", icon: "shuffle") { store.playList(p.tracks.shuffled()) }
                        Spacer()
                        DownloadListButton(tracks: p.tracks)
                    }
                    .disabled(p.tracks.isEmpty)
                    if let pr = store.porting[p.id] {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: Double(pr.done), total: Double(max(pr.total, 1))).tint(store.accentInk)
                            Text(L("Songs werden gesucht … {n}/{m} ({f} gefunden)", ["n": pr.done, "m": pr.total, "f": pr.found]))
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.dim)
                        }
                    }
                    if let miss = p.source?.missing, !miss.isEmpty, store.porting[p.id] == nil {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(miss.enumerated()), id: \.offset) { _, m in
                                    Text(m).font(.system(size: 12)).foregroundStyle(Color.dim).lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text(L("{n} Songs nicht gefunden", ["n": miss.count])).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.dim)
                        }
                        .tint(Color.dim)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .padding(.vertical, 8)

                if p.tracks.isEmpty {
                    Text(L("Diese Playlist ist leer. Füge Songs über das „…“-Menü hinzu."))
                        .font(.subheadline).foregroundStyle(Color.dim)
                        .listRowBackground(Color.clear)
                }
                ForEach(Array(p.tracks.enumerated()), id: \.offset) { i, t in
                    TrackRow(track: t, list: p.tracks, index: i, playlistId: p.id)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 18, bottom: 5, trailing: 10))
                }
                .onDelete { store.removeFromPlaylist(p.id, at: $0) }
                .onMove { store.movePlaylist(p.id, from: $0, to: $1) }

                BottomSpacer().listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            .pausesBackdrop()
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(editing ? .active : .inactive))
            .navigationTitle(p.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { editing.toggle() } label: { Label(editing ? L("Fertig") : L("Reihenfolge bearbeiten"), systemImage: "arrow.up.arrow.down") }
                        Button { store.addToQueue(p.tracks) } label: { Label(L("Zur Warteschlange hinzufügen"), systemImage: "text.badge.plus") }
                        if p.source != nil {
                            Button { Task { await store.refreshImported(p.id) } } label: { Label(L("Aktualisieren"), systemImage: "arrow.clockwise") }
                                .disabled(store.porting[p.id] != nil)
                        }
                        Button {
                            store.prompt = PromptState(title: L("Playlist umbenennen"), placeholder: L("Name der Playlist"), initial: p.name, confirm: L("Speichern")) { name in
                                store.renamePlaylist(p.id, name)
                            }
                        } label: { Label(L("Umbenennen"), systemImage: "pencil") }
                        Button(role: .destructive) {
                            store.confirm = ConfirmState(title: L("Playlist löschen?"), text: L("„{name}“ wird endgültig gelöscht.", ["name": p.name]), confirm: L("Löschen"), danger: true) {
                                store.deletePlaylist(p.id)
                                store.paths[store.tab]?.removeLast()
                            }
                        } label: { Label(L("Playlist löschen"), systemImage: "trash") }
                    } label: {
                        Image(systemName: editing ? "checkmark.circle.fill" : "ellipsis.circle")
                    }
                }
            }
        } else {
            EmptyHint(icon: "music.note.list", title: L("Playlist nicht gefunden"), text: "")
        }
    }
}

// MARK: YouTube playlist / album

struct CollectionView: View {
    @EnvironmentObject var store: AppStore
    var id: String
    var title: String

    var body: some View {
        ScrollView {
            Loadable(key: "p:\(id)") {
                try await YouTubeAPI.shared.playlist(id)
            } content: { (pl: YtPlaylist) in
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        CoverImage(id: pl.tracks.first?.id, radius: 18).frame(width: 130, height: 130)
                            .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("PLAYLIST").font(.system(size: 11, weight: .bold)).tracking(1.3).foregroundStyle(store.accentInk)
                            Text(pl.title).font(.system(size: 22, weight: .heavy)).lineLimit(3)
                            Text([pl.owner, "\(pl.tracks.count) Songs"].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(Color.dim)
                        }
                    }
                    HStack(spacing: 10) {
                        PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(pl.tracks) }
                        PillButton(title: "Shuffle", icon: "shuffle") { store.playList(pl.tracks.shuffled()) }
                        Spacer()
                        Button {
                            let newId = store.createPlaylist(pl.title, tracks: pl.tracks)
                            store.toast(L("Als Playlist gespeichert"), .success)
                            store.open(.playlist(id: newId))
                        } label: {
                            Image(systemName: "plus.square.on.square").font(.system(size: 18, weight: .semibold))
                                .frame(width: 44, height: 44).glass(22)
                        }
                        .foregroundStyle(Color.ink)
                        .accessibilityLabel(L("In Bibliothek speichern"))
                        DownloadListButton(tracks: pl.tracks)
                    }
                    LazyVStack(spacing: 10) {
                        ForEach(Array(pl.tracks.enumerated()), id: \.element.id) { i, t in
                            TrackRow(track: t, list: pl.tracks, index: i, number: i + 1)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }
            BottomSpacer()
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: artist

struct ArtistView: View {
    @EnvironmentObject var store: AppStore
    var id: String
    var title: String
    @State private var showAll = false

    var body: some View {
        ScrollView {
            Loadable(key: "a:\(id)") {
                try await YouTubeAPI.shared.artist(id)
            } content: { (a: ArtistPage) in
                VStack(alignment: .leading, spacing: 22) {
                    ZStack(alignment: .bottomLeading) {
                        // flexible container + overlay: the wide banner can never widen the page
                        Color.clear
                            .frame(maxWidth: .infinity).frame(height: 170)
                            .overlay {
                                AsyncImage(url: URL(string: a.banner)) { img in img.resizable().scaledToFill() } placeholder: {
                                    LinearGradient(colors: [store.accentInk.opacity(0.35), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                                }
                            }
                            .clipped()
                        LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        HStack(spacing: 14) {
                            AsyncImage(url: URL(string: a.avatar)) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                                .frame(width: 84, height: 84).clipShape(Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L("Künstler").uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.3).foregroundStyle(store.accentInk)
                                Text(a.name.isEmpty ? title : a.name).font(.system(size: 26, weight: .heavy)).lineLimit(2)
                                if !a.subs.isEmpty { Text(a.subs).font(.footnote).foregroundStyle(Color.dim) }
                            }
                        }
                        .padding(16)
                    }
                    .frame(height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 18)

                    HStack(spacing: 10) {
                        PillButton(title: L("Abspielen"), icon: "play.fill", primary: true) { store.playList(a.tracks) }
                        PillButton(title: "Shuffle", icon: "shuffle") { store.playList(a.tracks.shuffled()) }
                    }
                    .padding(.horizontal, 18)
                    .disabled(a.tracks.isEmpty)

                    if !a.tracks.isEmpty {
                        let shown = showAll ? a.tracks : Array(a.tracks.prefix(10))
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: L("Songs"), icon: "music.note",
                                          actionTitle: a.tracks.count > 10 ? (showAll ? L("Weniger") : L("Alle")) : nil,
                                          action: a.tracks.count > 10 ? { withAnimation { showAll.toggle() } } : nil)
                            LazyVStack(spacing: 10) {
                                ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                                    TrackRow(track: t, list: a.tracks, index: i, number: i + 1)
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                    if !a.playlists.isEmpty {
                        Shelf(title: L("Alben & Playlists"), icon: "square.stack.fill") {
                            ForEach(a.playlists) { p in PlaylistCard(pl: p) }
                        }
                    }
                }
                .padding(.top, 8)
            }
            BottomSpacer()
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
