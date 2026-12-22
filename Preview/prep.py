# Runs on the CI Mac only: puts demo data into the checkout so the simulator has something to show.
import io
A = 'ChadAudio/'
def patch(f, *reps):
    s = io.open(A + f, encoding='utf-8', newline='').read().replace('\r\n', '\n')
    for a, b in reps:
        assert a in s, (f, a)
        s = s.replace(a, b)
    io.open(A + f, 'w', encoding='utf-8', newline='').write(s)

patch('App/ChadAudioApp.swift', ('            RootView()\n', '            DemoRoot()\n'))
patch('UI/NowPlayingView.swift', ('private var tab: NPTab = .cover', 'private var tab: NPTab = DEMO == "lyrics" ? .lyrics : DEMO == "queue" ? .queue : .cover'))
patch('UI/NowPlayingView.swift', ('            .fullScreenCover(item: $game) { g in\n', '            .task { if DEMO == "pgame" { try? await Task.sleep(nanoseconds: 1_500_000_000); if let t = store.current { game = await GSLaunch.load(t, store) } } }\n            .fullScreenCover(item: $game) { g in\n'))
patch('UI/LyricsGame.swift',
      ('            self.store?.resume()\n', ''),
      ('resuming == nil && s.playing &&', 'resuming == nil && DEMO_OFF &&'),
      ('        store?.pauseIt()\n    }\n\n    /** 3, 2, 1', '        demoStop = CACurrentMediaTime()\n    }\n\n    /** 3, 2, 1'),
      ('        goAt += CACurrentMediaTime() - pausedAt\n', '        goAt += CACurrentMediaTime() - pausedAt\n        demoT0 += CACurrentMediaTime() - demoStop\n        demoStop = 0\n        print("GAME resumed, lives", stats.lives, "combo", stats.combo)\n'))
patch('UI/LyricsGame.swift', ('        relayout()\n        loadBeat()\n', '        if DEMO.hasPrefix("gamebeat") { map = demoMap(); beatState = map == nil ? .none : .ready }\n        relayout()\n        let c = targets.reduce(into: [NoteKind: Int]()) { $0[$1.kind, default: 0] += 1 }\n        let gaps = zip(targets.dropFirst(), targets).map { $0.t - $1.t }\n        print("GAME notes", targets.count, c, "min gap", gaps.min() ?? 0, "max", gaps.max() ?? 0, "text", targets.filter { !$0.text.isEmpty }.count)\n'))
patch('UI/LyricsGame.swift',
      ('s.playing', 'DEMO_ON'), ('s.buffering', 'DEMO_OFF'),
      ('        if s.isLocal { return smoothPos', '        if DEMO.hasPrefix("game") { return demoPos(startAt, rate()) }\n        if s.isLocal { return smoothPos'),
      ('        s.seek(startAt)\n', '        demoT0 = CACurrentMediaTime()\n'),
      ('        let pr = progOf(pos)\n        if pr > prog', '        demoBot(pos, rt)\n        let pr = progOf(pos)\n        if pr > prog'),
      ('.onAppear { m.open(store) }', '''.onAppear {
            m.open(store)
            if DEMO == "game" || DEMO == "gamebeat" { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { m.start() } }
        }'''),
      ('        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { phase = how }\n',
       '        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { phase = how }\n        print("GAME end", how, "judged", stats.judged, "of", targets.filter { $0.kind != .trap }.count, "acc", stats.acc, "lives", stats.lives, "score", stats.score, "best", stats.best)\n'))
s = io.open(A + 'UI/LyricsGame.swift', encoding='utf-8').read()
s += '''
func demoMap() -> BeatMap? {
    return nil
}
extension LyricsGameModel {
    /** plays every word right, to see that each task can be finished */
    func demoBot(_ pos: Double, _ rt: Double) {
        if stats.combo == 14 && !demoPaused {
            demoPaused = true
            print("GAME pause, live", live.count)
            togglePause()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.togglePause() }
            return
        }
        for w in live where w.hit == nil {
            let t = w.target
            let dt = (t.t - pos) / rt
            guard dt <= 0.01, t.kind != .trap, !w.held else { continue }
            press(t.lane, at: .zero)
            if t.kind == .both || t.kind == .drop { press(t.lane2, at: .zero) }
            if t.kind == .swipe { swipe(t.lane, t.dir) }
            print("GAME", t.kind, "dt", Int(dt * 1000), "combo", stats.combo, "x", streakLevel(stats.combo) + 1, "score", stats.score, "shield", stats.shield, "lives", stats.lives)
        }
    }
}
'''
io.open(A + 'UI/LyricsGame.swift', 'w', encoding='utf-8').write(s)
io.open(A + 'Demo.swift', 'w', encoding='utf-8').write(io.open('Preview/Demo.txt', encoding='utf-8').read())

s = io.open(A + 'Player/LocalEngine.swift', encoding='utf-8', newline='').read().replace('\r\n', '\n')
k = '        engine.connect(hear, to: engine.mainMixerNode, format: stdFormat)\n'
assert s.count(k) == 1
i = s.index('engine.attach')
i = s.rindex('\n', 0, i) + 1
s = s[:i] + '        try? engine.enableManualRenderingMode(.offline, format: stdFormat, maximumFrameCount: 4096)\n' + s[i:]
io.open(A + 'Player/LocalEngine.swift', 'w', encoding='utf-8', newline='').write(s)

patch('UI/SearchView.swift',
      ('    @State private var text = ""\n', '    @State private var text = DEMO == "searchpm" ? "podcast" : ""\n'),
      ('    @State private var query = ""\n', '    @State private var query = DEMO == "searchpm" ? "podcast" : ""\n'),
      ('    @AppStorage("searchPodcasts") private var podcasts = false\n', '    @AppStorage("searchPodcasts") private var podcasts = DEMO == "searchpm"\n'))

patch('UI/EnhancePanel.swift', ('        .accessibilityElement()\n        .accessibilityLabel("AI Enhance")', '        .onAppear { if DEMO0 == "enh" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { var r = EnhanceBrain.Report(); r.ready = true; r.stab = 88; EnhanceLive.shared.report = r; open = true } } }\n        .accessibilityElement()\n        .accessibilityLabel("AI Enhance")'))
