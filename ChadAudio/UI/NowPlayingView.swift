import SwiftUI
import AVKit
import MediaPlayer

// Bottom player + full player screen.
// Desktop mapping: bottom player bar → MiniPlayer above the tab bar; right "Now playing" panel with
// tabs (Now playing / Queue / Lyrics), mode cards and up-next → NowPlayingView.

// MARK: - progress (observes only the playback clock, so the 0.5 s ticks don't re-render whole screens)

struct MiniProgressLine: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var clock: PlaybackClock
    var body: some View {
        GeometryReader { g in
            Rectangle().fill(DS.C.hairline)
                .overlay(alignment: .leading) {
                    Rectangle().fill(LinearGradient(colors: [store.accentColor.opacity(0.75), store.accentInk], startPoint: .leading, endPoint: .trailing))
                        .frame(width: g.size.width * CGFloat(clock.duration > 0 ? min(1, clock.position / clock.duration) : 0))
                        .shadow(color: store.accentColor.opacity(0.8), radius: 4)
                }
        }
    }
}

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
                let h: CGFloat = scrubbing == nil ? 4 : 7
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12)).frame(height: h)
                    // desktop .slider__fill: accent gradient that glows
                    Capsule().fill(LinearGradient(colors: [store.accentColor.opacity(0.75), store.accentInk], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(h, g.size.width * frac), height: h)
                        .shadow(color: store.accentColor.opacity(0.8), radius: 6)
                    Circle().fill(.white).frame(width: scrubbing == nil ? 10 : 16, height: scrubbing == nil ? 10 : 16)
                        .background(Circle().fill(store.accentColor.opacity(0.25)).padding(-4))
                        .offset(x: g.size.width * frac - (scrubbing == nil ? 5 : 8))
                        .shadow(color: .black.opacity(0.5), radius: 4, y: 2)
                }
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
            .foregroundStyle(DS.C.text3)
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
                // progress hairline along the top edge
                MiniProgressLine().frame(height: 2)

                HStack(spacing: 12) {
                    CoverImage(id: t.id, radius: 10).frame(width: 44, height: 44)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
                        // desktop .pb-art: the cover glows in the accent colour
                        .shadow(color: store.accentColor.opacity(store.colorful ? 0.6 : 0.25), radius: 9, y: 4)
                        .id(t.id).transition(.opacity)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 6) {
                            if store.settings.mode != .normal {
                                Text(store.settings.mode == .slowed ? "SLOWED" : "SPEED")
                                    .font(.system(size: 9, weight: .heavy)).tracking(0.8)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Capsule().fill(store.accentInk.opacity(0.18)))
                                    .foregroundStyle(store.accentInk)
                            }
                            Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button { store.toggleFavorite(t) } label: {
                        Image(systemName: store.isFav(t.id) ? "heart.fill" : "heart")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(store.isFav(t.id) ? store.accentInk : DS.C.text2)
                            .frame(width: 36, height: 44)
                            .contentTransition(.symbolEffect(.replace))
                    }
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
                .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 7)
            }
            .glass(DS.R.lg, strong: true, lifted: true)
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

// MARK: - full player

enum NPTab: CaseIterable { case queue, lyrics }

struct NowPlayingView: View {
    @EnvironmentObject var store: AppStore
    // @GestureState resets itself when the gesture is cancelled (keyboard, interruption, view update);
    // with @State a cancelled drag never got its onEnded and the player stayed pushed down at the bottom
    @GestureState(resetTransaction: Transaction(animation: DS.A.spring)) private var drag: CGFloat = 0
    @State private var tab: NPTab = .queue
    @Namespace private var ns

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            let lyricsMode = tab == .lyrics
            VStack(spacing: 0) {
                header(t)
                // lyrics: the artwork folds away so the lyrics get most of the screen
                if !lyricsMode {
                    artwork(t).padding(.top, 10)
                        .transition(.scale(scale: 0.6, anchor: .top).combined(with: .opacity))
                }
                titleRow(t, p).padding(.top, lyricsMode ? 10 : 18)
                progress.padding(.top, 10)
                transport
                ModeButtons().padding(.top, 4)
                FxChips().padding(.top, 8)
                tabBar.padding(.top, 10)
                Group {
                    switch tab {
                    case .queue: QueuePanel()
                    case .lyrics: LyricsPanel()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 10)
                .transition(.opacity)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { backdrop(t) }
            .offset(y: max(0, drag))
            .simultaneousGesture(DragGesture().updating($drag) { v, state, _ in
                // pull down from the upper part of the screen to close
                if closesPlayer(v) { state = v.translation.height }
            }.onEnded { v in
                let d = closesPlayer(v) ? v.translation.height : 0
                if d > 140 || (d > 0 && v.predictedEndTranslation.height > 380) { store.nowPlayingOpen = false }
            })
        }
    }

    private func closesPlayer(_ v: DragGesture.Value) -> Bool {
        v.startLocation.y < (tab == .lyrics ? 110 : 420) && v.translation.height > 0 && abs(v.translation.height) > abs(v.translation.width)
    }

    private func backdrop(_ t: Track) -> some View {
        ZStack {
            Color.black
            BlurredCover(id: t.id, amount: 0.2, saturation: store.colorful ? 1.5 : 0)
                .scaleEffect(1.3)
                .opacity(store.colorful ? 0.6 : 0.38)
            RadialGradient(colors: [store.accentColor.opacity(store.colorful ? 0.22 : 0.06), .clear], center: UnitPoint(x: 0.5, y: 0.25), startRadius: 0, endRadius: 420)
            RadialGradient(colors: [.white.opacity(0.08), .clear], center: UnitPoint(x: 0.3, y: 0), startRadius: 0, endRadius: 480)
            LinearGradient(colors: [.clear, .black.opacity(0.35), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            PlaybackGlow(strength: 1.4)
            if store.settings.theme == .space { StarField().opacity(0.6) }
        }
        .clipped()
        .ignoresSafeArea()
    }

    private func header(_ t: Track) -> some View {
        HStack {
            Button { store.nowPlayingOpen = false } label: {
                Image(systemName: "chevron.down").font(.system(size: 16, weight: .bold)).frame(width: 38, height: 38).glass(19)
            }
            Spacer()
            VStack(spacing: 2) {
                EyebrowText(text: L("Läuft gerade"))
                Text(modeLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.C.text2)
                    .contentTransition(.opacity)
            }
            Spacer()
            Menu { TrackMenuItems(track: t) } label: {
                Image(systemName: "ellipsis").font(.system(size: 16, weight: .bold)).frame(width: 38, height: 38).glass(19)
            }
        }
        .buttonStyle(PressScale())
        .foregroundStyle(DS.C.text)
        .padding(.top, 4)
    }

    private var modeLabel: String {
        switch store.settings.mode {
        case .normal: return "Normal"
        case .slowed: return "Slowed ·\(String(format: "%.2f", store.settings.slowedRate))×"
        case .speed: return "Speed Up · \(String(format: "%.2f", store.settings.speedRate))×"
        }
    }

    /** compact square artwork – the YouTube video itself stays hidden (saves space, no YouTube overlays) */
    private func artwork(_ t: Track) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 230)
            .overlay {
                ZStack {
                    CoverImage(id: t.id, radius: DS.R.lg, big: true)
                    if store.buffering && !store.playing {
                        ProgressView().tint(.white).scaleEffect(1.2)
                    }
                }
                .id(t.id).transition(.opacity)
            }
            .overlay(RoundedRectangle(cornerRadius: DS.R.lg, style: .continuous)
                .fill(LinearGradient(stops: [.init(color: .white.opacity(0.16), location: 0), .init(color: .clear, location: 0.4)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: DS.R.lg, style: .continuous)
                .strokeBorder(LinearGradient(colors: [DS.Glass.rimTop, DS.Glass.rimMid], startPoint: .top, endPoint: .bottom), lineWidth: 0.9))
            // like the desktop video frame: a deep shadow plus light in the accent colour
            .shadow(color: store.accentColor.opacity(store.colorful ? 0.5 : 0.18), radius: 34, y: 18)
            .shadow(color: .black.opacity(0.5), radius: 22, y: 12)
            .scaleEffect(store.playing ? 1 : 0.94)
            .animation(DS.A.spring, value: store.playing)
            .animation(DS.A.smooth, value: t.id)
            .contentShape(Rectangle())
            .onTapGesture { Haptics.touch(); store.toggle() }
    }

    private func titleRow(_ t: Track, _ p: (title: String, artist: String)) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                StatusPill(text: store.playing ? L("Wird abgespielt") : L("Pausiert"), live: store.playing)
                Text(p.title).font(DS.F.title).kerning(-0.6).lineLimit(1)
                Button {
                    if let cid = t.channelId, !cid.isEmpty { store.open(.artist(id: cid, title: p.artist)) }
                } label: {
                    Text(p.artist).font(.system(size: 15)).foregroundStyle(DS.C.text2).lineLimit(1)
                }
                .buttonStyle(PlainPress())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { store.toggleFavorite(t) } label: {
                Image(systemName: store.isFav(t.id) ? "heart.fill" : "heart")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(store.isFav(t.id) ? store.accentInk : DS.C.text)
                    .frame(width: 42, height: 42).glass(21)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressScale())
            Button { store.addToQueue([t]) } label: {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(DS.C.text)
                    .frame(width: 42, height: 42).glass(21)
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(L("Zur Warteschlange hinzufügen"))
        }
    }

    private var progress: some View { PlayerProgress() }

    private var transport: some View {
        HStack(spacing: 0) {
            Button { store.toggleShuffle() } label: {
                Image(systemName: "shuffle").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(store.settings.shuffle ? store.accentInk : DS.C.text2)
                    .frame(width: 44, height: 44)
                    .shadow(color: store.settings.shuffle ? store.accentInk.opacity(0.6) : .clear, radius: 8)
            }
            Spacer(minLength: 0)
            Button { store.prev() } label: {
                Image(systemName: "backward.fill").font(.system(size: 26)).frame(width: 56, height: 56)
            }
            Spacer(minLength: 0)
            Button { store.toggle() } label: {
                ZStack {
                    // desktop .play-btn--lg: white disc with a halo and light in the accent colour
                    Circle().fill(store.accentColor.opacity(store.playing ? 0.16 : 0.08)).frame(width: 82, height: 82)
                    Circle().fill(LinearGradient(colors: [.white, Color(white: 0.9)], startPoint: .top, endPoint: .bottom)).frame(width: 68, height: 68)
                        .shadow(color: store.accentColor.opacity(store.colorful ? 0.8 : 0.45), radius: 18, y: 6)
                    if store.buffering && !store.playing {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: store.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold)).foregroundStyle(.black)
                            .offset(x: store.playing ? 0 : 2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            Spacer(minLength: 0)
            Button { Task { await store.next() } } label: {
                Image(systemName: "forward.fill").font(.system(size: 26)).frame(width: 56, height: 56)
            }
            Spacer(minLength: 0)
            Button { store.cycleRepeat() } label: {
                Image(systemName: store.settings.repeatMode == .one ? "repeat.1" : "repeat").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(store.settings.repeatMode == .off ? DS.C.text2 : store.accentInk)
                    .frame(width: 44, height: 44)
                    .shadow(color: store.settings.repeatMode == .off ? .clear : store.accentInk.opacity(0.6), radius: 8)
            }
        }
        .buttonStyle(PressScale())
        .foregroundStyle(DS.C.text)
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(NPTab.allCases, id: \.self) { tb in
                let on = tab == tb
                Button {
                    withAnimation(DS.A.spring) { tab = tb }
                } label: {
                    Text(tb == .queue ? L("Warteschlange") : "Lyrics")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? DS.C.text : DS.C.text2)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if on {
                                // desktop .seg__pill
                                Capsule().fill(LinearGradient(colors: [.white.opacity(0.17), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom))
                                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                                    .matchedGeometryEffect(id: "nptab", in: ns)
                            }
                        }
                }
                .buttonStyle(PlainPress())
            }
        }
        .padding(4)
        .glass(22)
    }

}

// MARK: - playback modes

/** three clean, simple mode buttons (tempo / reverb are set in Settings) */
struct ModeButtons: View {
    @EnvironmentObject var store: AppStore
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PlayMode.allCases) { m in
                let on = store.settings.mode == m
                Button {
                    withAnimation(DS.A.spring) { store.setMode(m) }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Text(m == .normal ? "Normal" : m == .slowed ? "Slowed" : "Speed Up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(on ? (store.colorful ? .white : store.onAccent) : DS.C.text2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background {
                            if on { pill.matchedGeometryEffect(id: "mode", in: ns) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PlainPress())
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .glass(19)
    }

    /** desktop .modes__pill: liquid accent glass with a glossy top, a fine white rim and a glow */
    @ViewBuilder private var pill: some View {
        if store.colorful {
            Capsule()
                .fill(LinearGradient(colors: [store.accentColor.opacity(0.6), store.accentColor.opacity(0.28)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) {
                    Capsule().fill(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                        .frame(height: 13).padding(.horizontal, 10).padding(.top, 1)
                }
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: store.accentColor.opacity(0.75), radius: 11)
        } else {
            Capsule().fill(store.accentColor)
                .overlay(Capsule().strokeBorder(Color.white.opacity(store.accentIsDark ? 0.45 : 0), lineWidth: 1))
                .shadow(color: store.accentInk.opacity(0.25), radius: 10)
        }
    }
}

// MARK: - Pro effects + where the song plays from

/** 8D and AI transition on / off, and a badge: "Datei" (effects active) or the download progress */
struct FxChips: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var dl = Downloads.shared

    var body: some View {
        HStack(spacing: 8) {
            chip("8D", icon: "headphones", on: store.settings.eightD) { store.settings.eightD.toggle() }
            chip(L("KI-Übergang"), icon: "wand.and.stars", on: store.settings.aiTransition) { store.settings.aiTransition.toggle() }
            Spacer(minLength: 4)
            status
        }
    }

    @ViewBuilder private var status: some View {
        if let id = store.current?.id {
            if store.isLocal {
                Label(L("Datei"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(store.accentInk)
            } else if let p = dl.progress[id] {
                HStack(spacing: 6) {
                    ProgressRing(value: p).frame(width: 13, height: 13)
                    Text(L("Lädt")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(DS.C.text2)
                }
            } else {
                Label("Stream", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DS.C.text3)
            }
        }
    }

    private func chip(_ title: String, icon: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button {
            Haptics.select()
            withAnimation(DS.A.smooth) { act() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(on ? Color.white : DS.C.text2)
            .padding(.horizontal, 11).frame(height: 28)
            .background { if on { Capsule().fill(store.accentColor.opacity(store.colorful ? 0.45 : 0.25)) } }
            .glass(14)
            .overlay(Capsule().strokeBorder(Color.white.opacity(on ? 0.6 : 0), lineWidth: 1))
        }
        .buttonStyle(PressScale())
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

struct VolumeCard: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 12)).foregroundStyle(DS.C.text3)
            SystemVolumeSlider().frame(height: 30)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 12)).foregroundStyle(DS.C.text3)
            AirPlayButton().frame(width: 32, height: 32)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .glass(DS.R.md)
    }
}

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

// MARK: - up next preview

struct UpNextPreview: View {
    @EnvironmentObject var store: AppStore
    var showAll: () -> Void

    var body: some View {
        let start = min(store.queue.count, store.index + 1)
        let upcoming = store.index >= 0 ? Array(store.queue[start...].prefix(3)) : []
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Als Nächstes")).font(.system(size: 15, weight: .bold))
                Spacer()
                Button(L("Alle anzeigen"), action: showAll)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(store.accentInk)
            }
            if upcoming.isEmpty {
                Text(store.settings.autoplay ? L("Autoplay spielt danach ähnliche Songs.") : L("Die Warteschlange ist leer."))
                    .font(DS.F.sub).foregroundStyle(DS.C.text2)
            } else {
                ForEach(Array(upcoming.enumerated()), id: \.offset) { i, t in
                    let p = prettify(t)
                    Button { store.playAt(start + i) } label: {
                        HStack(spacing: 12) {
                            CoverImage(id: t.id, radius: 8).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).foregroundStyle(DS.C.text)
                                Text(p.artist).font(DS.F.sub).lineLimit(1).foregroundStyle(DS.C.text2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if t.duration > 0 {
                                Text(fmtTime(t.duration)).font(DS.F.caption.monospacedDigit()).foregroundStyle(DS.C.text3)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale())
                }
            }
        }
        .padding(14)
        .glass(DS.R.md)
    }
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
                        .listRowBackground(Color.white.opacity(0.05))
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
                    .listRowBackground(Color.white.opacity(0.05))
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 0, for: .scrollContent)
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
                Text(p.artist).font(DS.F.sub).foregroundStyle(DS.C.text2).lineLimit(1)
            }
            Spacer()
            if current { EqBars(playing: store.playing, color: DS.C.live) }
        }
        .listRowBackground(Color.white.opacity(0.05))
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
    @EnvironmentObject var clock: PlaybackClock

    var body: some View {
        Group {
            if let t = store.current {
                content
                    .task(id: t.id) { await load(t) }
            } else {
                Text(L("Nichts wird abgespielt")).foregroundStyle(DS.C.text2)
            }
        }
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
                synced
                    .overlay(alignment: .topTrailing) {
                        if store.settings.lyricsCinema {
                            Button { Haptics.touch(); cinema = true } label: {
                                Label(L("Kino"), systemImage: "film")
                                    .font(.system(size: 13, weight: .bold))
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(Capsule().fill(.white.opacity(0.14)))
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                            }
                            .buttonStyle(PlainPress())
                            .foregroundStyle(.white)
                            .padding(.top, 4)
                        }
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
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(i == cur ? DS.C.text : (i < cur ? Color.white.opacity(0.3) : Color.white.opacity(0.45)))
                            .scaleEffect(i == cur ? 1.04 : 1, anchor: .leading)
                            .shadow(color: i == cur ? store.accentInk.opacity(0.5) : .clear, radius: 10)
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
