import SwiftUI
import AVKit
import MediaPlayer

// Bottom player + full player screen.
// Desktop mapping: bottom player bar → MiniPlayer above the tab bar; right "Now playing" panel with
// tabs (Now playing / Queue / Lyrics), mode cards and up-next → NowPlayingView.

// MARK: - bottom player

struct MiniPlayer: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            VStack(spacing: 0) {
                // progress hairline along the top edge
                GeometryReader { g in
                    Rectangle().fill(DS.C.hairline)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(store.accentInk)
                                .frame(width: g.size.width * CGFloat(store.duration > 0 ? min(1, store.position / store.duration) : 0))
                        }
                }
                .frame(height: 2)

                HStack(spacing: 12) {
                    CoverImage(id: t.id, radius: 10).frame(width: 44, height: 44)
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
            .glass(DS.R.lg, strong: true)
            .shadow(color: DS.Glass.shadow, radius: 18, y: 8)
            .contentShape(Rectangle())
            .onTapGesture { store.nowPlayingOpen = true }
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

enum NPTab: CaseIterable { case now, queue, lyrics }

struct NowPlayingView: View {
    @EnvironmentObject var store: AppStore
    @State private var drag: CGFloat = 0
    @State private var scrubbing: Double? = nil
    @State private var tab: NPTab = .now
    @Namespace private var ns

    var body: some View {
        if let t = store.current {
            let p = prettify(t)
            VStack(spacing: 0) {
                header(t)
                artwork(t).padding(.top, 10)
                titleRow(t, p).padding(.top, 18)
                progress.padding(.top, 10)
                transport
                ModeButtons().padding(.top, 6)
                tabBar.padding(.top, 12)
                Group {
                    switch tab {
                    case .now: nowTab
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
            .simultaneousGesture(DragGesture().onChanged { v in
                // pull down from the upper part of the screen to close
                if v.startLocation.y < 420 && v.translation.height > 0 && abs(v.translation.height) > abs(v.translation.width) {
                    drag = v.translation.height
                }
            }.onEnded { v in
                if drag > 140 || (drag > 0 && v.predictedEndTranslation.height > 380) { store.nowPlayingOpen = false }
                withAnimation(DS.A.spring) { drag = 0 }
            })
        }
    }

    private func backdrop(_ t: Track) -> some View {
        ZStack {
            Color.black
            CoverImage(id: t.id, radius: 0)
                .blur(radius: 70).saturation(store.settings.accent == "auto" ? 1.1 : 0).opacity(0.38)
                .scaleEffect(1.3)
            LinearGradient(colors: [store.accentInk.opacity(0.10), .black.opacity(0.45), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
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
                Text(L("Läuft gerade").uppercased()).font(DS.F.eyebrow).tracking(1.4).foregroundStyle(DS.C.text3)
                Text(modeLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(store.accentInk)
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
        case .slowed: return "Slowed + Reverb · \(String(format: "%.2f", store.settings.slowedRate))×"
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
                .strokeBorder(LinearGradient(colors: [DS.Glass.rimTop, DS.Glass.rimMid], startPoint: .top, endPoint: .bottom), lineWidth: 0.9))
            .shadow(color: .black.opacity(0.55), radius: 26, y: 14)
            .scaleEffect(store.playing ? 1 : 0.94)
            .animation(DS.A.spring, value: store.playing)
            .animation(DS.A.smooth, value: t.id)
            .contentShape(Rectangle())
            .onTapGesture { store.toggle() }
    }

    private func titleRow(_ t: Track, _ p: (title: String, artist: String)) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                StatusPill(text: store.playing ? L("Wird abgespielt") : L("Pausiert"), live: store.playing)
                Text(p.title).font(DS.F.title).lineLimit(1)
                Button {
                    if let cid = t.channelId, !cid.isEmpty { store.open(.artist(id: cid, title: p.artist)) }
                } label: {
                    Text(p.artist).font(.system(size: 15)).foregroundStyle(DS.C.text2).lineLimit(1)
                }
                .buttonStyle(.plain)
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

    private var progress: some View {
        let dur = max(store.duration, 1)
        let shown = scrubbing ?? store.position
        return VStack(spacing: 4) {
            GeometryReader { g in
                let frac = CGFloat(min(1, max(0, shown / dur)))
                let h: CGFloat = scrubbing == nil ? 4 : 7
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14)).frame(height: h)
                    Capsule().fill(store.accentInk).frame(width: max(h, g.size.width * frac), height: h)
                    Circle().fill(.white).frame(width: scrubbing == nil ? 10 : 16, height: scrubbing == nil ? 10 : 16)
                        .offset(x: g.size.width * frac - (scrubbing == nil ? 5 : 8))
                        .shadow(color: store.accentInk.opacity(0.6), radius: 6)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    scrubbing = Double(min(1, max(0, v.location.x / g.size.width))) * dur
                }.onEnded { _ in
                    if let s = scrubbing { store.seek(s) }
                    scrubbing = nil
                })
                .animation(DS.A.quick, value: scrubbing == nil)
            }
            .frame(height: 22)
            HStack {
                Text(fmtTime(shown))
                Spacer()
                Text(store.duration > 0 ? fmtTime(store.duration) : "--:--")
            }
            .font(DS.F.caption.monospacedDigit())
            .foregroundStyle(DS.C.text3)
        }
    }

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
                    Circle().fill(.white).frame(width: 68, height: 68)
                        .shadow(color: store.accentInk.opacity(0.45), radius: 16)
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
                    Text(tb == .now ? L("Jetzt läuft") : tb == .queue ? L("Warteschlange") : "Lyrics")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? DS.C.text : DS.C.text2)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if on {
                                Capsule().fill(Color.white.opacity(0.12))
                                    .overlay(Capsule().strokeBorder(store.accentInk.opacity(0.45), lineWidth: 0.8))
                                    .matchedGeometryEffect(id: "nptab", in: ns)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glass(22)
    }

    private var nowTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                VolumeCard()
                UpNextPreview { withAnimation(DS.A.spring) { tab = .queue } }
                if let t = store.current {
                    HStack(spacing: 10) {
                        ShareLink(item: ytWatchURL(t.id)) {
                            Label(L("Link teilen"), systemImage: "square.and.arrow.up")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity).frame(height: 40).glass(20)
                        }
                        Button { Task { await store.songRadio(t) } } label: {
                            Label(L("Song-Radio"), systemImage: "dot.radiowaves.left.and.right")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity).frame(height: 40).glass(20)
                        }
                    }
                    .buttonStyle(PressScale())
                    .foregroundStyle(DS.C.text)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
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
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(on ? store.onAccent : DS.C.text2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background {
                            if on {
                                Capsule().fill(store.accentColor)
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(store.accentIsDark ? 0.45 : 0), lineWidth: 1))
                                    .shadow(color: store.accentInk.opacity(0.25), radius: 10)
                                    .matchedGeometryEffect(id: "mode", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .glass(23)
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
                        .onTapGesture { store.playAt(start + i) }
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
        let pos = store.position + 0.25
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
                            .onTapGesture { store.seek(l.t) }
                            .animation(DS.A.smooth, value: cur)
                    }
                    footer
                }
                .padding(.vertical, 16)
            }
            .scrollIndicators(.hidden)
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
