import SwiftUI
import AVKit
import MediaPlayer

// Bottom player + full player screen.
// Desktop mapping: bottom player bar → MiniPlayer above the tab bar; right "Now playing" panel with
// tabs (Now playing / Queue / Lyrics), mode cards and up-next → NowPlayingView.

// MARK: - progress (observes only the playback clock, so the 0.5 s ticks don't re-render whole screens)

struct PlayerProgress: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var clock: PlaybackClock
    @State private var scrubbing: Double? = nil

    var body: some View {
        let dur = max(clock.duration, 1)
        let shown = scrubbing ?? clock.position
        return VStack(spacing: 4) {
            GeometryReader { g in
                let frac = CGFloat(min(1, max(0, shown / dur)))
                let h: CGFloat = scrubbing == nil ? 4 : 10
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.22))
                    Rectangle().fill(Color.white.opacity(scrubbing == nil ? 0.75 : 1)).frame(width: max(0, g.size.width * frac))
                }
                .frame(height: h)
                .clipShape(Capsule())
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    scrubbing = Double(min(1, max(0, v.location.x / g.size.width))) * dur
                }.onEnded { _ in
                    if let s = scrubbing { store.seek(s) }
                    scrubbing = nil
                })
                // light ticks while scrubbing: on grab and every 5 % of the song
                .onChange(of: scrubbing.map { Int($0 / max(dur, 1) * 20) }) { _, b in if b != nil { Haptics.tick() } }
                .animation(DS.A.quick, value: scrubbing == nil)
            }
            .frame(height: 22)
            HStack {
                Text(fmtTime(shown))
                Spacer()
                Text(clock.duration > 0 ? fmtTime(clock.duration) : "--:--")
            }
            .font(DS.F.caption.monospacedDigit())
            .foregroundStyle(DS.C.text2)
        }
    }

}

// MARK: - bottom player

struct MiniPlayer: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            VStack(spacing: 0) {
                WaveLine(active: !store.nowPlayingOpen).frame(height: 30).padding(.horizontal, -10).padding(.bottom, -4)
                HStack(spacing: 12) {
                    CoverImage(id: t.id, radius: 11).frame(width: 48, height: 48)
                        .mixPulse(11)
                        .id(t.id).transition(.opacity)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.stage(15.5)).tracking(-0.3).lineLimit(1)
                        HStack(spacing: 6) {
                            if store.settings.mode != .normal {
                                Text(store.settings.mode == .slowed ? "Slowed" : "Nightcore").font(.system(size: 13, weight: .semibold)).foregroundStyle(store.accentInk)
                                    .fixedSize()
                            }
                            Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button { store.toggle() } label: {
                        ZStack {
                            if store.buffering && !store.playing {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: store.playing ? "pause.fill" : "play.fill")
                                    .font(.system(size: 20, weight: .bold))
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .frame(width: 40, height: 44)
                    }
                    Button { Task { await store.next() } } label: {
                        Image(systemName: "forward.fill").font(.system(size: 17, weight: .bold)).frame(width: 36, height: 44)
                    }
                }
                .buttonStyle(PressScale())
                .foregroundStyle(DS.C.text)
                .padding(.leading, 6).padding(.trailing, 6).padding(.vertical, 4)
                MiniProgress().padding(.horizontal, 6).padding(.top, 4)
            }
            .background {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.72), location: 0.3), .init(color: .black.opacity(0.94), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .padding(.horizontal, -10).padding(.top, -18)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
            .overlay {
                if store.mixFx != nil {
                    MixFxOverlay(radius: 26, variant: .bar, rippleAt: UnitPoint(x: 0.095, y: 0.53), rippleBase: 24)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { Haptics.touch(); store.nowPlayingOpen = true }
            .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                if v.translation.height < -30 { store.nowPlayingOpen = true }
                else if v.translation.width < -60 { Task { await store.next() } }
                else if v.translation.width > 60 { store.prev() }
            })
            .animation(DS.A.smooth, value: t.id)
        }
    }
}

/** the song's position as one hair line (observes only the clock) */
struct MiniProgress: View {
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        let f = clock.duration > 0 ? min(1, max(0, clock.position / clock.duration)) : 0
        Capsule().fill(Color.white.opacity(0.16)).frame(height: 2)
            .overlay(alignment: .leading) {
                GeometryReader { g in Capsule().fill(Color.white.opacity(0.85)).frame(width: g.size.width * CGFloat(f)) }
            }
            .allowsHitTesting(false)
    }
}

// MARK: - full player

enum NPTab { case cover, queue, lyrics }

struct NowPlayingView: View {
    @EnvironmentObject var store: AppStore
    // @GestureState resets itself when the gesture is cancelled (keyboard, interruption, view update);
    // with @State a cancelled drag never got its onEnded and the player stayed pushed down at the bottom
    @GestureState(resetTransaction: Transaction(animation: DS.A.spring)) private var drag: CGFloat = 0
    @State private var tab: NPTab = .cover
    // closing: the player slides down from where the finger left it in one short ease-out and only then
    // goes away (the removal spring after a drag used to settle slowly at the bottom – a visible hang)
    @State private var shut: CGFloat = 0
    @State private var closing = false
    @State private var game: GSLaunch? = nil
    @State private var gameLoading = false

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            VStack(spacing: 0) {
                grabber
                if tab == .cover {
                    // the cover lies in the backdrop; tapping it plays / pauses
                    Color.clear.contentShape(Rectangle()).onTapGesture { Haptics.touch(); store.toggle() }
                    titleRow(t, p)
                    WaveLine().frame(height: 46).padding(.horizontal, -26).padding(.bottom, -8)
                } else {
                    // lyrics and queue: the artwork folds into the corner
                    compactRow(t, p).padding(.top, 2)
                    Group {
                        if tab == .queue { QueuePanel() } else { LyricsPanel() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 10)
                    .transition(.opacity)
                }
                PlayerProgress().padding(.top, 12)
                transport.padding(.top, 4)
                FxRow().padding(.top, 12)
                bottomBar.padding(.top, 10)
            }
            .padding(.horizontal, 26)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.glassLite, true)
            .background { backdrop(t) }
            .overlay {
                if store.mixFx != nil {
                    MixFxOverlay(radius: 48, variant: .full)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
            }
            .offset(y: max(0, drag) + shut)
            .simultaneousGesture(DragGesture().updating($drag) { v, state, _ in
                // pull down from the upper part of the screen to close
                if closesPlayer(v) { state = v.translation.height }
            }.onEnded { v in
                let d = closesPlayer(v) ? v.translation.height : 0
                if d > 140 || (d > 0 && v.predictedEndTranslation.height > 380) { close(from: d) }
            })
            .fullScreenCover(item: $game) { g in
                LyricsGameView(lines: g.lines, trackId: g.track.id)
                    .environmentObject(store)
                    .environmentObject(store.clock)
            }
        }
    }

    private func close(from d: CGFloat = 0) {
        guard !closing else { return }
        closing = true
        let h = UIScreen.main.bounds.height
        // the rest of the way, faster the further the finger already pulled it
        let dur = 0.28 * Double(max(0.4, 1 - d / h))
        withAnimation(.timingCurve(0.25, 0.5, 0.35, 1, duration: dur)) { shut = h }
        DispatchQueue.main.asyncAfter(deadline: .now() + dur) {
            store.nowPlayingOpen = false
        }
    }

    private func closesPlayer(_ v: DragGesture.Value) -> Bool {
        v.startLocation.y < (tab == .cover ? 520 : 110) && v.translation.height > 0 && abs(v.translation.height) > abs(v.translation.width)
    }

    private func backdrop(_ t: Track) -> some View {
        let d = store.design
        let stars = d?.id == "stars"
        return ZStack {
            Color.black
            if let d { DesignBackdrop(d: d) }
            BlurredCover(id: t.id, amount: 0.2, saturation: store.colorful ? 2.1 : 0)
                .scaleEffect(1.3)
                .opacity(stars ? 0.08 : d != nil ? 0.22 : store.colorful ? 0.85 : 0.45)
            LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.62), .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
            if !stars && store.colorful {
                RadialGradient(colors: [store.glowA.opacity(0.38), store.glowA.opacity(0.14), .clear], center: UnitPoint(x: 1, y: 0.05), startRadius: 0, endRadius: 460)
                RadialGradient(colors: [store.glowB.opacity(0.32), store.glowB.opacity(0.11), .clear], center: UnitPoint(x: 0, y: 0.95), startRadius: 0, endRadius: 460)
            }
            if stars { StarsSky(react: store.settings.bgReact / 100) } else { PlaybackGlow(strength: 1.4) }
            if store.settings.theme == .space && d == nil { StarField().opacity(0.6) }
            if tab == .cover {
                GeometryReader { g in
                    StageArt(id: t.id).frame(width: g.size.width, height: min(g.size.width * 1.28, g.size.height * 0.64))
                }
                .transition(.opacity)
            }
        }
        .clipped()
        .ignoresSafeArea()
    }

    private var grabber: some View {
        Button { close() } label: {
            Capsule().fill(Color.white.opacity(0.4)).frame(width: 38, height: 5)
                .frame(maxWidth: .infinity).frame(height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainPress())
        .accessibilityLabel(L("Player schließen"))
    }

    private func titleRow(_ t: Track, _ p: (title: String, artist: String)) -> some View {
        HStack(spacing: 10) {
            names(t, p, size: 34)
            actions(t)
        }
    }

    private func compactRow(_ t: Track, _ p: (title: String, artist: String)) -> some View {
        HStack(spacing: 12) {
            CoverImage(id: t.id, radius: 8, big: true)
                .frame(width: 60, height: 60)
                .onTapGesture { Haptics.touch(); withAnimation(DS.A.spring) { tab = .cover } }
            names(t, p, size: 17)
            actions(t)
        }
    }

    private func names(_ t: Track, _ p: (title: String, artist: String), size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(p.title).font(.stage(size)).tracking(-size * 0.035).lineLimit(size > 20 ? 2 : 1).minimumScaleFactor(0.6)
            Button {
                if let cid = t.channelId, !cid.isEmpty { store.open(.artist(id: cid, title: p.artist)) }
            } label: {
                Text(p.artist).font(.system(size: size > 20 ? 19 : 15, weight: .medium)).foregroundStyle(DS.C.text2).lineLimit(1)
            }
            .buttonStyle(PlainPress())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(_ t: Track) -> some View {
        HStack(spacing: 10) {
            Button { store.toggleFavorite(t) } label: {
                Image(systemName: store.isFav(t.id) ? "heart.fill" : "heart")
                    .contentTransition(.symbolEffect(.replace))
                    .modifier(RoundIcon())
            }
            .accessibilityLabel(store.isFav(t.id) ? L("Aus Favoriten entfernen") : L("Zu Favoriten hinzufügen"))
            Menu { TrackMenuItems(track: t) } label: {
                Image(systemName: "ellipsis").modifier(RoundIcon())
            }
        }
        .buttonStyle(PressScale())
    }

    private struct RoundIcon: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.16)))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Button { store.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(store.settings.shuffle ? store.accentInk : Color.white.opacity(0.5))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Shuffle")
            Spacer(minLength: 0)
            Button { store.prev() } label: {
                Image(systemName: "backward.fill").font(.system(size: 30)).frame(width: 64, height: 64)
            }
            .accessibilityLabel(L("Zurück"))
            Spacer(minLength: 0)
            Button { store.toggle() } label: {
                ZStack {
                    if store.buffering && !store.playing {
                        ProgressView().tint(.white).scaleEffect(1.5)
                    } else {
                        Image(systemName: store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 46))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 76, height: 72)
            }
            .accessibilityLabel(store.playing ? L("Pause") : L("Abspielen"))
            Spacer(minLength: 0)
            Button { Task { await store.next() } } label: {
                Image(systemName: "forward.fill").font(.system(size: 30)).frame(width: 64, height: 64)
            }
            .accessibilityLabel(L("Weiter"))
            Spacer(minLength: 0)
            Button { store.cycleRepeat() } label: {
                Image(systemName: store.settings.repeatMode == .one ? "repeat.1" : "repeat").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(store.settings.repeatMode == .off ? Color.white.opacity(0.5) : store.accentInk)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(L("Wiederholen"))
        }
        .buttonStyle(PressScale())
        .foregroundStyle(DS.C.text)
    }

    private var bottomBar: some View {
        // four equal places, so the row stays centred
        HStack(spacing: 0) {
            tabButton(.lyrics, "quote.bubble", "Lyrics").frame(maxWidth: .infinity)
            gameButton.frame(maxWidth: .infinity)
            AirPlayButton().frame(width: 44, height: 44).frame(maxWidth: .infinity)
            tabButton(.queue, "list.bullet", L("Warteschlange")).frame(maxWidth: .infinity)
        }
    }

    /** opens the lyrics game with the playing song */
    private var gameButton: some View {
        Button {
            guard !gameLoading, let t = store.current else { return }
            gameLoading = true
            Task {
                let g = await GSLaunch.load(t, store)
                gameLoading = false
                if store.nowPlayingOpen { game = g }
            }
        } label: {
            ZStack {
                if gameLoading {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "gamecontroller.fill").font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(L("Lyrics Game"))
    }

    /** opens the lyrics / the queue; a second tap brings the artwork back */
    private func tabButton(_ tb: NPTab, _ icon: String, _ label: String) -> some View {
        let on = tab == tb
        return Button { withAnimation(DS.A.spring) { tab = on ? .cover : tb } } label: {
            Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.white.opacity(on ? 1 : 0.6))
                .frame(width: 40, height: 34)
                .overlay(alignment: .bottom) { Capsule().fill(.white).frame(width: on ? 18 : 0, height: 2) }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** small circular progress (downloads) */
struct ProgressRing: View {
    var value: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 2)
            Circle().trim(from: 0, to: max(0.04, min(1, value)))
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

// MARK: - volume (real system volume) + AirPlay

/** MPVolumeView = the iPhone's real media volume (apps cannot set it any other way) */
struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.tintColor = .white
        v.setVolumeThumbImage(SystemVolumeSlider.thumb, for: .normal)
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) {}

    private static let thumb: UIImage = {
        let s = CGSize(width: 14, height: 14)
        return UIGraphicsImageRenderer(size: s).image { ctx in
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: s))
        }
    }()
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

// MARK: - queue

/** inline queue (player tab) – also used by the queue sheet */
struct QueuePanel: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let start = min(store.queue.count, store.index + 1)
        let upcoming = store.index >= 0 ? Array(store.queue[start...]) : []
        List {
            if let cur = store.current {
                Section(L("Läuft gerade")) {
                    QueueLine(track: cur, current: true)
                }
            }
            Section {
                ForEach(Array(upcoming.enumerated()), id: \.offset) { i, t in
                    QueueLine(track: t, current: false)
                        .contentShape(Rectangle())
                        .onTapGesture { Haptics.touch(); store.playAt(start + i) }
                }
                .onMove { store.moveUpcoming(from: $0, to: $1) }
                .onDelete { store.removeUpcoming(at: $0) }
                if upcoming.isEmpty {
                    Text(store.settings.autoplay ? L("Autoplay spielt danach ähnliche Songs.") : L("Die Warteschlange ist leer."))
                        .font(.footnote).foregroundStyle(DS.C.text2)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            } header: {
                HStack {
                    Text(L("Als Nächstes") + (upcoming.isEmpty ? "" : " · \(upcoming.count)"))
                    Spacer()
                    if !upcoming.isEmpty {
                        Button(L("Leeren")) { store.clearUpcoming() }.font(.footnote.weight(.semibold))
                    }
                }
            }
            if store.settings.autoplay {
                Section {
                    Button {
                        Task { _ = await store.extendAutoplay() }
                    } label: {
                        Label(store.autoplayLoading ? L("Lädt …") : L("Ähnliche Songs anhängen"), systemImage: "sparkles")
                    }
                    .disabled(store.autoplayLoading)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

struct QueueView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        NavigationStack {
            QueuePanel()
                .navigationTitle(L("Warteschlange"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarLeading) { EditButton() } }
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
                    .foregroundStyle(current ? store.accentInk : DS.C.text)
                HStack(spacing: 6) {
                    Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
                    if current { SongFileStatus() }
                }
            }
            Spacer()
            if current { EqBars(playing: store.playing, color: DS.C.live) }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 24, bottom: 6, trailing: 20))
    }
}

// MARK: - lyrics

/** inline synced lyrics (player tab) – also used by the lyrics sheet */
struct LyricsPanel: View {
    @EnvironmentObject var store: AppStore
    @State private var lyrics: Lyrics? = nil
    @State private var lines: [LyricLine] = []
    @State private var state = 0 // 0 loading, 1 done, 2 none, 3 error
    @State private var error = ""
    @State private var userScrolled = Date.distantPast
    @State private var cinema = false
    /** the video length the lines were moved for (the real one is known only once the player has loaded) */
    @State private var syncedFor = 0.0
    @EnvironmentObject var clock: PlaybackClock

    var body: some View {
        Group {
            if let t = store.current {
                content
                    .task(id: t.id) { await load(t) }
                    // the player reports the video's real length a moment after the song changed: line the lyrics up again
                    .task(id: "\(t.id)|\(Int((clock.duration * 2).rounded()))") { await resync(t) }
            } else {
                Text(L("Nichts wird abgespielt")).foregroundStyle(DS.C.text2)
            }
        }
    }

    private func pill(_ title: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button { Haptics.touch(); act() } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .glassButton(Capsule()) {
                    Capsule().fill(.white.opacity(0.16))
                }
        }
        .buttonStyle(PlainPress())
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        switch state {
        case 0:
            ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        case 2, 3:
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble").font(.largeTitle).foregroundStyle(DS.C.text3)
                Text(state == 2 ? L("Keine Lyrics gefunden") : error).foregroundStyle(DS.C.text2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        default:
            if !lines.isEmpty {
                VStack(spacing: 4) {
                    if store.settings.lyricsCinema {
                        pill(L("Kino"), "film") { cinema = true }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    synced
                }
                    .fullScreenCover(isPresented: $cinema) {
                        CinemaLyricsView(lines: lines)
                            .environmentObject(store)
                            .environmentObject(clock)
                    }
            } else {
                ScrollView {
                    Text(lyrics?.plain ?? "").font(.system(size: 18, weight: .semibold)).lineSpacing(8)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    footer
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var footer: some View {
        Text(L("Quelle: {s}", ["s": "lrclib.net · " + (lyrics?.match ?? "")])).font(.caption).foregroundStyle(DS.C.text3).padding(.bottom, 30)
    }

    private var synced: some View {
        let pos = clock.position + 0.25
        let cur = lines.lastIndex { $0.t <= pos } ?? -1
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                        // key words (fire, ice, God …) in their own colours with an icon, like on the desktop
                        (l.text.isEmpty ? Text("♪") : LyricFx.text(l.text, alpha: i == cur ? 1 : 0.6, iconSize: 24))
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(i == cur ? DS.C.text : Color.white.opacity(i < cur ? 0.25 : 0.4))
                            .shadow(color: (i == cur ? LyricFx.glow(l.text) : nil)?.opacity(0.75) ?? .clear, radius: 12)
                            .scaleEffect(i == cur ? 1 : 0.95, anchor: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                            .onTapGesture { Haptics.touch(); store.seek(l.t) }
                            .animation(DS.A.smooth, value: cur)
                    }
                    footer
                }
                .padding(.vertical, 16)
            }
            .scrollIndicators(.hidden)
            // free scrolling: auto-follow pauses for 4 s after the user scrolls
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in userScrolled = Date() })
            .onChange(of: cur) { _, c in
                guard c >= 0, Date().timeIntervalSince(userScrolled) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(c, anchor: .center) }
            }
        }
    }

    /** the lines on this video: moved at once by what is known, then by what its audio says (intro, a break) */
    private func place(_ l: Lyrics, _ t: Track, _ played: Double) async {
        syncedFor = played
        lines = LyricSync.quickLines(l, trackId: t.id, played: played)
        if LyricSync.extra(l, played: played) != nil {
            let synced = await LyricSync.syncedLines(l, track: t, played: played)
            if !Task.isCancelled && store.current?.id == t.id && syncedFor == played { lines = synced }
        }
    }

    /** the real length came in and differs from the one the lines were moved for */
    private func resync(_ t: Track) async {
        let d = clock.duration
        guard let l = lyrics, l.synced != nil, store.current?.id == t.id, d > 0, syncedFor > 0, abs(d - syncedFor) >= 0.5 else { return }
        await place(l, t, d)
    }

    private func load(_ t: Track) async {
        state = 0
        lines = []
        lyrics = nil
        syncedFor = 0
        do {
            // store.duration may still be the song before's right after a change: the track's own length first
            let played = t.duration > 0 ? t.duration : store.duration
            let l = try await LyricsService.fetch(title: t.title, artist: t.artist, duration: played)
            if Task.isCancelled { return }
            lyrics = l
            state = (l == nil || (l?.synced == nil && l?.plain == nil)) ? 2 : 1
            // the player's length, once it is there, is the exact one
            let len = store.current?.id == t.id && clock.duration > 0 && abs(clock.duration - played) < 5 ? clock.duration : played
            if let l { await place(l, t, len) }
        } catch {
            if Task.isCancelled { return }
            self.error = error.localizedDescription
            state = 3
        }
    }
}

struct LyricsView: View {
    var body: some View {
        NavigationStack {
            LyricsPanel()
                .padding(.horizontal, 22)
                .navigationTitle("Lyrics")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
