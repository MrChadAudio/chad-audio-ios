import SwiftUI
import WebKit

struct RootView: View {
    @EnvironmentObject var store: AppStore
    @State private var promptText = ""
    @State private var showSplash = true

    var body: some View {
        ZStack {
            TabView(selection: $store.tab) {
                tabStack(.home) { HomeView() }
                    .tabItem { Label("Home", systemImage: "house.fill") }.tag(AppTab.home)
                tabStack(.search) { SearchView() }
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(AppTab.search)
                tabStack(.library) { LibraryView() }
                    .tabItem { Label("Playlists", systemImage: "music.note.list") }.tag(AppTab.library)
                tabStack(.games) { GameStatsView() }
                    .tabItem { Label("Game", systemImage: "gamecontroller.fill") }.tag(AppTab.games)
                tabStack(.settings) { SettingsView() }
                    .tabItem { Label(L("Einstellungen"), systemImage: "gearshape.fill") }.tag(AppTab.settings)
            }
            .id(store.lang) // rebuild every text when the language changes

            if store.nowPlayingOpen {
                NowPlayingView()
                    // the full player is never squeezed above a keyboard
                    .ignoresSafeArea(.keyboard)
                    .transition(.move(edge: .bottom))
                    .zIndex(5)
            }

            // the one persistent YouTube player – glides to the video slot of the player screen
            PlayerLayer()
                .zIndex(6)

            ToastStack().zIndex(10)

            if showSplash {
                SplashView()
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
                    .zIndex(20)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            withAnimation(.easeOut(duration: 0.45)) { showSplash = false }
        }
        .background { Color.black.ignoresSafeArea() }
        .environment(\.coverTint, store.design.map { CoverTint(a: $0.a, b: $0.b) })
        // opening springs up; closing has no spring tail (it hung a moment at the bottom)
        .animation(store.nowPlayingOpen ? .spring(response: 0.42, dampingFraction: 0.88) : .easeOut(duration: 0.2), value: store.nowPlayingOpen)
        .animation(.easeInOut(duration: 0.25), value: store.current?.id)
        .sheet(item: $store.sheet) { kind in
            Group {
                switch kind {
                case .queue: QueueView()
                case .lyrics: LyricsView()
                }
            }
            .environmentObject(store)
            .environmentObject(store.clock)
            .presentationDetents([.medium, .large])
            .sheetGlass()
            .presentationCornerRadius(28)
        }
        .alert(store.prompt?.title ?? "", isPresented: Binding(get: { store.prompt != nil }, set: { if !$0 { store.prompt = nil } })) {
            TextField(store.prompt?.placeholder ?? "", text: $promptText)
            Button(store.prompt?.confirm ?? "OK") {
                let p = store.prompt
                store.prompt = nil
                p?.onSubmit(promptText)
            }
            Button(L("Abbrechen"), role: .cancel) { store.prompt = nil }
        }
        .alert(store.confirm?.title ?? "", isPresented: Binding(get: { store.confirm != nil }, set: { if !$0 { store.confirm = nil } })) {
            Button(store.confirm?.confirm ?? "OK", role: store.confirm?.danger == true ? .destructive : nil) {
                let c = store.confirm
                store.confirm = nil
                c?.onConfirm()
            }
            Button(L("Abbrechen"), role: .cancel) { store.confirm = nil }
        } message: {
            Text(store.confirm?.text ?? "")
        }
        .onChange(of: store.prompt?.id) { _, _ in promptText = store.prompt?.initial ?? "" }
        // light tick when switching tabs and opening / closing the player
        .onChange(of: store.tab) { _, _ in Haptics.touch(); dismissKeyboard() }
        .onChange(of: store.nowPlayingOpen) { _, open in
            Haptics.touch()
            // opening the player from Search (mini player tap) left the search keyboard on top of it
            if open { dismissKeyboard() }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func tabStack<V: View>(_ t: AppTab, @ViewBuilder _ content: () -> V) -> some View {
        NavigationStack(path: store.pathBinding(t)) {
            // each navigation page gets the ambient glass backdrop (navigation pages are opaque otherwise)
            content()
                .background { AmbientBackground() }
                .navigationDestination(for: Route.self) { RouteView(route: $0).background { AmbientBackground() } }
                .toolbar(.hidden, for: .navigationBar)
        }
        // bottom player: pinned right above the tab bar; scroll content is inset so nothing gets covered
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.current != nil {
                MiniPlayer()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .opacity(store.nowPlayingOpen ? 0 : 1)
            }
        }
    }
}

struct RouteView: View {
    var route: Route
    var body: some View {
        Group {
            switch route {
            case .artist(let id, let title): ArtistView(id: id, title: title)
            case .collection(let id, let title): CollectionView(id: id, title: title)
            case .playlist(let id): PlaylistDetailView(id: id)
            case .genre(let id): GenreView(id: id)
            case .favorites: FavoritesView()
            case .recent: RecentView()
            case .daily: DailyPlaylistView()
            case .settings(let page): SettingsPageView(page: page)
            }
        }
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}

// MARK: player layer

struct PlayerLayer: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        // The video is never shown (saves space, no YouTube overlays). The web view must stay in the
        // view hierarchy and rendered, otherwise iOS stops playback – so it is tiny and practically invisible.
        PlayerWebView(webView: store.engine.webView)
            .frame(width: 64, height: 36)
            .opacity(0.011)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

struct PlayerWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.clipsToBounds = true
        webView.frame = v.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        v.addSubview(webView)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) {
        if webView.superview !== v {
            webView.removeFromSuperview()
            webView.frame = v.bounds
            v.addSubview(webView)
        }
    }
}

// MARK: toasts

struct ToastStack: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        VStack(spacing: 8) {
            ForEach(store.toasts) { t in
                HStack(spacing: 10) {
                    Image(systemName: t.kind == .error ? "exclamationmark.circle.fill" : t.kind == .success ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(t.kind == .error ? Color.red : t.kind == .success ? store.accentInk : Color.dim)
                    Text(t.text).font(.system(size: 14, weight: .medium)).lineLimit(2)
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .glass(22, strong: true)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { Haptics.touch(); store.toasts.removeAll { $0.id == t.id } }
            }
            Spacer()
        }
        .padding(.top, 6)
        .padding(.horizontal, 20)
    }
}
