import SwiftUI
import AVKit

// Mini player + full player screen (desktop: player bar, Aside "Now playing", Fullscreen, ModeSwitch).

struct MiniPlayer: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    CoverImage(id: t.id, radius: 10).frame(width: 46, height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 6) {
                            if store.settings.mode != .normal {
                                Text(store.settings.mode == .slowed ? "SLOWED" : "SPEED")
                                    .font(.system(size: 9, weight: .heavy)).tracking(0.8)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Capsule().fill(store.accentColor.opacity(0.25)))
                                    .foregroundStyle(store.accentColor)
                            }
                            Text(p.artist).font(.system(size: 12.5)).foregroundStyle(Color.dim).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Button { store.toggle() } label: {
                        ZStack {
                            if store.buffering && !store.playing {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: store.playing ? "pause.fill" : "play.fill").font(.system(size: 21, weight: .bold))
                            }
                        }
                        .frame(width: 42, height: 42)
                    }
                    Button { Task { await store.next() } } label: {
                        Image(systemName: "forward.fill").font(.system(size: 18, weight: .bold)).frame(width: 38, height: 42)
                    }
                }
                .foregroundStyle(Color.ink)
                .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 7)

                GeometryReader { g in
                    Capsule().fill(Color.white.opacity(0.1))
                        .overlay(alignment: .leading) {
                            Capsule().fill(store.accentColor)
                                .frame(width: g.size.width * CGFloat(store.duration > 0 ? min(1, store.position / store.duration) : 0))
                        }
                }
                .frame(height: 2.5)
                .padding(.horizontal, 14)
                .padding(.bottom, 4)
            }
            .glass(22, strong: true)
            .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
            .contentShape(Rectangle())
            .onTapGesture { store.nowPlayingOpen = true }
            .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                if v.translation.height < -30 { store.nowPlayingOpen = true }
                else if v.translation.width < -60 { Task { await store.next() } }
                else if v.translation.width > 60 { store.prev() }
            })
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject var store: AppStore
    @State private var drag: CGFloat = 0
    @State private var scrubbing: Double? = nil

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            ZStack {
                backdrop(t)
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 10)
                    mediaCard(t)
                    Spacer(minLength: 18)
                    titleRow(t, p)
                    progress.padding(.top, 18)
                    transport.padding(.top, 10)
                    ModeSwitch().padding(.top, 14)
                    Spacer(minLength: 12)
                    bottomRow(t)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 8)
            }
            .offset(y: max(0, drag))
            .gesture(DragGesture().onChanged { v in
                if v.translation.height > 0 { drag = v.translation.height }
            }.onEnded { v in
                if v.translation.height > 140 || v.predictedEndTranslation.height > 380 { store.nowPlayingOpen = false }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { drag = 0 }
            })
        }
    }

    private func backdrop(_ t: Track) -> some View {
        ZStack {
            Color.black
            CoverImage(id: t.id, radius: 0)
                .blur(radius: 60).saturation(1.6).opacity(0.55)
                .scaleEffect(1.3)
            LinearGradient(colors: [store.accentColor.opacity(0.28), .black.opacity(0.35), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            if store.settings.theme == .space { StarField().opacity(0.6) }
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack {
            Button { store.nowPlayingOpen = false } label: {
                Image(systemName: "chevron.down").font(.system(size: 18, weight: .bold)).frame(width: 40, height: 40).glass(20)
            }
            Spacer()
            VStack(spacing: 2) {
                Text(L("Läuft gerade").uppercased()).font(.system(size: 11, weight: .bold)).tracking(1.4).foregroundStyle(Color.faint)
                Text(modeLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(store.accentColor)
            }
            Spacer()
            if let t = store.current {
                Menu { TrackMenuItems(track: t) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold)).frame(width: 40, height: 40).glass(20)
                }
            }
        }
        .foregroundStyle(Color.ink)
        .padding(.top, 6)
    }

    private var modeLabel: String {
        switch store.settings.mode {
        case .normal: return "Normal"
        case .slowed: return "Slowed + Reverb · \(String(format: "%.2f", store.settings.slowedRate))×"
        case .speed: return "Speed Up · \(String(format: "%.2f", store.settings.speedRate))×"
        }
    }

    private func mediaCard(_ t: Track) -> some View {
        GeometryReader { g in
            ZStack {
                CoverImage(id: t.id, radius: 18, big: true)
                if store.buffering && !store.playing {
                    ProgressView().tint(.white).scaleEffect(1.3)
                }
            }
            .frame(width: g.size.width, height: g.size.width * 9 / 16)
            .shadow(color: store.accentColor.opacity(0.35), radius: 30, y: 12)
            .background(GeometryReader { inner in
                Color.clear
                    .onAppear { store.videoRect = inner.frame(in: .global) }
                    .onChange(of: inner.frame(in: .global)) { _, f in store.videoRect = f }
            })
            .onTapGesture { store.toggle() }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
    }

    private func titleRow(_ t: Track, _ p: (title: String, artist: String)) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(p.title).font(.system(size: 23, weight: .bold)).lineLimit(2)
                Button {
                    if let cid = t.channelId, !cid.isEmpty { store.open(.artist(id: cid, title: p.artist)) }
                } label: {
                    Text(p.artist).font(.system(size: 16)).foregroundStyle(Color.dim).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button { store.toggleFavorite(t) } label: {
                Image(systemName: store.isFav(t.id) ? "heart.fill" : "heart")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(store.isFav(t.id) ? store.accentColor : Color.ink)
                    .frame(width: 44, height: 44)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
    }

    private var progress: some View {
        let dur = max(store.duration, 1)
        let shown = scrubbing ?? store.position
        return VStack(spacing: 6) {
            GeometryReader { g in
                let frac = CGFloat(min(1, max(0, shown / dur)))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15)).frame(height: scrubbing == nil ? 5 : 8)
                    Capsule().fill(LinearGradient(colors: [store.accentColor, Color(rgb: accent2(store.accent))], startPoint: .leading, endPoint: .trailing))
                        .frame(width: g.size.width * frac, height: scrubbing == nil ? 5 : 8)
                    Circle().fill(.white).frame(width: scrubbing == nil ? 12 : 18, height: scrubbing == nil ? 12 : 18)
                        .offset(x: g.size.width * frac - (scrubbing == nil ? 6 : 9))
                        .shadow(color: .black.opacity(0.3), radius: 3)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    scrubbing = Double(min(1, max(0, v.location.x / g.size.width))) * dur
                }.onEnded { _ in
                    if let s = scrubbing { store.seek(s) }
                    scrubbing = nil
                })
                .animation(.easeOut(duration: 0.15), value: scrubbing == nil)
            }
            .frame(height: 22)
            HStack {
                Text(fmtTime(shown))
                Spacer()
                Text(store.duration > 0 ? "-" + fmtTime(max(0, store.duration - shown)) : "--:--")
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.faint)
        }
    }

    private var transport: some View {
        HStack {
            Button { store.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(store.settings.shuffle ? store.accentColor : Color.dim)
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button { store.prev() } label: {
                Image(systemName: "backward.fill").font(.system(size: 30)).frame(width: 60, height: 60)
            }
            Spacer()
            Button { store.toggle() } label: {
                ZStack {
                    Circle().fill(.white).frame(width: 76, height: 76)
                        .shadow(color: store.accentColor.opacity(0.6), radius: 18)
                    if store.buffering && !store.playing {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 32, weight: .bold)).foregroundStyle(.black)
                            .offset(x: store.playing ? 0 : 2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            Spacer()
            Button { Task { await store.next() } } label: {
                Image(systemName: "forward.fill").font(.system(size: 30)).frame(width: 60, height: 60)
            }
            Spacer()
            Button { store.cycleRepeat() } label: {
                Image(systemName: store.settings.repeatMode == .one ? "repeat.1" : "repeat").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(store.settings.repeatMode == .off ? Color.dim : store.accentColor)
                    .frame(width: 44, height: 44)
            }
        }
        .foregroundStyle(Color.ink)
    }

    private func bottomRow(_ t: Track) -> some View {
        HStack {
            Button { store.sheet = .lyrics } label: {
                Image(systemName: "quote.bubble").font(.system(size: 19)).frame(width: 46, height: 40)
            }
            Spacer()
            AirPlayButton().frame(width: 46, height: 40)
            Spacer()
            ShareLink(item: ytWatchURL(t.id)) {
                Image(systemName: "square.and.arrow.up").font(.system(size: 19)).frame(width: 46, height: 40)
            }
            Spacer()
            Button { store.sheet = .queue } label: {
                Image(systemName: "list.bullet").font(.system(size: 19)).frame(width: 46, height: 40)
            }
        }
        .foregroundStyle(Color.dim)
        .padding(.horizontal, 8)
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.62)
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

// MARK: playback modes (desktop: ModeSwitch with hover tempo slider)

struct ModeSwitch: View {
    @EnvironmentObject var store: AppStore
    @Namespace private var ns

    private func tip(_ m: PlayMode) -> String {
        switch m {
        case .normal: return L("Originaltempo")
        case .slowed: return L("Langsamer, tiefer, mit Hall")
        case .speed: return L("Schneller und höher")
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(PlayMode.allCases) { m in
                    let on = store.settings.mode == m
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { store.setMode(m) }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: m == .normal ? "waveform" : m == .slowed ? "tortoise.fill" : "hare.fill")
                                .font(.system(size: 13, weight: .bold))
                            Text(m == .normal ? "Normal" : m == .slowed ? "Slowed" : "Speed Up")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(on ? Color.black : Color.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            if on {
                                Capsule().fill(LinearGradient(colors: [store.accentColor, Color(rgb: accent2(store.accent))], startPoint: .leading, endPoint: .trailing))
                                    .matchedGeometryEffect(id: "mode", in: ns)
                                    .shadow(color: store.accentColor.opacity(0.5), radius: 10)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(tip(m))
                }
            }
            .padding(4)
            .glass(26)

            if store.settings.mode != .normal {
                let m = store.settings.mode
                let range = RATE_RANGE[m] ?? 0.75...1.4
                HStack(spacing: 10) {
                    Image(systemName: "metronome").font(.system(size: 13)).foregroundStyle(Color.faint)
                    Slider(value: Binding(
                        get: { m == .slowed ? store.settings.slowedRate : store.settings.speedRate },
                        set: { v in
                            let r = (v * 100).rounded() / 100
                            if m == .slowed { store.settings.slowedRate = r } else { store.settings.speedRate = r }
                        }), in: range, step: 0.01)
                    Text(String(format: "%.2f×", m == .slowed ? store.settings.slowedRate : store.settings.speedRate))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Color.dim).frame(width: 46)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
                if m == .slowed {
                    HStack(spacing: 10) {
                        Image(systemName: "dot.radiowaves.right").font(.system(size: 13)).foregroundStyle(Color.faint)
                        Slider(value: Binding(get: { store.settings.reverb }, set: { store.settings.reverb = ($0 * 100).rounded() / 100 }), in: 0...0.6, step: 0.01)
                        Text(L("Hall {n} %", ["n": Int((store.settings.reverb * 100).rounded())]))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Color.dim).frame(width: 66)
                    }
                    .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.settings.mode)
    }
}

// MARK: queue

struct QueueView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        NavigationStack {
            List {
                if let cur = store.current {
                    Section(L("Läuft gerade")) {
                        QueueLine(track: cur, current: true)
                    }
                }
                let upcoming = store.index >= 0 ? Array(store.queue.suffix(from: min(store.queue.count, store.index + 1))) : []
                Section {
                    ForEach(Array(upcoming.enumerated()), id: \.offset) { i, t in
                        QueueLine(track: t, current: false)
                            .contentShape(Rectangle())
                            .onTapGesture { store.playAt(store.index + 1 + i) }
                    }
                    .onMove { store.moveUpcoming(from: $0, to: $1) }
                    .onDelete { store.removeUpcoming(at: $0) }
                    if upcoming.isEmpty {
                        Text(store.settings.autoplay ? L("Autoplay spielt danach ähnliche Songs.") : L("Die Warteschlange ist leer."))
                            .font(.footnote).foregroundStyle(Color.dim)
                    }
                } header: {
                    Text(L("Als Nächstes") + (upcoming.isEmpty ? "" : " · \(upcoming.count)"))
                }
                if store.settings.autoplay {
                    Section {
                        Button {
                            Task { await store.extendAutoplay() }
                        } label: {
                            Label(store.autoplayLoading ? L("Lädt …") : L("Ähnliche Songs anhängen"), systemImage: "sparkles")
                        }
                        .disabled(store.autoplayLoading)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .navigationTitle(L("Warteschlange"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Leeren")) { store.clearUpcoming() }.disabled(store.queue.count <= store.index + 1)
                }
            }
        }
    }
}

private struct QueueLine: View {
    @EnvironmentObject var store: AppStore
    var track: Track
    var current: Bool
    var body: some View {
        let p = prettify(track)
        HStack(spacing: 12) {
            CoverImage(id: track.id, radius: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(current ? store.accentColor : Color.ink)
                Text(p.artist).font(.system(size: 13)).foregroundStyle(Color.dim).lineLimit(1)
            }
            Spacer()
            if current { EqBars(playing: store.playing, color: store.accentColor) }
        }
        .listRowBackground(Color.white.opacity(0.05))
    }
}

// MARK: lyrics

struct LyricsView: View {
    @EnvironmentObject var store: AppStore
    @State private var lyrics: Lyrics? = nil
    @State private var lines: [LyricLine] = []
    @State private var state = 0 // 0 loading, 1 done, 2 none, 3 error
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Group {
                if let t = store.current {
                    content(t)
                        .task(id: t.id) { await load(t) }
                } else {
                    Text(L("Nichts wird abgespielt")).foregroundStyle(Color.dim)
                }
            }
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private func content(_ t: Track) -> some View {
        switch state {
        case 0:
            ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        case 2, 3:
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(Color.faint)
                Text(state == 2 ? L("Keine Lyrics gefunden") : error).foregroundStyle(Color.dim).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        default:
            if !lines.isEmpty {
                synced
            } else {
                ScrollView {
                    Text(lyrics?.plain ?? "").font(.system(size: 19, weight: .semibold)).lineSpacing(8)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(22)
                    footer
                }
            }
        }
    }

    private var footer: some View {
        Text(L("Quelle: {s}", ["s": "lrclib.net · " + (lyrics?.match ?? "")])).font(.caption).foregroundStyle(Color.faint).padding(.bottom, 30)
    }

    private var synced: some View {
        let pos = store.position + 0.25
        let cur = lines.lastIndex { $0.t <= pos } ?? -1
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(.system(size: i == cur ? 26 : 22, weight: .bold))
                            .foregroundStyle(i == cur ? Color.ink : (i < cur ? Color.white.opacity(0.35) : Color.white.opacity(0.5)))
                            .shadow(color: i == cur ? store.accentColor.opacity(0.7) : .clear, radius: 12)
                            .id(i)
                            .onTapGesture { store.seek(l.t) }
                            .animation(.easeOut(duration: 0.25), value: cur)
                    }
                    footer
                }
                .padding(.horizontal, 22).padding(.vertical, 30)
            }
            .onChange(of: cur) { _, c in
                if c >= 0 { withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(c, anchor: .center) } }
            }
        }
    }

    private func load(_ t: Track) async {
        state = 0
        lines = []
        do {
            let l = try await LyricsService.fetch(title: t.title, artist: t.artist, duration: store.duration > 0 ? store.duration : t.duration)
            if Task.isCancelled { return }
            lyrics = l
            if let s = l?.synced { lines = LyricsService.parseLrc(s) }
            state = (l == nil || (l?.synced == nil && l?.plain == nil)) ? 2 : 1
        } catch {
            if Task.isCancelled { return }
            self.error = error.localizedDescription
            state = 3
        }
    }
}
