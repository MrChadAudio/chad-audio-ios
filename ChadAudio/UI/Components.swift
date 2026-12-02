import SwiftUI
import UIKit
import CoreImage

// Shared building blocks (desktop: Cover, Cards, TrackList, Shelf …)

struct CoverImage: View {
    var id: String?
    var url: URL? = nil
    var radius: CGFloat = 12
    var big = false
    @Environment(\.coverTint) private var tint

    var body: some View {
        Color.white.opacity(0.06)
            .overlay {
                // hqdefault is letterboxed – zoom past the black bars
                RemoteImage(url: url ?? id.flatMap { coverURL($0, big: big) }, zoom: big ? 1.34 : 1)
            }
            .overlay {
                // a design tints every cover in its colours (no rim)
                if let c = tint {
                    LinearGradient(colors: [Color(rgb: c.a), Color(rgb: c.b)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .blendMode(.softLight).opacity(0.55)
                    LinearGradient(colors: [Color(rgb: c.a, opacity: 0.16), .clear, Color(rgb: c.b, opacity: 0.14)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/** the active design's two colours for the cover tint (nil = covers as they are) */
struct CoverTint: Equatable { var a: [Double]; var b: [Double] }
private struct CoverTintKey: EnvironmentKey { static let defaultValue: CoverTint? = nil }
extension EnvironmentValues {
    var coverTint: CoverTint? {
        get { self[CoverTintKey.self] }
        set { self[CoverTintKey.self] = newValue }
    }
}

/** in-memory cache shared by every cover, so the same image shows instantly on every tab */
enum ImageMemoryCache {
    static let shared: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 400
        return c
    }()
}

/** Image loader replacing AsyncImage: AsyncImage gives up for good when its request is cancelled
    (fast scrolling, tab switches), which left the mini player with only a music-note icon.
    This one uses the cache, ignores cancellations and retries failed downloads. */
struct RemoteImage: View {
    var url: URL?
    var zoom: CGFloat = 1
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let img = image {
                Image(uiImage: img).resizable().scaledToFill().scaleEffect(zoom)
            } else if failed {
                Image(systemName: "music.note").font(.title2).foregroundStyle(Color.faint)
            } else {
                Color.clear
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else { image = nil; failed = true; return }
        if let hit = ImageMemoryCache.shared.object(forKey: url as NSURL) { image = hit; failed = false; return }
        image = nil
        failed = false
        if let img = await ImageLoader.load(url) {
            if !Task.isCancelled { image = img }
        } else if !Task.isCancelled {
            failed = true
        }
    }
}

/** downloads + decodes covers off the main thread (a plain UIImage(data:) decodes lazily on the
 *  main thread during the first draw, which made scrolling stutter) */
enum ImageLoader {
    static func load(_ url: URL) async -> UIImage? {
        if let hit = ImageMemoryCache.shared.object(forKey: url as NSURL) { return hit }
        for attempt in 0..<3 {
            if Task.isCancelled { return nil }
            if let (data, resp) = try? await URLSession.shared.data(from: url),
               (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
               let raw = UIImage(data: data) {
                let img = await raw.byPreparingForDisplay() ?? raw
                ImageMemoryCache.shared.setObject(img, forKey: url as NSURL)
                return img
            }
            try? await Task.sleep(nanoseconds: UInt64(400_000_000 * (attempt + 1)))
        }
        return nil
    }
}

/** A heavily blurred, colour-boosted cover rendered ONCE into a tiny bitmap and cached.
 *  Replaces live `.blur(radius: 50…70)` backgrounds, which the GPU had to recompute on every frame
 *  (every scroll step, every animation tick) and were the main reason the app felt laggy. */
struct BlurredCover: View {
    var id: String
    /** blur strength relative to the image width (0.18 ≈ the old blur 70 on a full-screen cover) */
    var amount: CGFloat = 0.18
    var saturation: Double = 1.5
    var brightness: Double = 0
    /** soft = the blur fades out to transparent at the edges (glows behind cards); otherwise it fills edge to edge */
    var soft = false
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().interpolation(.medium).scaledToFill()
                        .transition(.opacity)
                }
            }
            .clipped()
            .task(id: "\(id)|\(amount)|\(saturation)|\(brightness)|\(soft)") {
                let img = await BlurRenderer.make(id: id, amount: amount, saturation: saturation, brightness: brightness, soft: soft)
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.35)) { image = img } }
            }
    }
}

/** renders the BlurredCover bitmaps (kept outside the View so it isn't main-actor bound) */
enum BlurRenderer {
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 60; return c }()
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func make(id: String, amount: CGFloat, saturation: Double, brightness: Double, soft: Bool = false) async -> UIImage? {
        let key = "\(id)|\(amount)|\(saturation)|\(brightness)|\(soft)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let url = coverURL(id), let src = await ImageLoader.load(url) else { return nil }
        let out = await Task.detached(priority: .userInitiated) {
            render(src, amount: amount, saturation: saturation, brightness: brightness, soft: soft)
        }.value
        if let out { cache.setObject(out, forKey: key) }
        return out
    }

    private static func render(_ src: UIImage, amount: CGFloat, saturation: Double, brightness: Double, soft: Bool) -> UIImage? {
        let w: CGFloat = 72
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        let small: UIImage
        if soft {
            // square cover, centred in a transparent margin so the blur can fade out on every side
            let pad = (w * 0.3).rounded()
            fmt.opaque = false
            let side = w + pad * 2
            small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { _ in
                let scale = max(w / max(1, src.size.width), w / max(1, src.size.height))
                let dw = src.size.width * scale, dh = src.size.height * scale
                UIBezierPath(rect: CGRect(x: pad, y: pad, width: w, height: w)).addClip()
                src.draw(in: CGRect(x: pad + (w - dw) / 2, y: pad + (w - dh) / 2, width: dw, height: dh))
            }
        } else {
            let h = max(1, (w * src.size.height / max(1, src.size.width)).rounded())
            fmt.opaque = true
            small = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { _ in
                src.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        guard let ci = CIImage(image: small) else { return nil }
        let base = soft ? ci : ci.clampedToExtent()
        let out = base
            .applyingGaussianBlur(sigma: Double(w * amount) * 0.6)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation, kCIInputBrightnessKey: brightness])
            .cropped(to: ci.extent)
        guard let cg = context.createCGImage(out, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct PlaylistArt: View {
    var tracks: [Track]
    var radius: CGFloat = 14
    var body: some View {
        let ids = Array(NSOrderedSet(array: tracks.map(\.id)).array as? [String] ?? []).prefix(4)
        Group {
            if ids.isEmpty {
                ZStack {
                    Color.white.opacity(0.05)
                    Image(systemName: "music.note.list").font(.system(size: 30)).foregroundStyle(Color.faint)
                }
            } else if ids.count < 4 {
                CoverImage(id: ids.first, radius: 0)
            } else {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { CoverImage(id: ids[0], radius: 0); CoverImage(id: ids[1], radius: 0) }
                    GridRow { CoverImage(id: ids[2], radius: 0); CoverImage(id: ids[3], radius: 0) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/** animated "now playing" bars */
struct EqBars: View {
    var playing: Bool
    var color: Color = .white
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(color)
                        .frame(width: 3, height: playing ? 4 + 10 * abs(sin(t * (5 + Double(i) * 1.7) + Double(i))) : 4)
                }
            }
            .frame(width: 15, height: 14, alignment: .bottom)
        }
    }
}

// MARK: track menu (long press / "…")

struct TrackMenuItems: View {
    @EnvironmentObject var store: AppStore
    var track: Track
    var playlistId: String? = nil
    var playlistIndex: Int? = nil

    var body: some View {
        Button { store.playNext(track) } label: { Label(L("Als Nächstes spielen"), systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { store.addToQueue([track]) } label: { Label(L("Zur Warteschlange hinzufügen"), systemImage: "text.badge.plus") }
        Menu {
            Button { store.promptNewPlaylist(with: [track]) } label: { Label(L("Neue Playlist …"), systemImage: "plus") }
            ForEach(store.playlists) { p in
                Button(p.name) { store.addToPlaylist(p.id, [track]) }
            }
        } label: { Label(L("Zu Playlist hinzufügen"), systemImage: "music.note.list") }
        Button { store.toggleFavorite(track) } label: {
            store.isFav(track.id)
                ? Label(L("Aus Favoriten entfernen"), systemImage: "heart.slash")
                : Label(L("Zu Favoriten hinzufügen"), systemImage: "heart")
        }
        if Downloads.shared.has(track.id) {
            Button(role: .destructive) {
                if !(store.isLocal && store.current?.id == track.id) { Downloads.shared.remove(track.id) }
                else { store.toast(L("Läuft gerade – nach dem Song entfernen")) }
            } label: { Label(L("Download entfernen"), systemImage: "arrow.down.circle.dotted") }
        } else {
            Button {
                if Downloads.shared.isTooLong(track) { store.toast(L("Länger als 10 Minuten – wird nicht gespeichert")); return }
                Downloads.shared.download([track]); store.toast(L("Wird gespeichert …"), .success)
            } label: { Label(L("Herunterladen"), systemImage: "arrow.down.circle") }
        }
        Button { Task { await store.songRadio(track) } } label: { Label(L("Song-Radio starten"), systemImage: "dot.radiowaves.left.and.right") }
        if let cid = track.channelId, !cid.isEmpty {
            Button { store.open(.artist(id: cid, title: prettify(track).artist)) } label: { Label(L("Zum Künstler"), systemImage: "person.crop.circle") }
        }
        ShareLink(item: ytWatchURL(track.id)) { Label(L("Link teilen"), systemImage: "square.and.arrow.up") }
        if let pid = playlistId, let i = playlistIndex {
            Button(role: .destructive) { store.removeFromPlaylist(pid, at: IndexSet(integer: i)) } label: { Label(L("Aus Playlist entfernen"), systemImage: "trash") }
        }
    }
}

/** saved on the iPhone (arrow) or loading (ring) */
struct DLBadge: View {
    @ObservedObject private var dl = Downloads.shared
    var id: String
    var body: some View {
        if let p = dl.progress[id] {
            ProgressRing(value: p).frame(width: 12, height: 12)
        } else if dl.has(id) {
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).foregroundStyle(Color.dim)
        }
    }
}

struct TrackRow: View {
    @EnvironmentObject var store: AppStore
    var track: Track
    var list: [Track]
    var index: Int
    var number: Int? = nil
    var playlistId: String? = nil

    var body: some View {
        let p = prettify(track)
        let isCur = store.current?.id == track.id
        let dead = store.unplayable.contains(track.id)
        HStack(spacing: 12) {
            if let n = number {
                Text("\(n)").font(.footnote.monospacedDigit()).foregroundStyle(Color.faint).frame(width: 22)
            }
            ZStack {
                CoverImage(id: track.id, radius: 9).frame(width: 50, height: 50)
                if isCur {
                    RoundedRectangle(cornerRadius: 9).fill(.black.opacity(0.45)).frame(width: 50, height: 50)
                    EqBars(playing: store.playing, color: store.accentInk)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(p.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(isCur ? store.accentInk : Color.ink)
                Text(p.artist).font(.system(size: 13)).foregroundStyle(Color.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            if store.isFav(track.id) {
                Image(systemName: "heart.fill").font(.caption).foregroundStyle(store.accentInk)
            }
            DLBadge(id: track.id)
            if track.duration > 0 {
                Text(fmtTime(track.duration)).font(.caption.monospacedDigit()).foregroundStyle(Color.faint)
            }
            Menu {
                TrackMenuItems(track: track, playlistId: playlistId, playlistIndex: playlistId == nil ? nil : index)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.dim)
                    .frame(width: 32, height: 40).contentShape(Rectangle())
            }
        }
        .padding(.horizontal, isCur ? 8 : 0).padding(.vertical, isCur ? 5 : 0)
        // desktop .track.is-current: soft accent wash with a fine accent edge
        .background {
            if isCur {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [store.accentColor.opacity(0.16), store.accentColor.opacity(0.03)], startPoint: .leading, endPoint: .trailing))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(store.accentColor.opacity(0.2), lineWidth: 1))
            }
        }
        .padding(.horizontal, isCur ? -8 : 0).padding(.vertical, isCur ? -5 : 0)
        .opacity(dead ? 0.4 : 1)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.touch();
            if isCur { store.toggle() } else { store.playList(list, start: index) }
        }
        .contextMenu { TrackMenuItems(track: track, playlistId: playlistId, playlistIndex: playlistId == nil ? nil : index) }
    }
}

struct TrackCard: View {
    @EnvironmentObject var store: AppStore
    var track: Track
    var list: [Track]
    var index: Int
    var size: CGFloat = 150
    /** black & white cover */
    var mono = false

    var body: some View {
        let p = prettify(track)
        let isCur = store.current?.id == track.id
        let small = size < 140
        VStack(alignment: .leading, spacing: small ? 6 : 8) {
            ZStack(alignment: .bottomTrailing) {
                CardArt(radius: small ? 14 : 16, glowId: isCur ? track.id : nil) {
                    CoverImage(id: track.id, radius: small ? 14 : 16)
                }
                .frame(width: size, height: size)
                .saturation(mono && !store.colorful ? 0 : 1)
                PlayGlyph(playing: isCur && store.playing, size: small ? 28 : 34)
                    .padding(small ? 6 : 8)
            }
            Text(p.title).font(.system(size: small ? 13 : 14, weight: .semibold)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(isCur ? store.accentInk : Color.ink)
            Text(p.artist).font(.system(size: small ? 11.5 : 12.5)).foregroundStyle(Color.dim).lineLimit(1)
        }
        .frame(width: size)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.touch(); if isCur { store.toggle() } else { store.playList(list, start: index) } }
        .contextMenu { TrackMenuItems(track: track) }
    }
}

struct PlayGlyph: View {
    @EnvironmentObject var store: AppStore
    var playing: Bool
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: playing ? "pause.fill" : "play.fill")
            .font(.system(size: size * 0.4, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .glassButton(Circle(), tint: .white.opacity(0.92)) {
                Circle().fill(LinearGradient(colors: [.white, Color(white: 0.91)], startPoint: .top, endPoint: .bottom))
            }
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
            .shadow(color: store.accentColor.opacity(store.colorful ? 0.7 : 0.3), radius: 10)
    }
}

/** desktop .card__art: cover with a hairline edge, a diagonal sheen, a deep shadow and – for the current
 *  song – a coloured glow of the cover underneath */
struct CardArt<Content: View>: View {
    @EnvironmentObject var store: AppStore
    var radius: CGFloat = 16
    var glowId: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content()
            .overlay(shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.16), location: 0), .init(color: .clear, location: 0.42)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)).allowsHitTesting(false))
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .background {
                ZStack {
                    if let id = glowId {
                        // pre-blurred bitmap instead of a live blur
                        BlurredCover(id: id, amount: 0.14, saturation: 1.8, soft: true)
                            .opacity(store.colorful ? 0.8 : 0.3)
                            .padding(-24).offset(y: 10)
                    }
                    // shadow cast by a plain shape (cheap) instead of by the whole image content
                    shape.fill(Color.black).shadow(color: .black.opacity(0.45), radius: 12, y: 8)
                        .padding(30).drawingGroup().padding(-30)
                }
            }
    }
}

struct PlaylistCard: View {
    @EnvironmentObject var store: AppStore
    var pl: YtPlaylistRef
    var size: CGFloat = 150
    var mono = false
    var body: some View {
        Button { store.open(.collection(id: pl.id, title: pl.title)) } label: {
            VStack(alignment: .leading, spacing: 8) {
                CardArt(radius: size < 140 ? 14 : 16) {
                    CoverImage(url: URL(string: pl.thumb), radius: size < 140 ? 14 : 16)
                }
                .frame(width: size, height: size)
                .saturation(mono && !store.colorful ? 0 : 1)
                Text(pl.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).foregroundStyle(Color.ink)
                Text([pl.owner, pl.count ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(Color.dim).lineLimit(1)
            }
            .frame(width: size, alignment: .leading)
        }
        .buttonStyle(PlainPress())
    }
}

struct ArtistCircle: View {
    @EnvironmentObject var store: AppStore
    var a: ArtistRef
    var body: some View {
        Button { store.open(.artist(id: a.id, title: a.name)) } label: {
            VStack(spacing: 8) {
                AsyncImage(url: URL(string: a.thumb)) { img in img.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.06) }
                    .frame(width: 110, height: 110).clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.stroke))
                Text(a.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).foregroundStyle(Color.ink)
                if let s = a.subs, !s.isEmpty {
                    Text(s).font(.caption2).foregroundStyle(Color.dim).lineLimit(1)
                }
            }
            .frame(width: 120)
        }
        .buttonStyle(PlainPress())
    }
}

/** horizontal shelf with a title */
struct Shelf<Content: View>: View {
    var title: String
    var eyebrow: String? = nil
    var icon: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title, eyebrow: eyebrow, icon: icon, actionTitle: actionTitle, action: action)
                .padding(.horizontal, 18)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, 18)
            }
        }
    }
}

struct SectionHeader: View {
    @EnvironmentObject var store: AppStore
    var title: String
    var eyebrow: String? = nil
    var icon: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                if let e = eyebrow {
                    Text(e.uppercased()).font(DS.F.eyebrow).tracking(1.5).foregroundStyle(store.accentInk.opacity(0.9)).lineLimit(1)
                }
                HStack(spacing: 8) {
                    if let i = icon {
                        Image(systemName: i).foregroundStyle(store.accentInk)
                            .shadow(color: store.accentColor.opacity(store.colorful ? 0.6 : 0), radius: 6)
                    }
                    Text(title).font(DS.F.section).kerning(-0.5).lineLimit(1)
                }
            }
            Spacer()
            if let t = actionTitle, let a = action {
                Button(t, action: a).font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glass(14)
                    .foregroundStyle(Color.ink)
            }
        }
    }
}

struct PillButton: View {
    @EnvironmentObject var store: AppStore
    var title: String
    var icon: String
    var primary = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 18).padding(.vertical, 11)
                .foregroundStyle(primary ? store.onAccent : Color.ink)
                .background {
                    if primary {
                        Capsule().fill(store.accentColor)
                            .overlay(Capsule().strokeBorder(Color.white.opacity(store.accentIsDark ? 0.35 : 0), lineWidth: 1))
                    }
                }
                .modifier(OptionalGlass(on: !primary))
                .clipShape(Capsule())
        }
        .buttonStyle(PlainPress())
    }
}

struct OptionalGlass: ViewModifier {
    var on: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.glass(30) } else { content }
    }
}

struct ErrorBox: View {
    var text: String
    var retry: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.footnote).foregroundStyle(Color.dim)
            Spacer()
            Button(L("Erneut"), action: retry).font(.footnote.weight(.semibold))
        }
        .padding(14)
        .glass(14)
        .padding(.horizontal, 18)
    }
}

struct SkeletonCards: View {
    var n = 4
    var size: CGFloat = 150
    var body: some View {
        ForEach(0..<n, id: \.self) { _ in
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.06)).frame(width: size, height: size)
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06)).frame(width: 110, height: 10)
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.04)).frame(width: 70, height: 9)
            }
        }
    }
}

// MARK: async loading with cache, error state and retry (desktop: useQuery)

enum LoadPhase<T> {
    case loading
    case failed(String)
    case done(T)
}

struct Loadable<T, Content: View, Placeholder: View>: View {
    var key: String
    var load: () async throws -> T
    @ViewBuilder var content: (T) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var phase: LoadPhase<T> = .loading
    @State private var loadedKey = ""
    @State private var nonce = 0

    var body: some View {
        Group {
            switch phase {
            case .loading: placeholder()
            case .failed(let m): ErrorBox(text: m) { phase = .loading; nonce += 1 }
            case .done(let v): content(v)
            }
        }
        .task(id: "\(key)#\(nonce)") {
            if loadedKey != key { phase = .loading }
            do {
                let v = try await load()
                if Task.isCancelled { return }
                phase = .done(v)
                loadedKey = key
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled || error is CancellationError { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

extension Loadable where Placeholder == DefaultLoading {
    init(key: String, load: @escaping () async throws -> T, @ViewBuilder content: @escaping (T) -> Content) {
        self.key = key
        self.load = load
        self.content = content
        self.placeholder = { DefaultLoading() }
    }
}

struct DefaultLoading: View {
    var body: some View {
        ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 90)
    }
}

/** page title used at the top of every tab */
struct PageTitle: View {
    var title: String
    var eyebrow: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let e = eyebrow {
                EyebrowText(text: e)
            }
            HStack(spacing: 0) {
                Text(title).font(DS.F.display).kerning(-1.1)
                AccentDot().font(DS.F.display)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
    }
}

/** desktop .eyebrow: small, wide-tracked caps in the accent ink */
struct EyebrowText: View {
    @EnvironmentObject var store: AppStore
    var text: String
    var body: some View {
        Text(text.uppercased()).font(DS.F.eyebrow).tracking(1.6).foregroundStyle(store.accentInk.opacity(0.9)).lineLimit(1)
    }
}

/** the desktop title bar brand: the Chad face in a white-rimmed tile with an accent glow + "Chad Audio" */
struct BrandHeader: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        HStack(spacing: 10) {
            Image("ChadFace").resizable().scaledToFill()
                .scaleEffect(1.38, anchor: UnitPoint(x: 0.42, y: 0.56))
                .contrast(1.12).brightness(0.08)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(stops: [.init(color: .white.opacity(0.28), location: 0), .init(color: .clear, location: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
                .shadow(color: store.accentColor.opacity(0.8), radius: 10)
                .shadow(color: .black.opacity(0.45), radius: 5, y: 3)
            (Text("Chad ").fontWeight(.bold) + Text("Audio").fontWeight(.light).foregroundColor(.white.opacity(0.86)))
                .font(.system(size: 17))
                .kerning(-0.3)
                .shadow(color: .white.opacity(0.35), radius: 9)
            Text("PRO")
                .font(.system(size: 9.5, weight: .heavy)).tracking(1.2)
                .foregroundStyle(.black)
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .background(Capsule().fill(Color.white))
        }
    }
}

/** breathing room at the end of scroll views (the bottom player itself is a safe-area inset) */
struct BottomSpacer: View {
    var body: some View { Color.clear.frame(height: 24) }
}
