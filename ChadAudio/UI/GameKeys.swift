import SwiftUI

// Keys mode of the lyrics game: the falling words, what there is to do with them, the keys and the streak.

private let GOLD = Color(rgb: [255, 206, 92])
private let TRAP = Color(rgb: [255, 84, 100])

private extension NoteKind {
    func color(_ glow: Color) -> Color { self == .gold ? GOLD : self == .trap ? TRAP : self == .drop ? .white : glow }
}

/** a falling word: a clear tile that lights up as it nears its key. Hit: it flashes on the line; missed: it falls on. */
struct FallWord: View {
    let word: LiveWord
    /** 0 far away … 1 on the line */
    let near: Double
    let width: CGFloat
    let glow: Color
    @State private var shown = false

    var body: some View {
        let hit = word.hit
        let t = word.target
        let c = t.kind.color(glow)
        let gone = hit == .miss || (t.kind == .trap && hit != nil)
        // a drum hit without a word is a slim bar with a dot instead of an empty box
        let bare = t.text.isEmpty && t.kind != .trap && t.kind != .drop
        // tiles mode: a tall tile over the whole lane
        let tile = t.drum == TILE_DRUM
        let shape = RoundedRectangle(cornerRadius: bare ? 12 : 14, style: .continuous)
        content(t, missed: hit == .miss)
            .padding(.horizontal, 6)
            // beat mode: the kick a big tile, the snare a middle one, a hi-hat a small one
            .frame(width: width - (tile ? 4 : bare ? (t.drum == 4 ? 30 : 18) : 4),
                   height: tile ? 64 : bare ? (t.drum == 1 ? 30 : t.drum == 4 ? 20 : 26) : 42)
            // a clear glass tile: tinted in its colour, lit from above, brighter the nearer it is to the line
            .background {
                shape.fill(Color.white.opacity(word.held || word.part >= 0 ? 0.3 : 0))
            }
            .clearGlass(shape, tint: c, strength: (tile ? 0.55 : bare ? 0.35 : 0.1) + (tile ? 0.45 : 0.7) * near)
            .overlay {
                if t.kind != .tap { shape.strokeBorder(c.opacity(0.85), lineWidth: 1.5) }
            }
            // a thin shine along the top edge, like light on the rim of a glass
            .overlay(alignment: .top) {
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.75), .white.opacity(0)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 1.5)
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                if t.hint && hit == nil && !word.held {
                    Text(t.kind == .drop ? L("Beide Daumen") : t.kind.label)
                        .font(.system(size: 10, weight: .heavy))
                        .tracking(0.8)
                        .textCase(.uppercase)
                        .foregroundStyle(c.opacity(0.9))
                        .fixedSize()
                        .offset(y: bare ? -16 : -17)
                }
            }
            .scaleEffect(hit == nil ? (shown ? 1 : 0.7) : gone ? 0.92 : 1.22)
            .opacity(hit == nil ? (shown ? 1 : 0) : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: shown)
            .animation(gone ? .easeIn(duration: 0.45) : .easeOut(duration: 0.3), value: hit)
            .onAppear { shown = true }
    }

    @ViewBuilder private func content(_ t: GameTarget, missed: Bool) -> some View {
        if t.kind == .trap {
            Image(systemName: "xmark").font(.system(size: 18, weight: .black)).foregroundStyle(TRAP)
        } else if t.text.isEmpty && t.kind != .drop {
            HStack(spacing: 6) {
                if t.kind == .swipe && t.dir < 0 { arrow("chevron.left.2") }
                // a drum hit without a word: a note on it instead of a plain dot
                Image(systemName: "music.note")
                    .font(.system(size: t.drum == TILE_DRUM ? 20 : t.drum == 1 ? 16 : t.drum == 4 ? 10 : 14, weight: .heavy))
                    .foregroundStyle(missed ? TRAP : t.kind == .gold ? GOLD : .white)
                if t.kind == .swipe && t.dir > 0 { arrow("chevron.right.2") }
            }
        } else {
            HStack(spacing: 4) {
                if t.kind == .swipe && t.dir < 0 { arrow("chevron.left.2") }
                Text(t.kind == .drop && t.text.isEmpty ? "DROP" : t.text)
                    .font(.system(size: t.text.count <= 3 ? 21 : 19, weight: .heavy))
                    .foregroundStyle(missed ? TRAP : t.kind == .gold ? GOLD : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if t.kind == .swipe && t.dir > 0 { arrow("chevron.right.2") }
            }
        }
    }

    private func arrow(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .black)).foregroundStyle(.white)
    }
}

/** the part of a word that has to be held */
struct HoldTail: View {
    let held: Bool
    let glow: Color
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LinearGradient(colors: [glow.opacity(held ? 0.5 : 0.18), (held ? Color.white : glow).opacity(held ? 0.85 : 0.5)],
                                 startPoint: .top, endPoint: .bottom))
    }
}

/** the four keys. Each has its own touch, so two fingers can press two keys at once; the longer the streak,
    the brighter they are. */
struct GameKeys: View {
    let geo: KeyGeo
    let glow: Color
    let level: Int
    let press: (Int) -> Void
    let swipe: (Int, Int) -> Void
    let release: (Int) -> Void
    @State private var down: Set<Int> = []
    @State private var slid: [Int: Int] = [:]

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: KeyGeo.gap) {
                ForEach(0..<GAME_LANES, id: \.self) { l in
                    key(l, on: down.contains(l))
                }
            }
            .frame(height: KeyGeo.keyH)
            .padding(.bottom, KeyGeo.bottom)
        }
        .animation(.easeOut(duration: 0.09), value: down)
        .animation(.easeOut(duration: 0.5), value: level)
    }

    private func key(_ l: Int, on: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let idle = 0.06 + 0.07 * Double(level)
        let lit: Double = on ? 1 : min(0.6, idle * 2)
        let top: Color = on ? glow.opacity(0.55) : Color.clear
        // a glass key: Apple's glass on iOS 26 (drawn glass before), lit in the song's colour while pressed
        return shape
            .fill(LinearGradient(colors: [top, Color.clear], startPoint: .top, endPoint: .bottom))
            .gameGlass(shape, tint: glow, strength: lit)
            .overlay(shape.strokeBorder(Color.white.opacity(on ? 0.5 : 0.14), lineWidth: 1))
            .overlay(alignment: .top) {
                Capsule()
                    .fill(Color.white.opacity(on ? 1 : 0.45 + 0.08 * Double(level)))
                    .frame(height: 3)
                    .padding(.horizontal, 14)
                    .padding(.top, geo.hitY - geo.keyTop - 1.5)
            }
            // a pressed key sends light up its lane
            .background(alignment: .bottom) {
                LinearGradient(colors: [.clear, glow.opacity(0.34)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 300)
                    .offset(y: -KeyGeo.keyH + 20)
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(on ? 0.97 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !down.contains(l) {
                        down.insert(l)
                        press(l)
                    }
                    let dx = v.translation.width
                    let dir = dx > 16 ? 1 : dx < -16 ? -1 : 0
                    if dir != 0 && slid[l] != dir {
                        slid[l] = dir
                        swipe(l, dir)
                    }
                }
                .onEnded { _ in
                    down.remove(l)
                    slid[l] = nil
                    release(l)
                })
            .accessibilityElement()
            .accessibilityLabel(L("Taste {n}", ["n": l + 1]))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { press(l) }
    }
}

/** the streak: how many in a row, the ring fills up to the next level, below it the multiplier */
struct StreakRing: View {
    let combo: Int
    let ink: Color

    var body: some View {
        let lv = streakLevel(combo)
        let from = lv == 0 ? 0 : STREAKS[lv - 1]
        let to = lv < STREAKS.count ? STREAKS[lv] : from
        let part: Double = to > from ? Double(combo - from) / Double(to - from) : 1
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: 4)
            Circle().trim(from: 0, to: part)
                .stroke(ink, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(combo)")
                .font(.system(size: 17, weight: .heavy).monospacedDigit())
                .minimumScaleFactor(0.6)
                .padding(5)
        }
        .frame(width: 46, height: 46)
        .padding(4)
        .gameGlass(Circle(), tint: ink, strength: min(1, Double(lv) * 0.25))
        .overlay(alignment: .bottom) {
            if lv > 0 {
                Text("\(lv + 1)×")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.white))
                    .offset(y: 9)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: combo)
    }
}

/** what there is to do, shown before the start */
struct NoteLegend: View {
    let glow: Color
    let kinds: [NoteKind]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
            ForEach(kinds, id: \.self) { k in
                VStack(spacing: 5) {
                    Image(systemName: k.icon)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(k == .gold || k == .trap ? k.color(glow) : .white)
                        .frame(width: 44, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(k.color(glow).opacity(0.22)))
                    Text(k.label).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.C.text2)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/** the beat made visible: the hit line breathes on every beat of the song, every 4th beat a soft light rises
    from the keys. Nothing moves without a clear beat. */
struct BeatPulse: View {
    let p: Double
    let bar: Bool
    let glow: Color
    let hitY: CGFloat
    let keyTop: CGFloat

    var body: some View {
        let k: Double = bar ? p : p * 0.55
        let lineH: CGFloat = 2 + CGFloat(3 * k)
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [.clear, glow.opacity(0.16 * k)], startPoint: .top, endPoint: .bottom)
                    .frame(width: g.size.width, height: 220)
                    .offset(y: keyTop - 220)
                Capsule()
                    .fill(Color.white.opacity(0.08 + 0.42 * k))
                    .frame(width: g.size.width, height: lineH)
                    .offset(y: hitY - lineH / 2)
            }
        }
        .allowsHitTesting(false)
    }
}

/** how far off the beat the last presses were: the middle is right on it, left too early, right too late */
struct TimingMeter: View {
    let marks: [TimingMark]
    /** real s at the edge of the meter */
    let window: Double
    let glow: Color

    var body: some View {
        let w: CGFloat = 140
        ZStack {
            Capsule().fill(Color.white.opacity(0.1)).frame(width: w, height: 3)
            Rectangle().fill(Color.white.opacity(0.7)).frame(width: 2, height: 10)
            ForEach(Array(marks.enumerated()), id: \.element.id) { i, mk in
                let age: Double = Double(marks.count - 1 - i)
                let rel: Double = max(-1.0, min(1.0, -mk.e / max(0.01, window)))
                let x: CGFloat = CGFloat(rel) * w / 2
                Capsule()
                    .fill(color(mk.hit))
                    .frame(width: 3, height: 8)
                    .offset(x: x)
                    .opacity(max(0.15, 1 - age * 0.09))
            }
        }
        .frame(width: w + 8, height: 12)
        .animation(.easeOut(duration: 0.15), value: marks.last?.id)
    }

    private func color(_ h: GameHit) -> Color {
        switch h {
        case .perfect: return glow
        case .good: return Color(rgb: [120, 220, 140])
        default: return Color(rgb: [255, 190, 90])
        }
    }
}

// MARK: - game glass

extension View {
    /** a still panel of the game in Liquid Glass: Apple's real glass on iOS 26, the clear tile before it */
    @ViewBuilder func gameGlass<S: InsettableShape>(_ shape: S, tint: Color, strength: Double = 0) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            // never .interactive(): it takes the touch and the keys' gestures would no longer fire
            self.glassEffect(.regular.tint(tint.opacity(0.1 + 0.45 * strength)), in: shape)
        } else {
            self.modifier(ClearGlass(shape: shape, tint: tint, strength: strength))
        }
        #else
        self.modifier(ClearGlass(shape: shape, tint: tint, strength: strength))
        #endif
    }

    /** moving things (the falling words): drawn glass – a live glass on every tile in every frame costs too much */
    func clearGlass<S: InsettableShape>(_ shape: S, tint: Color, strength: Double) -> some View {
        modifier(ClearGlass(shape: shape, tint: tint, strength: strength, glow: false))
    }
}

/** glass drawn by hand: a tinted body, light falling in from the top, a bright rim and a glow under it */
struct ClearGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color
    /** 0 faint … 1 lit */
    let strength: Double
    /** a soft glow under it – only for things that stand still (a blurred shadow costs a render pass per frame) */
    var glow = true

    func body(content: Content) -> some View {
        let s = max(0, min(1, strength))
        content
            .background {
                ZStack {
                    shape.fill(tint.opacity(0.08 + 0.32 * s))
                    shape.fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.05), .clear, .white.opacity(0.06)],
                                              startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0.1), tint.opacity(0.55), .white.opacity(0.28)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
            }
            .shadow(color: tint.opacity(glow ? 0.5 * s : 0), radius: glow ? 4 + 10 * s : 0, y: glow ? 2 : 0)
    }
}

/** the game's backdrop moves: three soft colour lights drift slowly, so the glass has something to bend.
    The drift is one endless animation the render server runs by itself – no view update per frame. */
struct LiquidBlobs: View {
    let a: Color
    let b: Color
    @State private var go = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                blob(a, 0.9 * w)
                    .position(x: w * (go ? 0.42 : 0.18), y: h * (go ? 0.38 : 0.22))
                    .animation(.easeInOut(duration: 13).repeatForever(autoreverses: true), value: go)
                blob(b, 0.8 * w)
                    .position(x: w * (go ? 0.6 : 0.85), y: h * (go ? 0.68 : 0.45))
                    .animation(.easeInOut(duration: 17).repeatForever(autoreverses: true), value: go)
                blob(a, 0.7 * w)
                    .position(x: w * (go ? 0.62 : 0.3), y: h * (go ? 0.8 : 0.9))
                    .animation(.easeInOut(duration: 21).repeatForever(autoreverses: true), value: go)
            }
        }
        .drawingGroup()
        .allowsHitTesting(false)
        .onAppear { go = true }
    }

    private func blob(_ c: Color, _ d: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [c.opacity(0.55), c.opacity(0.18), .clear], center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
    }
}
