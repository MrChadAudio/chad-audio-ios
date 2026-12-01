import Foundation
import AVFoundation
import QuartzCore

// Pro: plays downloaded songs through the app's own audio engine, so the sound can be shaped:
//   • Slowed + Reverb / Speed Up (varispeed like a record + a real hall)
//   • 8D audio (the music circles around your head)
//   • AI transition: two decks like a DJ setup. Tempo matched, started on the downbeat and kept on the beat
//     (beat lock), bass swap, high-pass sweep and reverb on the old song, vocal hand-over – port of the
//     desktop's beat mix
//   • a live level meter that drives the background reaction
//
// Graph per deck: player → pmix (sample rate) → varispeed (mode) → timePitch (tempo match) → EQ → reverb
//                 → fader ─→ bus (8D pan, meter) → main mixer

/** live level of the music for the background (0…1), written on the audio thread */
final class AudioMeter {
    static let shared = AudioMeter()
    private let lock = NSLock()
    private var _level: Float = 0
    private var _bass: Float = 0
    private var _at: CFTimeInterval = 0
    var level: Float { lock.withLock { CACurrentMediaTime() - _at < 0.5 ? _level : 0 } }
    var bass: Float { lock.withLock { CACurrentMediaTime() - _at < 0.5 ? _bass : 0 } }
    var live: Bool { lock.withLock { CACurrentMediaTime() - _at < 0.5 } }
    fileprivate func push(_ l: Float, _ b: Float) {
        lock.withLock {
            // fast attack, slower release – reads like a VU needle
            _level = l > _level ? _level + (l - _level) * 0.6 : _level + (l - _level) * 0.18
            _bass = b > _bass ? _bass + (b - _bass) * 0.7 : _bass + (b - _bass) * 0.2
            _at = CACurrentMediaTime()
        }
    }
}

enum FxKey: Hashable { case gain, cut, lo, mid, hi, vox, rev, rate }

final class Deck {
    let n: Int
    let player = AVAudioPlayerNode()
    let pmix = AVAudioMixerNode()
    let vari = AVAudioUnitVarispeed()
    let tp = AVAudioUnitTimePitch()
    let eq = AVAudioUnitEQ(numberOfBands: 5)
    let rev = AVAudioUnitReverb()
    let fader = AVAudioMixerNode()

    var file: AVAudioFile?
    var fileFormat: AVAudioFormat?
    var trackId = ""
    var segStart: Double = 0
    var gen = 0
    var scheduled = false
    var pausedPos: Double = 0
    private var lastPos: Double = 0
    var values: [FxKey: Double] = [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .rate: 1]
    /** playback mode (same on both decks): varispeed rate and reverb amount */
    var modeRate: Double = 1
    var modeWet: Double = 0

    init(_ n: Int) {
        self.n = n
        let b = eq.bands
        b[0].filterType = .highPass; b[0].frequency = 20; b[0].bypass = true
        b[1].filterType = .lowShelf; b[1].frequency = 110; b[1].gain = 0; b[1].bypass = false
        b[2].filterType = .parametric; b[2].frequency = 900; b[2].bandwidth = 1.6; b[2].gain = 0; b[2].bypass = false
        b[3].filterType = .highShelf; b[3].frequency = 6500; b[3].gain = 0; b[3].bypass = false
        // the sung range – stands in for the desktop's vocal stem
        b[4].filterType = .parametric; b[4].frequency = 2400; b[4].bandwidth = 1.3; b[4].gain = 0; b[4].bypass = false
        eq.globalGain = 0
        rev.loadFactoryPreset(.largeHall)
        rev.wetDryMix = 0
        vari.rate = 1
        tp.rate = 1
        tp.pitch = 0
        tp.bypass = true
        fader.outputVolume = 1
    }

    var duration: Double {
        guard let f = file else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    /** song position (s) – from the player's own sample clock, so it is exact in every mode */
    var position: Double {
        if player.isPlaying, let nt = player.lastRenderTime, nt.isSampleTimeValid,
           let pt = player.playerTime(forNodeTime: nt), pt.sampleRate > 0 {
            let p = max(0, min(duration, segStart + Double(pt.sampleTime) / pt.sampleRate))
            lastPos = p
            return p
        }
        return player.isPlaying ? lastPos : pausedPos
    }

    /** total speed of this deck (mode × tempo match) */
    var speed: Double { modeRate * (values[.rate] ?? 1) }

    /** cut: 0 = off, 1 = bass gone (≈ 250 Hz high-pass), 1.5 = thin (≈ 1.5 kHz) */
    static func cutHz(_ c: Double) -> Float {
        if c <= 0.01 { return 20 }
        return Float(c <= 1 ? 20 * pow(12.5, c) : 250 * pow(6, (c - 1) * 2))
    }

    func set(_ k: FxKey, _ v: Double) {
        values[k] = v
        switch k {
        case .gain: fader.outputVolume = Float(max(0, min(1.2, v)))
        case .cut:
            eq.bands[0].bypass = v <= 0.01
            eq.bands[0].frequency = Deck.cutHz(v)
        case .lo: eq.bands[1].gain = Float(v)
        case .mid: eq.bands[2].gain = Float(v)
        case .hi: eq.bands[3].gain = Float(v)
        case .vox: eq.bands[4].gain = Float(v)
        case .rev: applyWet()
        case .rate: tp.rate = Float(max(0.5, min(2, v)))
        }
    }

    func applyWet() {
        rev.wetDryMix = Float(max(0, min(1, modeWet + (values[.rev] ?? 0))) * 100)
    }

    func applyMode() {
        vari.rate = Float(max(0.25, min(4, modeRate)))
        applyWet()
    }

    func resetFx() {
        for (k, v) in [(FxKey.gain, 1.0), (.cut, 0), (.lo, 0), (.mid, 0), (.hi, 0), (.vox, 0), (.rev, 0), (.rate, 1)] { set(k, v) }
    }
}

/** one parameter glide (seconds on the host clock) */
private struct Ramp {
    let deck: Int
    let key: FxKey
    var from: Double?
    let to: Double
    let start: Double
    let dur: Double
}

@MainActor
final class LocalEngine {
    weak var store: AppStore?

    private let engine = AVAudioEngine()
    private let bus = AVAudioMixerNode()
    private(set) var decks = [Deck(0), Deck(1)]
    private(set) var cur = 0
    private(set) var playing = false
    private let stdFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    private var ramps: [Ramp] = []
    private var actions: [(at: Double, gen: Int, fn: () -> Void)] = []
    private var timer: DispatchSourceTimer?
    private var lastReport: Double = 0
    private var eightD = false
    private var eightDPhase: Double = 0
    private var lastTick: Double = 0
    private var observers: [NSObjectProtocol] = []

    var active: Deck { decks[cur] }
    var loadedId: String { active.file != nil ? active.trackId : "" }
    var position: Double { active.position }
    var duration: Double { active.duration }

    init() {
        engine.attach(bus)
        for d in decks {
            for node in [d.player, d.pmix, d.vari, d.tp, d.eq, d.rev, d.fader] as [AVAudioNode] { engine.attach(node) }
            engine.connect(d.player, to: d.pmix, format: stdFormat)
            engine.connect(d.pmix, to: d.vari, format: stdFormat)
            engine.connect(d.vari, to: d.tp, format: stdFormat)
            engine.connect(d.tp, to: d.eq, format: stdFormat)
            engine.connect(d.eq, to: d.rev, format: stdFormat)
            engine.connect(d.rev, to: d.fader, format: stdFormat)
            engine.connect(d.fader, to: bus, format: stdFormat)
            d.fileFormat = stdFormat
        }
        engine.connect(bus, to: engine.mainMixerNode, format: stdFormat)
        bus.installTap(onBus: 0, bufferSize: 1024, format: nil) { buf, _ in
            guard let data = buf.floatChannelData else { return }
            let n = Int(buf.frameLength)
            if n == 0 { return }
            let stereo = buf.format.channelCount > 1
            var sum: Float = 0, low: Float = 0, lp: Float = 0
            let a: Float = 0.02 // ≈ 140 Hz one-pole at 44.1 kHz
            for i in 0..<n {
                let s = stereo ? (data[0][i] + data[1][i]) * 0.5 : data[0][i]
                sum += s * s
                lp += (s - lp) * a
                low += lp * lp
            }
            let rms = sqrt(sum / Float(n)), lrms = sqrt(low / Float(n))
            // map −42…−6 dBFS to 0…1
            func norm(_ r: Float) -> Float { max(0, min(1, (20 * log10(r + 1e-7) + 42) / 36)) }
            AudioMeter.shared.push(norm(rms), norm(lrms * 1.6))
        }
        engine.prepare()

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.configChanged() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.interrupted() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            // headphones pulled out → pause, like every music app
            Task { @MainActor in if self?.playing == true { self?.store?.pauseIt() } }
        })
    }

    // MARK: transport

    /** load a downloaded song and (optionally) start it at `at` seconds; false when the file can't be opened */
    @discardableResult
    func load(_ t: Track, url: URL, at: Double, autoplay: Bool, fadeIn: Double = 0) -> Bool {
        abortTransition(keepNew: false)
        ramps.removeAll()
        let other = decks[1 - cur]
        stopDeck(other)
        other.file = nil
        other.trackId = ""
        let d = active
        stopDeck(d)
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else {
            d.file = nil; d.trackId = ""
            setPlaying(false)
            return false
        }
        attach(f, to: d)
        d.trackId = t.id
        d.resetFx()
        d.tp.bypass = true
        syncMode(d)
        plan = nil
        failedFor = ""
        if fadeIn > 0 { d.set(.gain, 0) }
        schedule(d, from: at)
        d.pausedPos = max(0, min(d.duration, at))
        SongAnalyzer.shared.analyze(t.id, file: url)
        if autoplay {
            guard startEngine() else { setPlaying(false); return false }
            d.player.play()
            setPlaying(true)
            if fadeIn > 0 { ramp(d, .gain, to: 1, sec: fadeIn) }
        } else {
            setPlaying(false)
        }
        startTimer()
        return true
    }

    func play() {
        let d = active
        guard d.file != nil else { return }
        guard startEngine() else { return }
        if !d.player.isPlaying {
            // a deck that ran out or was reset by a route change is scheduled again from where it was
            if !d.scheduled { schedule(d, from: d.pausedPos >= d.duration - 0.3 ? 0 : d.pausedPos) }
            d.player.play()
        }
        setPlaying(true)
        startTimer()
    }

    func pause() {
        if let t = tr { abortTransition(keepNew: t.committed) }
        let d = active
        d.pausedPos = d.position
        d.player.pause()
        setPlaying(false)
        // stop the engine a moment later (saves battery) – unless playback resumed meanwhile
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !self.playing else { return }
            self.engine.pause()
        }
    }

    func seek(_ s: Double) {
        if let t = tr { abortTransition(keepNew: t.committed) }
        plan = nil
        failedFor = ""
        let d = active
        guard d.file != nil else { return }
        let was = playing
        stopDeck(d, keepPos: false)
        schedule(d, from: s)
        d.pausedPos = max(0, min(d.duration, s))
        if was, startEngine() { d.player.play() }
    }

    /** nothing is played here any more (the web player took over) */
    func stop() {
        abortTransition(keepNew: false)
        ramps.removeAll()
        for d in decks { stopDeck(d); d.file = nil; d.trackId = "" }
        setPlaying(false)
        if engine.isRunning { engine.pause() }
        timer?.cancel(); timer = nil
    }

    // MARK: effects

    func setMode(rate: Double, reverb: Double) {
        for d in decks {
            d.modeRate = rate
            d.modeWet = reverb
            d.applyMode()
        }
    }

    func set8D(_ on: Bool) {
        eightD = on
        if on { startTimer() }
    }

    private func syncMode(_ d: Deck) {
        let o = decks[1 - d.n]
        d.modeRate = o.modeRate; d.modeWet = o.modeWet
        d.applyMode()
    }

    // MARK: engine plumbing

    private func startEngine() -> Bool {
        if engine.isRunning { return true }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            return true
        } catch {
            NSLog("[ChadAudio] engine start failed: \(error.localizedDescription)")
            return false
        }
    }

    private func attach(_ f: AVAudioFile, to d: Deck) {
        // the player → pmix connection carries the file's own format (pmix converts it); pmix is a mixer,
        // so this works while the engine runs
        if d.fileFormat != f.processingFormat {
            engine.disconnectNodeOutput(d.player)
            engine.connect(d.player, to: d.pmix, format: f.processingFormat)
            d.fileFormat = f.processingFormat
        }
        d.file = f
    }

    private func schedule(_ d: Deck, from sec: Double) {
        guard let f = d.file else { return }
        let sr = f.processingFormat.sampleRate
        let start = AVAudioFramePosition(max(0, min(sec, d.duration - 0.05)) * sr)
        let count = AVAudioFrameCount(max(1, f.length - start))
        d.segStart = Double(start) / sr
        d.gen += 1
        d.scheduled = true
        let g = d.gen, n = d.n
        d.player.scheduleSegment(f, startingFrame: start, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.segmentEnded(deck: n, gen: g) }
        }
    }

    private func stopDeck(_ d: Deck, keepPos: Bool = true) {
        if keepPos { d.pausedPos = d.position }
        d.gen += 1 // stop() fires the completion handler – that call is ignored
        d.scheduled = false
        d.player.stop()
    }

    private func segmentEnded(deck n: Int, gen: Int) {
        let d = decks[n]
        guard d.gen == gen else { return }
        d.scheduled = false
        if let t = tr, n == t.from { return } // the old deck of a transition ran out – the transition handles it
        guard n == cur else { return }
        d.pausedPos = d.duration
        d.player.stop()
        setPlaying(false)
        store?.localEnded()
    }

    private func setPlaying(_ p: Bool) {
        if playing == p { return }
        playing = p
        store?.localState(playing: p)
    }

    private func configChanged() {
        // route / format change (headphones, AirPlay …) stopped the engine – continue where it was
        if let t = tr { abortTransition(keepNew: t.committed) }
        let d = active
        guard d.file != nil else { return }
        let was = playing
        let pos = d.position
        stopDeck(d, keepPos: false)
        schedule(d, from: pos)
        d.pausedPos = pos
        if was, startEngine() { d.player.play() } else { setPlaying(false) }
    }

    private func interrupted() {
        guard playing else { return }
        if let t = tr { abortTransition(keepNew: t.committed) }
        active.pausedPos = active.position
        active.player.pause()
        setPlaying(false)
    }

    // MARK: ticker (50×/s: glides, transition timeline, beat lock, 8D; 4×/s: position to the store)

    private func startTimer() {
        if timer != nil { return }
        lastTick = 0
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(4))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        t.resume()
        timer = t
    }

    static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    private func tick() {
        let now = LocalEngine.now()
        let dt = lastTick > 0 ? min(0.1, now - lastTick) : 0.02
        lastTick = now
        // glides
        if !ramps.isEmpty {
            var keep: [Ramp] = []
            for var r in ramps {
                if now < r.start { keep.append(r); continue }
                let d = decks[r.deck]
                if r.from == nil { r.from = d.values[r.key] ?? 0 }
                let k = r.dur > 0 ? min(1, (now - r.start) / r.dur) : 1
                let e = k * k * (3 - 2 * k) // smoothstep
                d.set(r.key, r.from! + (r.to - r.from!) * e)
                if k < 1 { keep.append(r) }
            }
            ramps = keep
        }
        // timeline of the transition
        if !actions.isEmpty {
            let due = actions.filter { $0.at <= now }.sorted { $0.at < $1.at }
            actions.removeAll { $0.at <= now }
            for a in due where a.gen == trGen { a.fn() }
        }
        beatLock()
        // 8D: the music circles slowly around the head (one turn ≈ 8 s), a little softer behind you
        if eightD && playing {
            eightDPhase += dt * 2 * .pi / 8
            bus.pan = Float(sin(eightDPhase) * 0.88)
            bus.outputVolume = Float(0.93 + 0.07 * cos(eightDPhase))
        } else if bus.pan != 0 || bus.outputVolume != 1 {
            // glide back to the centre instead of jumping
            bus.pan = abs(bus.pan) < 0.02 ? 0 : bus.pan * 0.85
            bus.outputVolume = bus.outputVolume > 0.995 ? 1 : bus.outputVolume + (1 - bus.outputVolume) * 0.2
        }
        if now - lastReport >= 0.25 {
            lastReport = now
            if active.file != nil { store?.localTime(active.position, active.duration) }
            checkTransition()
        }
        if !playing && ramps.isEmpty && tr == nil && actions.isEmpty && bus.pan == 0 && bus.outputVolume == 1 {
            timer?.cancel(); timer = nil
        }
    }

    private func ramp(_ d: Deck, _ k: FxKey, to v: Double, sec: Double) {
        let now = LocalEngine.now()
        ramps.removeAll { $0.deck == d.n && $0.key == k }
        ramps.append(Ramp(deck: d.n, key: k, from: nil, to: v, start: now, dur: max(0, sec)))
        startTimer()
    }

    private func post(_ d: Deck, _ sec: Double, _ vals: [FxKey: Double]) {
        for (k, v) in vals { ramp(d, k, to: v, sec: sec) }
    }

    // MARK: AI transition

    private struct Plan {
        let next: Track
        let ratio: Double
        let matched: Bool
        let startA: Double   // A's song time where the mix starts (a downbeat when matched)
        let startB: Double   // B's song time it starts from (its first downbeat)
        let mix: Double      // audible length (output seconds)
        let bars: Int
        let barOut: Double
        let beatOut: Double
        let trim: Double
        let beatA: Double    // beat length in song seconds
        let beatB: Double
    }
    private struct Tr {
        let from: Int
        let to: Int
        let plan: Plan
        let t0: Double       // host seconds when the mix starts
        var committed = false
        var locked = true    // beat lock active (until the old song fades)
    }
    private var plan: Plan?
    private var planFor = ""
    private var tr: Tr?
    private var trGen = 0
    private var extendedFor = ""
    private var failedFor = ""

    var inTransition: Bool { tr != nil }

    private func checkTransition() {
        guard let s = store, playing, tr == nil, active.file != nil else { return }
        let A = active
        guard A.trackId == s.current?.id else { return }
        let dur = A.duration
        let pos = A.position
        let remOut = (dur - pos) / A.speed
        // make sure the next song is there in time
        let next = s.peekNext()
        if next == nil, remOut < 75, s.settings.autoplay, extendedFor != A.trackId {
            extendedFor = A.trackId
            Task { await s.extendAutoplay() }
        }
        guard let nx = next else { return }
        if remOut < 150, !Downloads.shared.has(nx.id) { Downloads.shared.ensure(nx) }
        guard s.settings.aiTransition, s.settings.repeatMode != .one, dur > 40, failedFor != A.trackId, nx.id != A.trackId else { return }
        guard let urlB = Downloads.shared.localURL(nx.id) else { return }
        guard let anA = SongAnalyzer.shared.cached(A.trackId) else {
            if let u = Downloads.shared.localURL(A.trackId) { SongAnalyzer.shared.analyze(A.trackId, file: u) }
            return
        }
        guard let anB = SongAnalyzer.shared.cached(nx.id) else { SongAnalyzer.shared.analyze(nx.id, file: urlB); return }
        if plan == nil || planFor != A.trackId + ">" + nx.id {
            planFor = A.trackId + ">" + nx.id
            plan = makePlan(anA, anB, next: nx, pos: pos, speed: A.speed)
            if plan == nil { failedFor = A.trackId; return }
        }
        guard let p = plan else { return }
        let toStart = (p.startA - pos) / A.speed
        if toStart < 0.2 {
            // missed (seek, late download): no transition for this song – it simply ends
            plan = nil; failedFor = A.trackId
            return
        }
        // load B and arm it ~2.5 s ahead (sample-accurate start on A's downbeat)
        if toStart <= 2.5 { arm(p, urlB: urlB) }
    }

    private func makePlan(_ a: SongAnalysis, _ b: SongAnalysis, next: Track, pos: Double, speed: Double) -> Plan? {
        // tempo: B is matched to A when the tempi are within 10 % (half / double time allowed)
        var ratio = 1.0, matched = false
        if a.hasBeat && b.hasBeat {
            let cands = [a.bpm / b.bpm, a.bpm * 2 / b.bpm, a.bpm / (b.bpm * 2)]
            let r = cands.min { abs($0 - 1) < abs($1 - 1) }!
            if abs(r - 1) <= 0.1 { ratio = r; matched = true }
        }
        let MIX_END = 2.5
        let beatOut = a.hasBeat ? a.beatSec / speed : 0
        let barOut = beatOut * 4
        var bars = 0
        var mix = 6.0
        if matched && barOut > 0.8 && barOut < 4 {
            bars = max(3, min(6, Int((8 / barOut).rounded())))
            mix = Double(bars) * barOut
        } else {
            matched = false
            ratio = 1
        }
        let end = min(a.lastSound, a.dur)
        // latest start so the old song is gone MIX_END before its real end (skips fade-out tails)
        var latest = end - (MIX_END + mix * 0.85) * speed
        if matched { latest = a.downbeat(atOrBefore: latest) }
        var startA = latest
        // the outro (energy clearly below the average) is the natural place – if it comes earlier
        if a.outroAt < latest - 1, a.outroAt > a.dur * 0.72 {
            startA = matched ? a.downbeat(atOrAfter: a.outroAt) : a.outroAt
            if startA > latest { startA = latest }
        }
        // never in the middle of the song
        if startA < a.dur * 0.7 { startA = max(latest, a.dur * 0.7) }
        if startA < pos + 3 * speed {
            // too late for the planned spot (seek near the end): a short blend soon, if there is still time
            let left = (end - pos) / speed - MIX_END
            if left < 7 { return nil }
            startA = matched ? a.downbeat(atOrAfter: pos + 3 * speed) : pos + 3 * speed
            if (end - startA) / speed - MIX_END < 4 { return nil }
            mix = min(mix, max(4, (end - startA) / speed - MIX_END))
            if matched { bars = max(2, Int(mix / barOut)); mix = Double(bars) * barOut }
        }
        // B starts on its first downbeat (where the music begins), or where its sound starts
        var startB = max(0, b.firstSound - 0.03)
        if matched {
            let db = b.downbeat(atOrBefore: b.firstSound + 0.08)
            startB = db >= 0 && db <= b.firstSound + 0.08 && b.firstSound - db < b.beatSec * 4 ? db : b.downbeat(atOrAfter: b.firstSound)
            if startB > b.firstSound + 8 { startB = max(0, b.firstSound - 0.03) }
        }
        // loudness: a louder incoming song is trimmed to the playing one (never boosted)
        let trim = max(0.6, min(1, pow(10, (a.lvlAvg - b.lvlAvg) / 20)))
        return Plan(next: next, ratio: ratio, matched: matched, startA: startA, startB: startB, mix: mix, bars: bars,
                    barOut: barOut, beatOut: beatOut, trim: trim, beatA: a.beatSec, beatB: b.beatSec)
    }

    /** load the next song on the free deck and start it exactly when A reaches the planned point */
    private func arm(_ p: Plan, urlB: URL) {
        guard tr == nil else { return }
        let A = active, B = decks[1 - cur]
        guard let nt = A.player.lastRenderTime, nt.isHostTimeValid, nt.isSampleTimeValid,
              let pt = A.player.playerTime(forNodeTime: nt), pt.sampleRate > 0 else { return }
        guard let f = try? AVAudioFile(forReading: urlB), f.length > 0 else { plan = nil; failedFor = A.trackId; return }
        stopDeck(B)
        attach(f, to: B)
        B.trackId = p.next.id
        syncMode(B)
        // the new song comes in as instrumental: no bass, vocals down, a little reverb
        B.resetFx()
        B.tp.bypass = !p.matched
        B.set(.gain, 0); B.set(.cut, 1); B.set(.vox, -9); B.set(.rev, 0.22); B.set(.rate, p.ratio)
        schedule(B, from: p.startB)
        B.pausedPos = p.startB
        // host time when A reaches startA
        let posA = A.segStart + Double(pt.sampleTime) / pt.sampleRate
        let secs = max(0.05, (p.startA - posA) / A.speed)
        let hostStart = nt.hostTime + AVAudioTime.hostTime(forSeconds: secs)
        B.player.play(at: AVAudioTime(hostTime: hostStart))
        trGen += 1
        tr = Tr(from: cur, to: 1 - cur, plan: p, t0: AVAudioTime.seconds(forHostTime: hostStart))
        runMix()
    }

    /** the audible mix – the desktop's AI Transition timeline (all times in output seconds from the start) */
    private func runMix() {
        guard let t = tr else { return }
        let p = t.plan
        let A = decks[t.from], B = decks[t.to]
        let mix = p.mix
        let tSwap = p.bars > 0 ? Double(max(1, Int((Double(p.bars) * 0.375).rounded()))) * p.barOut : mix * 0.35
        let tOut = tSwap + mix * 0.15
        let tVox = tSwap + mix * 0.2
        let tEnd = tOut + mix * 0.3 + 0.3
        let swapSec = p.beatOut > 0 ? max(0.25, min(0.6, p.beatOut * 0.9)) : 0.6
        let g = trGen
        func at(_ sec: Double, _ fn: @escaping () -> Void) { actions.append((t.t0 + sec, g, fn)) }

        at(0) { [weak self] in
            guard let self else { return }
            // the new instrumental comes up under the old song; the old one steps back a little (headroom)
            self.post(B, tSwap * 0.85, [.gain: p.trim])
            self.post(A, tSwap, [.gain: 0.84, .rev: 0.15])
        }
        at(tSwap) { [weak self] in
            guard let self else { return }
            // bass swap on the bar line: the old song loses its bass and body, its vocal rings out in reverb
            self.post(A, swapSec, [.cut: 1])
            self.post(A, mix * 0.18, [.lo: -18, .hi: -8, .rev: 0.34])
            self.post(B, swapSec, [.cut: 0])
            self.post(B, mix * 0.3, [.rev: 0.09])
            self.commit()
        }
        at(tVox) { [weak self] in
            guard let self else { return }
            // the old vocal ducks first, then the new one comes in – two singers never clash
            self.post(A, mix * 0.12, [.vox: -10])
            self.post(B, mix * 0.18, [.vox: 0])
        }
        at(tOut) { [weak self] in
            guard let self else { return }
            // fade + high-pass sweep the lingering vocal out; from here B runs free
            self.post(A, mix * 0.3, [.gain: 0, .cut: 1.5])
            if var t = self.tr { t.locked = false; self.tr = t }
        }
        at(tEnd) { [weak self] in self?.finishTail() }
        startTimer()
    }

    /** keeps B on A's beat grid while both are audible: a tiny tempo nudge (≤ 3 %, key kept), like a DJ on the jog wheel */
    private func beatLock() {
        guard let t = tr, t.locked, t.plan.matched else { return }
        let A = decks[t.from], B = decks[t.to]
        guard A.player.isPlaying, B.player.isPlaying else { return }
        let pa = A.position, pb = B.position
        guard pb > t.plan.startB + 0.05 else { return }
        // beats since the mix point on both decks; they should be equal
        let ba = (pa - t.plan.startA) / t.plan.beatA
        let bb = (pb - t.plan.startB) / t.plan.beatB
        if ba < 0 { return }
        let errSec = (bb - ba) * t.plan.beatOut   // > 0: B is ahead
        let corr = abs(errSec) < 0.004 ? 0 : max(-0.03, min(0.03, -errSec * 0.8))
        B.set(.rate, t.plan.ratio * (1 + corr))
    }

    /** the incoming song becomes the current one (UI, lock screen, history follow) */
    private func commit() {
        guard var t = tr, !t.committed else { return }
        t.committed = true
        tr = t
        cur = t.to
        store?.transitionCommitted(to: t.plan.next)
    }

    private func finishTail() {
        guard let t = tr else { return }
        if !t.committed { commit() }
        tr = nil
        plan = nil
        failedFor = ""
        let A = decks[t.from], B = decks[t.to]
        A.set(.gain, 0)
        stopDeck(A)
        A.file = nil
        A.trackId = ""
        // A is silent now (its fader sits after the reverb); reset it for its next song
        A.resetFx()
        A.set(.gain, 0)
        A.tp.bypass = true
        // a loudness trim glides back to unity slowly; like a DJ letting the pitch fader drift back,
        // the new song returns to its own tempo
        post(B, t.plan.trim < 0.999 ? 6 : 0.3, [.gain: 1])
        post(B, 0.3, [.cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0])
        post(B, 2.5, [.rev: 0])
        post(B, abs(t.plan.ratio - 1) > 0.001 ? 10 : 1.5, [.rate: 1])
    }

    /** stop a running transition right now (skip, seek, pause) */
    private func abortTransition(keepNew: Bool) {
        guard let t = tr else { return }
        tr = nil
        plan = nil
        trGen += 1
        actions.removeAll()
        ramps.removeAll()
        let A = decks[t.from], B = decks[t.to]
        if t.committed || keepNew {
            if !t.committed { cur = t.to; store?.transitionCommitted(to: t.plan.next) }
            stopDeck(A); A.file = nil; A.trackId = ""; A.resetFx()
            post(B, 0.25, [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0])
            post(B, 1.2, [.rate: 1])
        } else {
            stopDeck(B); B.file = nil; B.trackId = ""; B.resetFx(); B.tp.bypass = true
            post(A, 0.2, [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .rate: 1])
        }
    }
}
