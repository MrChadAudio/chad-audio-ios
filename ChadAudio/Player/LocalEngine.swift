import Foundation
import AVFoundation
import AudioToolbox
import QuartzCore

// Pro: plays downloaded songs through the app's own audio engine, so the sound can be shaped:
//   • Slowed + Reverb / Nightcore (varispeed like a record + a real hall)
//   • 8D audio (60 % of the music circles around your head, in a big room) and a distortion switch
//   • Intelligent Mixing Engine: a gentle adaptive EQ per song (from the offline analysis)
//   • AI Transition 2.0: two decks like a DJ setup – port of the desktop's Transition 2.0. It picks a
//     strategy (blend / bridge / build / atmos) from tempo, key and loudness, meets both songs halfway in
//     tempo, phrase-aligned bar counts, a live controller that swaps the bass on B's drop or A's breakdown,
//     vocals handed over between sung lines, beat lock while both play
//   • a live, self-normalising level meter with drop detection for the background
//
// Graph per deck: player → pmix (sample rate) → varispeed (mode × tempo bridge) → timePitch (tempo match)
//                 → EQ (5 mix bands + 7 smart bands) ─┬→ dry ─────────────────────┬→ fader ─→ bus (8D pan, meter)
//                                                     └→ send (HP/LP) → hall → wet ┘        → distortion ─┬→ hearing profile → main mixer
//                                                                                    riser → small room ─┘
//   AI Transition 3.0 (port of the desktop's mix3): EQ ─┬→ echo send → HP 320 → delay → echo out ─→ bus (after the fader:
//                                                      └→ reverb send → HP 260 → hall → reverb out ─→ bus  the tails ring on)
//                                                   riser3 (noise + saw sweep) → big hall → distortion out

/** live level of the music for the background, written on the audio thread.
    It normalises itself to the song (a loud master no longer sits at 100 %), so builds, kicks and
    drops stay visible. */
final class AudioMeter {
    static let shared = AudioMeter()
    private let lock = NSLock()
    private var _level: Float = 0
    private var _bass: Float = 0
    private var _kick: Float = 0
    private var _at: CFTimeInterval = 0
    private var _dropAt: CFTimeInterval = -100
    private var primed = false
    private var warm: Float = 0
    private var fastAll: Float = -60, slowAll: Float = -60, fastLo: Float = -60, slowLo: Float = -60

    private var isLive: Bool { CACurrentMediaTime() - _at < 0.5 }
    var level: Float { lock.withLock { isLive ? _level : 0 } }
    var bass: Float { lock.withLock { isLive ? _bass : 0 } }
    /** a kick / transient right now (0…1) */
    var kick: Float { lock.withLock { isLive ? _kick : 0 } }
    /** 1 right at a drop, fading to 0 over ~1.8 s */
    var drop: Float { lock.withLock { max(0, Float(1 - (CACurrentMediaTime() - _dropAt) / 1.8)) } }
    var live: Bool { lock.withLock { isLive } }

    fileprivate func push(allDb: Float, loDb: Float, dt: Float) {
        lock.withLock {
            let now = CACurrentMediaTime()
            if !primed || now - _at > 2 {
                primed = true
                fastAll = allDb; slowAll = allDb; fastLo = loDb; slowLo = loDb; warm = 0
            }
            func k(_ tau: Float) -> Float { 1 - exp(-dt / tau) }
            warm += dt
            let silent = allDb < -55
            let fl0 = fastLo
            fastAll += (allDb - fastAll) * k(0.3)
            fastLo += (loDb - fastLo) * k(0.3)
            if !silent {
                slowAll += (allDb - slowAll) * k(7)
                slowLo += (loDb - slowLo) * k(7)
            }
            // relative to the song's own recent loudness: the average sits at ~0.55, peaks reach 1
            let gate = max(0, min(1, (allDb + 58) / 12))
            let l = max(0, min(1, (allDb - (slowAll - 9)) / 15)) * gate
            let b = max(0, min(1, (loDb - (slowLo - 9)) / 14)) * gate
            let kk = max(0, min(1, (loDb - fl0 - 1.5) / 6)) * gate
            _level = l > _level ? _level + (l - _level) * 0.65 : _level + (l - _level) * 0.16
            _bass = b > _bass ? _bass + (b - _bass) * 0.75 : _bass + (b - _bass) * 0.2
            _kick = kk > _kick ? kk : _kick * 0.72
            // a drop: the bass and the whole mix jump clearly above the last seconds
            if warm > 3, now - _dropAt > 5, fastLo > slowLo + 5, fastAll > slowAll + 2.2, !silent {
                _dropAt = now
            }
            _at = now
        }
    }
}

enum FxKey: Hashable { case gain, cut, lo, mid, hi, vox, rev, rate, bridge, nudge, smart, game, echoSend, echoOut, trev, trevOut }

final class Deck {
    let n: Int
    let player = AVAudioPlayerNode()
    /** the drop builds of AI Enhance Max (DropFx.swift), mixed to the song before everything else */
    let fxPlayer = AVAudioPlayerNode()
    let pmix = AVAudioMixerNode()
    let vari = AVAudioUnitVarispeed()
    let tp = AVAudioUnitTimePitch()
    let eq = AVAudioUnitEQ(numberOfBands: 5 + SMART_BANDS.count)
    /** AI Enhance (see Enhance.swift), right after the EQ like the desktop's chain after its mixing engine */
    let enh: AVAudioUnitEffect = {
        EnhUnit.register()
        return AVAudioUnitEffect(audioComponentDescription: EnhUnit.desc)
    }()
    var enhDSP: EnhDSP? { (enh.auAudioUnit as? EnhUnit)?.dsp }
    /** the dry song; dry and hall are mixed equal-power like the reference reverb (see applyWet) */
    let dry = AVAudioMixerNode()
    /** before the hall: transparent (the measured hall has its own sound, no filters on the desktop either) */
    let send = AVAudioUnitEQ(numberOfBands: 2)
    /** the measured reference hall, true stereo convolution (ConvReverb.swift) – the desktop's reverb 1:1 */
    let rev: AVAudioUnitEffect = {
        RvUnit.register()
        return AVAudioUnitEffect(audioComponentDescription: RvUnit.desc)
    }()
    var rvDSP: RvDSP? { (rev.auAudioUnit as? RvUnit)?.dsp }
    let wet = AVAudioMixerNode()
    let fader = AVAudioMixerNode()
    /** AI Transition 3.0: a beat-synced echo and a big reverb. Both are fed before the fader and come back after
        it, so they ring on while the deck itself is already silent (the cut's tail, the echo out). */
    let ecIn = AVAudioMixerNode()
    let ecHP = AVAudioUnitEQ(numberOfBands: 1)
    let ecDl = AVAudioUnitDelay()
    let ecOut = AVAudioMixerNode()
    let rvIn = AVAudioMixerNode()
    let rvHP = AVAudioUnitEQ(numberOfBands: 1)
    let rvHall = AVAudioUnitReverb()
    let rvOut = AVAudioMixerNode()
    /** last time the echo / reverb was fed (they sleep a while after it) */
    private var ecAt: Double = -100
    private var rvAt: Double = -100

    var file: AVAudioFile?
    var fileFormat: AVAudioFormat?
    var trackId = ""
    var segStart: Double = 0
    var gen = 0
    var scheduled = false
    // a seek sets this: until the first render after it, `position` must not report the spot before the jump
    var pausedPos: Double = 0 { didSet { lastPos = pausedPos } }
    private var lastPos: Double = 0
    var values: [FxKey: Double] = [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .rate: 1, .bridge: 1, .nudge: 1, .smart: 0, .game: 1,
                                   .echoSend: 0, .echoOut: 0, .trev: 0, .trevOut: 1]
    /** playback mode (same on both decks): varispeed rate and reverb amount */
    var modeRate: Double = 1
    var modeWet: Double = 0
    /** least reverb (8D adds a little room – Slowed + Reverb above it adds nothing) */
    var floorWet: Double = 0
    /** Intelligent Mixing Engine: EQ gains of this song (dB) and its makeup */
    var smartGains: [Double] = Array(repeating: 0, count: SMART_BANDS.count)
    var smartMakeup: Double = 1
    var smartFor = ""

    init(_ n: Int) {
        self.n = n
        let b = eq.bands
        b[0].filterType = .highPass; b[0].frequency = 20; b[0].bypass = true
        b[1].filterType = .lowShelf; b[1].frequency = 110; b[1].gain = 0; b[1].bypass = false
        b[2].filterType = .parametric; b[2].frequency = 900; b[2].bandwidth = 1.6; b[2].gain = 0; b[2].bypass = false
        b[3].filterType = .highShelf; b[3].frequency = 6500; b[3].gain = 0; b[3].bypass = false
        // the sung range – stands in for the desktop's vocal stem
        b[4].filterType = .parametric; b[4].frequency = 2400; b[4].bandwidth = 1.3; b[4].gain = 0; b[4].bypass = false
        for (i, s) in SMART_BANDS.enumerated() {
            let x = b[5 + i]
            x.filterType = s.type
            x.frequency = s.f
            x.bandwidth = s.bw
            x.gain = 0
            x.bypass = false
        }
        eq.globalGain = 0
        let s = send.bands
        s[0].filterType = .highPass; s[0].frequency = 240; s[0].bypass = true
        s[1].filterType = .lowPass; s[1].frequency = 8500; s[1].bypass = true
        send.bypass = true
        wet.outputVolume = 0
        dry.outputVolume = 1
        vari.rate = 1
        tp.rate = 1
        tp.pitch = 0
        tp.bypass = true
        fader.outputVolume = 1
        // 3.0 echo: no bass in the repeats, darker with every one (like the desktop's feedback filter)
        ecHP.bands[0].filterType = .highPass; ecHP.bands[0].frequency = 320; ecHP.bands[0].bypass = false
        ecDl.wetDryMix = 100
        ecDl.feedback = 0
        ecDl.lowPassCutoff = 4200
        ecDl.delayTime = 0.5
        ecDl.bypass = true
        ecIn.outputVolume = 0
        ecOut.outputVolume = 0
        // 3.0 reverb: a large hall (≈ 3 s), no low end
        rvHP.bands[0].filterType = .highPass; rvHP.bands[0].frequency = 260; rvHP.bands[0].bypass = false
        rvHall.loadFactoryPreset(.largeHall2)
        rvHall.wetDryMix = 100
        rvHall.bypass = true
        rvIn.outputVolume = 0
        rvOut.outputVolume = 1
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

    /** the same clock unclamped (negative while a cue's silent lead-in plays); nil while nothing renders */
    var rawPosition: Double? {
        guard player.isPlaying, let nt = player.lastRenderTime, nt.isSampleTimeValid,
              let pt = player.playerTime(forNodeTime: nt), pt.sampleRate > 0 else { return nil }
        return segStart + Double(pt.sampleTime) / pt.sampleRate
    }

    func v(_ k: FxKey) -> Double { values[k] ?? 0 }

    /** total speed of this deck (song seconds per output second) */
    var speed: Double { modeRate * v(.bridge) * v(.nudge) * v(.game) * v(.rate) }

    /** cut: 0 = off, 1 = bass gone (≈ 250 Hz high-pass), 1.5 = thin (≈ 1.5 kHz) */
    static func cutHz(_ c: Double) -> Float {
        if c <= 0.01 { return 20 }
        return Float(c <= 1 ? 20 * pow(12.5, c) : 250 * pow(6, (c - 1) * 2))
    }

    func set(_ k: FxKey, _ x: Double) {
        values[k] = x
        switch k {
        case .gain: fader.outputVolume = Float(max(0, min(1.2, x)))
        case .cut:
            eq.bands[0].bypass = x <= 0.01
            eq.bands[0].frequency = Deck.cutHz(x)
        case .lo: eq.bands[1].gain = Float(max(-40, x))
        case .mid: eq.bands[2].gain = Float(x)
        case .hi: eq.bands[3].gain = Float(x)
        case .vox: eq.bands[4].gain = Float(x)
        case .rev: applyWet()
        case .rate: tp.rate = Float(max(0.5, min(2, x)))
        case .bridge, .nudge, .game: applyVari()
        case .smart: applySmart()
        case .echoSend:
            ecIn.outputVolume = Float(max(0, min(1, x)))
            if x > 0.001 { wake(ecDl); ecAt = CACurrentMediaTime() }
        case .echoOut:
            ecOut.outputVolume = Float(max(0, min(1.5, x)))
            if x > 0.001 { wake(ecDl); ecAt = CACurrentMediaTime() }
        case .trev:
            // equal-power send like the desktop (sin of the amount)
            rvIn.outputVolume = Float(sin(max(0, min(1, x)) * .pi / 2))
            if x > 0.001 { wake(rvHall); rvAt = CACurrentMediaTime() }
        case .trevOut: rvOut.outputVolume = Float(max(0, min(1, x)))
        }
    }

    /** an effect that slept is cleared before it runs again (no old tail from its buffer) */
    private func wake(_ u: AVAudioUnitEffect) {
        if u.bypass { u.reset(); u.bypass = false }
    }

    /** the 3.0 echo / reverb stop working a while after their last input (battery) */
    func sleepFx() {
        let now = CACurrentMediaTime()
        if !ecDl.bypass && v(.echoSend) < 0.001 && now - ecAt > 12 { ecDl.bypass = true }
        if !rvHall.bypass && v(.trev) < 0.001 && now - rvAt > 8 { rvHall.bypass = true }
    }

    /** hall amount 0…1 = the reference reverb's mix knob: equal-power, dry cos, hall sin (40 % → 0.809 / 0.588) */
    func applyWet() {
        let w = max(0, min(1, max(modeWet, floorWet) + v(.rev)))
        let a = w * Double.pi / 2
        wet.outputVolume = Float(sin(a))
        dry.outputVolume = Float(cos(a))
        // nothing to hear → the hall doesn't need to run (it starts clean the next time)
        rvDSP?.on.pointee = w > 0.001 ? 1 : 0
    }

    func applyVari() {
        vari.rate = Float(max(0.04, min(4, modeRate * v(.bridge) * v(.nudge) * v(.game))))
        // the varispeed moves the pitch: Enhance's focus filters move with it (desktop: preservesPitch off)
        enhDSP?.fr.pointee = Double(vari.rate)
    }

    func applySmart() {
        let a = max(0, min(1, v(.smart)))
        for i in 0..<SMART_BANDS.count { eq.bands[5 + i].gain = Float(smartGains[i] * a) }
        eq.globalGain = Float(min(1, 20 * log10(max(0.5, smartMakeup))) * a)
    }

    func applyMode() {
        applyVari()
        applyWet()
    }

    func resetFx() {
        for (k, x) in [(FxKey.gain, 1.0), (.cut, 0), (.lo, 0), (.mid, 0), (.hi, 0), (.vox, 0), (.rev, 0), (.rate, 1), (.bridge, 1), (.nudge, 1), (.game, 1),
                       (.echoSend, 0), (.echoOut, 0), (.trev, 0)] { set(k, x) }
        ecDl.feedback = 0
    }

    func resetSmart() {
        smartFor = ""
        set(.smart, 0)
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
    /** the distortion switch ("TikTok" sound, see TikDistortion.swift); it crossfades itself on the audio thread */
    private let dist: AVAudioUnitEffect = {
        TikDistUnit.register()
        return AVAudioUnitEffect(audioComponentDescription: TikDistUnit.desc)
    }()
    private let distOut = AVAudioMixerNode()
    /** the very last step: the hearing profile (its own curve per ear) and a peak guard, see HearingDSP.swift */
    private let hear: AVAudioUnitEffect = {
        HearUnit.register()
        return AVAudioUnitEffect(audioComponentDescription: HearUnit.desc)
    }()
    private var hearOn = false
    private let riser: Riser
    private let riser3: Riser3
    private(set) var decks = [Deck(0), Deck(1)]
    private(set) var cur = 0
    private(set) var playing = false
    private let stdFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    private var ramps: [Ramp] = []
    private var actions: [(at: Double, gen: Int, fn: () -> Void)] = []
    private var timer: DispatchSourceTimer?
    private var lastReport: Double = 0
    private var lastCtl: Double = 0
    private var eightD = false
    private var eightDPhase: Double = 0
    private var lastTick: Double = 0
    private var observers: [NSObjectProtocol] = []
    private lazy var enhBrain: EnhanceBrain = {
        let b = EnhanceBrain(decks.compactMap { $0.enhDSP })
        b.onReport = { [weak self] n, r in
            Task { @MainActor in
                guard let self, n == self.cur else { return }
                let lock: Int? = r.ready ? r.lock : nil
                if self.store?.enhLock != lock { self.store?.enhLock = lock }
                if EnhanceLive.shared.report != r { EnhanceLive.shared.report = r }
            }
        }
        b.onSpec = { [weak self] n, pre, post in
            Task { @MainActor in
                guard let self, n == self.cur else { return }
                EnhanceLive.shared.spec = (pre, post)
            }
        }
        EnhanceLive.shared.attach { [weak b] on in b?.setLive(on) }
        return b
    }()
    /** the Mixing Engine and AI Enhance never work at once (like the desktop): Enhance wins */
    private var smartOn: Bool { (store?.settings.smartEq ?? true) && !(store?.settings.enhance ?? false) }

    /** AI Enhance on / off, Lite or Ultra, strength 0…1 */
    func setEnhance(on: Bool, ultra: Bool, max: Bool, strength: Double) {
        enhBrain.configure(on: on, ultra: ultra, max: max, strength: strength)
        dropsOn = on && ultra && max
        dropsHeavy = strength >= 0.75
        if !on { store?.enhLock = nil; EnhanceLive.shared.report = nil; EnhanceLive.shared.spec = nil }
        updateSmart()
    }

    var active: Deck { decks[cur] }
    var loadedId: String { active.file != nil ? active.trackId : "" }
    var position: Double { active.position }
    var duration: Double { active.duration }

    init() {
        riser = Riser(format: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!)
        riser3 = Riser3(format: AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!)
        engine.attach(bus)
        for d in decks {
            for node in [d.player, d.fxPlayer, d.pmix, d.vari, d.tp, d.eq, d.enh, d.dry, d.send, d.rev, d.wet, d.fader,
                         d.ecIn, d.ecHP, d.ecDl, d.ecOut, d.rvIn, d.rvHP, d.rvHall, d.rvOut] as [AVAudioNode] { engine.attach(node) }
            engine.connect(d.player, to: d.pmix, fromBus: 0, toBus: 0, format: stdFormat)
            engine.connect(d.fxPlayer, to: d.pmix, fromBus: 0, toBus: 1, format: stdFormat)
            engine.connect(d.pmix, to: d.vari, format: stdFormat)
            engine.connect(d.vari, to: d.tp, format: stdFormat)
            engine.connect(d.tp, to: d.eq, format: stdFormat)
            engine.connect(d.eq, to: d.enh, format: stdFormat)
            // (EQ →) Enhance splits: dry path + hall send, both meet again in the fader (the fader sits after the hall,
            // so muting a deck also mutes its tail)
            engine.connect(d.enh, to: [AVAudioConnectionPoint(node: d.dry, bus: 0), AVAudioConnectionPoint(node: d.send, bus: 0),
                                      AVAudioConnectionPoint(node: d.ecIn, bus: 0), AVAudioConnectionPoint(node: d.rvIn, bus: 0)],
                           fromBus: 0, format: stdFormat)
            engine.connect(d.dry, to: d.fader, fromBus: 0, toBus: 0, format: stdFormat)
            engine.connect(d.send, to: d.rev, format: stdFormat)
            engine.connect(d.rev, to: d.wet, format: stdFormat)
            engine.connect(d.wet, to: d.fader, fromBus: 0, toBus: 1, format: stdFormat)
            engine.connect(d.fader, to: bus, fromBus: 0, toBus: bus.nextAvailableInputBus, format: stdFormat)
            // 3.0 echo + reverb: their returns skip the fader
            engine.connect(d.ecIn, to: d.ecHP, format: stdFormat)
            engine.connect(d.ecHP, to: d.ecDl, format: stdFormat)
            engine.connect(d.ecDl, to: d.ecOut, format: stdFormat)
            engine.connect(d.ecOut, to: bus, fromBus: 0, toBus: bus.nextAvailableInputBus, format: stdFormat)
            engine.connect(d.rvIn, to: d.rvHP, format: stdFormat)
            engine.connect(d.rvHP, to: d.rvHall, format: stdFormat)
            engine.connect(d.rvHall, to: d.rvOut, format: stdFormat)
            engine.connect(d.rvOut, to: bus, fromBus: 0, toBus: bus.nextAvailableInputBus, format: stdFormat)
            d.fileFormat = stdFormat
        }
        // distortion on the whole mix (after the 8D pan, so it saturates what you hear)
        engine.attach(dist)
        engine.attach(distOut)
        engine.connect(bus, to: dist, format: stdFormat)
        engine.connect(dist, to: distOut, fromBus: 0, toBus: 0, format: stdFormat)
        for node in [hear, riser.node, riser.room] as [AVAudioNode] { engine.attach(node) }
        engine.connect(riser.node, to: riser.room, format: stdFormat)
        engine.connect(riser.room, to: distOut, fromBus: 0, toBus: distOut.nextAvailableInputBus, format: stdFormat)
        for node in [riser3.player, riser3.hall, riser3.out] as [AVAudioNode] { engine.attach(node) }
        engine.connect(riser3.player, to: riser3.hall, format: stdFormat)
        engine.connect(riser3.hall, to: riser3.out, format: stdFormat)
        engine.connect(riser3.out, to: distOut, fromBus: 0, toBus: distOut.nextAvailableInputBus, format: stdFormat)
        engine.connect(distOut, to: hear, format: stdFormat)
        engine.connect(hear, to: engine.mainMixerNode, format: stdFormat)
        bus.installTap(onBus: 0, bufferSize: 1024, format: nil) { buf, _ in
            guard let data = buf.floatChannelData else { return }
            let n = Int(buf.frameLength)
            if n == 0 { return }
            let stereo = buf.format.channelCount > 1
            let sr = Float(buf.format.sampleRate > 0 ? buf.format.sampleRate : 44100)
            var sum: Float = 0, low: Float = 0, lp: Float = 0
            let a: Float = 1 - exp(-2 * Float.pi * 140 / sr)
            for i in 0..<n {
                let s = stereo ? (data[0][i] + data[1][i]) * 0.5 : data[0][i]
                sum += s * s
                lp += (s - lp) * a
                low += lp * lp
            }
            let rms = sqrt(sum / Float(n)), lrms = sqrt(low / Float(n))
            AudioMeter.shared.push(allDb: 20 * log10(rms + 1e-7), loDb: 20 * log10(lrms * 1.6 + 1e-7), dt: Float(n) / sr)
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
            // other headphones: their own hearing profile, or none
            Task { @MainActor in self?.store?.applyHearing() }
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
        d.resetSmart()
        d.tp.bypass = true
        syncMode(d)
        plan = nil
        failedFor = ""
        if fadeIn > 0 { d.set(.gain, 0) }
        schedule(d, from: at)
        d.pausedPos = max(0, min(d.duration, at))
        SongAnalyzer.shared.analyze(t.id, file: url)
        if store?.settings.aiTransition == true && (store?.settings.transitionVersion ?? 4) >= 3 { Mix3Maps.shared.measure(t.id, file: url) { _ in } }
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
        if let c = trCommitted { abortTransition(keepNew: c) }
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
        if let c = trCommitted { abortTransition(keepNew: c) }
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
        for d in decks { stopDeck(d); d.file = nil; d.trackId = ""; d.resetSmart() }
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

    /** 8D: 60 % of the signal circles and it gets a big room (30 % hall) – only when the mode's hall is lower */
    func set8D(_ on: Bool) {
        eightD = on
        for d in decks {
            d.floorWet = on ? 0.3 : 0
            d.applyWet()
        }
        if on { startTimer() }
    }

    /** distortion: on / off (one fixed strength, the "TikTok" sound); the unit fades itself in and out */
    func setDistortion(_ on: Bool) {
        (dist.auAudioUnit as? TikDistUnit)?.dsp.target.pointee = on ? 1 : 0
    }

    /** hearing profile: band gains per ear (nil = off); they glide, so it can be switched while music plays */
    func setHearing(_ c: HearingProfile.Curve?) {
        guard let d = (hear.auAudioUnit as? HearUnit)?.dsp else { return }
        let n = HearBands.count
        for i in 0..<n {
            d.want[i] = Float(c?.l[i] ?? 0)
            d.want[n + i] = Float(c?.r[i] ?? 0)
        }
        d.want[2 * n] = Float(c?.pre ?? 0)
        hearOn = c != nil
        guardPeaks()
    }

    private func guardPeaks() {
        (hear.auAudioUnit as? HearUnit)?.dsp.guardOn.pointee = hearOn || riser.busy || tr3 != nil || dropNow != nil ? 1 : 0
    }

    // MARK: lyrics game

    /** long flow state: the song's tempo x mul (0.9 ... 1), gliding over `sec` */
    func gameTempo(_ mul: Double, sec: Double) {
        guard tr == nil, tr3 == nil, active.file != nil else { return }
        ramp(active, .game, to: mul, sec: sec)
    }

    /** missed word: tempo and pitch sink to a standstill over `sec` (a tape stop), then the song pauses */
    func tapeStop(_ sec: Double) {
        if let c = trCommitted { abortTransition(keepNew: c) }
        let d = active
        guard d.file != nil else { return }
        ramp(d, .game, to: 0.05, sec: sec)
        ramp(d, .rev, to: 0, sec: min(0.25, sec))
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((sec + 0.03) * 1_000_000_000))
            guard let self, self.active === d, d.v(.game) < 0.5 else { return }
            self.store?.pauseIt()
        }
    }

    /** tempo, pitch, volume and tone back to normal (before seeking / playing again) */
    func tapeRelease() {
        ramps.removeAll { $0.key == .game || $0.key == .gain || $0.key == .hi || $0.key == .rev }
        for d in decks where d.file != nil {
            d.set(.game, 1)
            if tr == nil && tr3 == nil { d.set(.gain, d === active ? 1 : 0); d.set(.hi, 0); d.set(.rev, 0) }
        }
    }

    /** clean streak / flow state: extra reverb held on top of the mode's (wet 0 ... 0.4) */
    func gameReverb(_ wet: Double, sec: Double) {
        guard tr == nil, tr3 == nil, active.file != nil else { return }
        ramp(active, .rev, to: max(0, min(0.4, wet)), sec: sec)
    }

    /** run won: the song sinks away - the highs close and the volume fades over `sec`, then it pauses */
    func winFade(_ sec: Double) {
        guard tr == nil, tr3 == nil, active.file != nil else { return }
        let d = active
        ramp(d, .hi, to: -24, sec: sec)
        ramp(d, .gain, to: 0, sec: sec * 1.05)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((sec * 1.05 + 0.06) * 1_000_000_000))
            guard let self, self.active === d, d.v(.gain) < 0.05 else { return }
            self.store?.pauseIt()
            try? await Task.sleep(nanoseconds: 150_000_000)
            self.tapeRelease()
        }
    }

    private func syncMode(_ d: Deck) {
        let o = decks[1 - d.n]
        d.modeRate = o.modeRate; d.modeWet = o.modeWet; d.floorWet = o.floorWet
        d.applyMode()
    }

    /** Intelligent Mixing Engine: glide each song's adaptive EQ in once its analysis is there */
    private func updateSmart() {
        for d in decks { enhBrain.track(d.n, id: d.trackId, bpmConf: SongAnalyzer.shared.cached(d.trackId)?.hasBeat == true ? 1 : 0) }
        let on = smartOn
        for d in decks where d.file != nil {
            if on {
                guard d.smartFor != d.trackId, let a = SongAnalyzer.shared.cached(d.trackId), let g = a.eq, g.count == SMART_BANDS.count else { continue }
                d.smartGains = g
                d.smartMakeup = a.eqMakeup ?? 1
                d.smartFor = d.trackId
                d.applySmart()
                ramp(d, .smart, to: 1, sec: 3)
            } else if !d.smartFor.isEmpty {
                d.smartFor = ""
                ramp(d, .smart, to: 0, sec: 1.5)
            }
        }
    }

    /** after ramps were cleared: put the smart EQ where it belongs */
    private func settleSmart() {
        let on = smartOn
        for d in decks { d.set(.smart, on && !d.smartFor.isEmpty ? 1 : 0) }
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
            engine.disconnectNodeOutput(d.fxPlayer)
            engine.connect(d.player, to: d.pmix, fromBus: 0, toBus: 0, format: f.processingFormat)
            engine.connect(d.fxPlayer, to: d.pmix, fromBus: 0, toBus: 1, format: f.processingFormat)
            d.fileFormat = f.processingFormat
        }
        d.file = f
    }

    /** `pad`: seconds of silence (in song time) played right before the song – the cue's lead-in, so the next
        song can be started now and still reach its first beat exactly when the playing one reaches the mix point */
    private func schedule(_ d: Deck, from sec: Double, pad: Double = 0) {
        guard let f = d.file else { return }
        let fmt = f.processingFormat
        let sr = fmt.sampleRate
        let start = AVAudioFramePosition(max(0, min(sec, d.duration - 0.05)) * sr)
        let count = AVAudioFrameCount(max(1, f.length - start))
        var padSec = 0.0
        let padFrames = AVAudioFrameCount(max(0, min(pad, 30)) * sr)
        if padFrames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: padFrames), let ch = buf.floatChannelData {
            buf.frameLength = padFrames
            for c in 0..<Int(fmt.channelCount) { ch[c].update(repeating: 0, count: Int(padFrames)) }
            d.player.scheduleBuffer(buf, completionHandler: nil)
            padSec = Double(padFrames) / sr
        }
        d.segStart = Double(start) / sr - padSec
        d.gen += 1
        d.scheduled = true
        let g = d.gen, n = d.n
        d.player.scheduleSegment(f, startingFrame: start, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.segmentEnded(deck: n, gen: g) }
        }
    }

    private func stopDeck(_ d: Deck, keepPos: Bool = true) {
        if dropNow?.deck == d.n { endDrop() }
        if keepPos { d.pausedPos = d.position }
        d.gen += 1 // stop() fires the completion handler – that call is ignored
        d.scheduled = false
        d.player.stop()
    }

    private func segmentEnded(deck n: Int, gen: Int) {
        let d = decks[n]
        guard d.gen == gen else { return }
        d.scheduled = false
        if let t = tr3, n == t.from {
            // the old song ran out under the tail: the new one is on already, it takes over now
            if !t.committed { commit3() }
            return
        }
        if let t = tr, n == t.from {
            // the old song ran out during the mix: the new one takes over right now – never a gap
            outgoingRanOut()
            return
        }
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
        if let c = trCommitted { abortTransition(keepNew: c) }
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
        if let c = trCommitted { abortTransition(keepNew: c) }
        active.pausedPos = active.position
        active.player.pause()
        setPlaying(false)
    }

    // MARK: drops (AI Enhance Max)

    /** Max is on: soft rising noise and a light hit at the drops of the song, see DropFx.swift */
    private var dropsOn = false
    private var dropsHeavy = false
    private var dropFx: DropFx?
    private var dropAsked = ""
    private var dropNow: (deck: Int, b: DropFx.Build)?

    private func dropTick() {
        let d = active
        let enhanced: Bool = d.enhDSP.map { $0.on.pointee > 0.5 && $0.byp.pointee < 0.5 } ?? false
        guard dropsOn, playing, tr == nil, tr3 == nil, let f = d.file, d.player.isPlaying, enhanced else {
            if dropNow != nil { endDrop() }
            return
        }
        let key = "\(d.trackId)|\(dropsHeavy)"
        if dropAsked != key {
            dropAsked = key
            if dropNow != nil { endDrop() }
            dropFx = nil
            DropFx.make(d.trackId, file: f.url, heavy: dropsHeavy) { [weak self] fx in
                MainActor.assumeIsolated {
                    guard let self, self.dropAsked == "\(fx.id)|\(fx.heavy)" else { return }
                    self.dropFx = fx
                }
            }
        }
        if let now = dropNow {
            let pos = d.position
            guard now.deck == d.n, pos < now.b.end, pos > now.b.start - 2 else { endDrop(); return }
            // the lowest lows step back while it builds (high-pass up to 80 Hz, the voice stays) and are back a moment before the drop
            let p: Double = (pos - now.b.start) / (now.b.drop - now.b.start)
            let cut: Double = p > 0 && pos < now.b.drop - 0.035 ? 0.55 * pow(min(1, p), 1.3) : 0
            if abs(d.v(.cut) - cut) > 1e-4 { d.set(.cut, cut) }
            return
        }
        guard let fx = dropFx, fx.id == d.trackId else { return }
        let pos = d.position
        guard let b = fx.builds.first(where: { $0.start - pos > 0.12 && $0.start - pos < 1.2 }) else { return }
        guard d.fxPlayer.isPlaying else { d.fxPlayer.play(); return } // its clock starts with the next render
        // both players' clocks out of the same render: read the first one twice, nothing may have run in between
        guard let a0 = d.player.lastRenderTime, let c = d.fxPlayer.lastRenderTime, let a1 = d.player.lastRenderTime,
              a0.isSampleTimeValid, c.isSampleTimeValid, a0.sampleTime == a1.sampleTime,
              !(a0.isHostTimeValid && c.isHostTimeValid) || a0.hostTime == c.hostTime,
              let song = d.player.playerTime(forNodeTime: a0), let fxT = d.fxPlayer.playerTime(forNodeTime: c), song.sampleRate > 0 else { return }
        let sr = b.sound.format.sampleRate
        let wait: Double = b.start - (d.segStart + Double(song.sampleTime) / song.sampleRate)
        guard wait > 0.05, abs(sr - fxT.sampleRate) < 1 else { return }
        d.fxPlayer.scheduleBuffer(b.sound, at: AVAudioTime(sampleTime: fxT.sampleTime + AVAudioFramePosition((wait * sr).rounded()), atRate: sr), options: [], completionHandler: nil)
        dropNow = (d.n, b)
        guardPeaks()
    }

    /** the build is over, or something came in between (seek, pause, transition, Max switched off) */
    private func endDrop() {
        guard let now = dropNow else { return }
        dropNow = nil
        let d = decks[now.deck]
        d.fxPlayer.stop()
        d.set(.cut, 0)
        guardPeaks()
    }

    // MARK: ticker (50×/s: glides, transition timeline, beat lock, 8D; 10×/s: mix controller; 4×/s: position)

    /** 3.0 runs its score on a finer clock (4 ms) – the cut on the one must not wait for a 20 ms tick */
    private var timerFast = false
    private func setTimerFast(_ f: Bool) {
        guard timerFast != f else { return }
        timerFast = f
        timer?.cancel(); timer = nil
        startTimer()
    }

    private func startTimer() {
        if timer != nil { return }
        lastTick = 0
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(timerFast ? 4 : 20), leeway: .milliseconds(timerFast ? 1 : 4))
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
        beatLock3()
        dropTick()
        if riser.busy {
            if !playing || !(store?.settings.riser ?? true) { riser.cancel() }
            riser.tick(now, dt)
            guardPeaks()
        }
        if tr != nil && now - lastCtl >= 0.1 {
            lastCtl = now
            mixControl()
        }
        // 8D: 60 % of the music circles slowly around the head (one turn ≈ 8 s), a little softer behind you
        if eightD && playing {
            eightDPhase += dt * 2 * .pi / 8
            bus.pan = Float(sin(eightDPhase) * 0.6)
            bus.outputVolume = Float(0.96 + 0.04 * cos(eightDPhase))
        } else if bus.pan != 0 || bus.outputVolume != 1 {
            // glide back to the centre instead of jumping
            bus.pan = abs(bus.pan) < 0.02 ? 0 : bus.pan * 0.85
            bus.outputVolume = bus.outputVolume > 0.995 ? 1 : bus.outputVolume + (1 - bus.outputVolume) * 0.2
        }
        if now - lastReport >= 0.25 {
            lastReport = now
            if active.file != nil { store?.localTime(active.position, active.duration) }
            updateSmart()
            checkTransition()
            for d in decks { d.sleepFx() }
            // safety net: a 3.0 transition never outlives its score
            if let t = tr3, now - t.t0 > t.p.endT + 3 { finish3() }
        }
        if !playing && ramps.isEmpty && tr == nil && tr3 == nil && actions.isEmpty && bus.pan == 0 && bus.outputVolume == 1 && !riser.busy {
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

    // MARK: AI Transition 2.0

    private static let KILL = -26.0
    private static let MIX_END = 2.5

    enum Strategy: String { case blend, bridge, build, atmos }

    private struct Plan {
        let next: Track
        let strategy: Strategy
        let ratio: Double     // B's speed relative to A (tempo match)
        let matched: Bool
        let useTP: Bool       // > 8 % apart: B is time-stretched (key kept); otherwise both meet halfway
        let bridgeA: Double
        let bridgeB: Double
        let N: Int            // bars of the mix (0 for atmos)
        let len: Double       // atmos length (output s)
        let startA: Double    // A's song time where the mix starts (a phrase downbeat when matched)
        let startB: Double    // B's song time it starts from (its first downbeat)
        let barOut: Double
        let beatOut: Double
        let trim: Double
        let beatA: Double     // beat length in A's song seconds
        let anA: SongAnalysis
        let anB: SongAnalysis
    }
    private struct Tr {
        let from: Int
        let to: Int
        let plan: Plan
        let t0: Double        // host seconds when the mix starts
        var committed = false
        var locked = true     // beat lock active
        var swapPending = false
        var swapped = false
        var swapAt: Double = 0
        var aVoxOut = false
        var bVoxAt: Double? = nil
        var bVoxIn = false
        var outStarted = false
        var endAt: Double? = nil
    }
    private var plan: Plan?
    private var planFor = ""
    private var tr: Tr?
    private var trGen = 0
    private var extendedFor = ""
    private var failedFor = ""

    var inTransition: Bool { tr != nil || tr3 != nil }
    /** a transition (2.0 or 3.0) is running: has the new song taken over? */
    private var trCommitted: Bool? { tr?.committed ?? tr3?.committed }

    private func checkTransition() {
        guard let s = store, playing, tr == nil, tr3 == nil, active.file != nil, !s.gameHold else { return }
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
        // 3.0 / 4.0: song maps → plan; it falls back to 2.0 when a map can't be measured (in time) or no plan fits
        if s.settings.transitionVersion >= 3, check3(A, next: nx, urlB: urlB, pos: pos, dur: dur) { return }
        var anA = SongAnalyzer.shared.cached(A.trackId)
        var anB = SongAnalyzer.shared.cached(nx.id)
        if anA == nil, let u = Downloads.shared.localURL(A.trackId) { SongAnalyzer.shared.analyze(A.trackId, file: u) }
        if anB == nil { SongAnalyzer.shared.analyze(nx.id, file: urlB) }
        if anA == nil || anB == nil {
            // an analysis isn't there in time (or failed): the songs still flow into each other, as a plain blend
            guard remOut < 26 else { return }
            let lvl = anA?.lvlAvg ?? anB?.lvlAvg ?? -14
            if anA == nil { anA = SongAnalysis.plain(dur: dur, lvl: lvl) }
            if anB == nil, let f = try? AVAudioFile(forReading: urlB), f.length > 0 {
                anB = SongAnalysis.plain(dur: Double(f.length) / f.processingFormat.sampleRate, lvl: lvl)
            }
        }
        guard let a = anA, let b = anB else { return }
        if plan == nil || planFor != A.trackId + ">" + nx.id {
            planFor = A.trackId + ">" + nx.id
            plan = makePlan(a, b, next: nx, pos: pos, speed: A.speed, fileDur: dur)
            if plan == nil { failedFor = A.trackId; return }
        }
        guard let p = plan else { return }
        let toStart = (p.startA - pos) / A.speed
        if toStart < 0.2 {
            // the planned spot is gone (seek, late download, the engine was busy): plan again from here –
            // a shorter mix soon; only when there is no room left at all the song simply ends
            plan = nil; planFor = ""
            return
        }
        // load B and arm it ~2.5 s ahead (sample-accurate start on A's downbeat)
        if toStart <= 2.5 { arm(p, urlB: urlB) }
    }

    private func makePlan(_ a: SongAnalysis, _ b: SongAnalysis, next: Track, pos: Double, speed: Double, fileDur: Double) -> Plan? {
        let MIX_END = LocalEngine.MIX_END
        // tempo: B is matched to A when the tempi are within 10 % (half / double time allowed)
        var ratio = 1.0, matched = false
        if a.hasBeat && b.hasBeat {
            let cands = [a.bpm / b.bpm, a.bpm * 2 / b.bpm, a.bpm / (b.bpm * 2)]
            let r = cands.min { abs($0 - 1) < abs($1 - 1) }!
            if abs(r - 1) <= 0.1 { ratio = r; matched = true }
        }
        let beatOut = a.hasBeat ? a.beatSec / speed : 0
        let barOut = beatOut * 4
        let hasBars = matched && barOut > 0.8 && barOut < 4
        if !hasBars { matched = false; ratio = 1 }
        // strategy (desktop Transition 2.0)
        var clash = false
        if let ka = a.songKey, let kb = b.songKey { clash = MusicKey.fit(ka, kb) == .clash }
        var strategy: Strategy
        if !hasBars { strategy = .atmos }
        else if clash { strategy = .bridge }
        else if ratio < 1 / 1.025 || b.lvlAvg > a.lvlAvg + 1.5 { strategy = .build }
        else { strategy = .blend }
        // tempo bridge: both songs meet halfway (a touch of pitch, like a DJ's pitch faders)
        var useTP = false, bridgeA = 1.0, bridgeB = 1.0
        if matched && abs(ratio - 1) > 0.008 {
            if (strategy == .blend || strategy == .build) && abs(ratio - 1) <= 0.08 {
                bridgeA = pow(ratio, -0.5)
                bridgeB = pow(ratio, 0.5)
            } else {
                useTP = true
            }
        }
        let rateAmax = max(1, bridgeA)
        // never plan past the real end of the file (a cached analysis could belong to an older download)
        let end = min(a.lastSound, a.dur, fileDur > 0 ? fileDur : a.dur)
        let barSong = a.beatSec * 4
        // phrase-aligned start: a 4-bar line of A's grid
        func phraseBefore(_ t: Double) -> Double {
            guard hasBars else { return t }
            let k = floor((t - a.bar0) / (barSong * 4))
            return max(a.bar0, a.bar0 + k * barSong * 4)
        }

        var N = 0, len = 0.0, startA: Double
        if strategy == .atmos {
            len = 14.3
            let latest = end - (MIX_END + len) * speed
            startA = latest
            if a.outroAt < latest - 1, a.outroAt > a.dur * 0.72 { startA = a.outroAt }
            if startA < a.dur * 0.7 { startA = max(latest, a.dur * 0.7) }
            if startA < pos + 1.2 * speed { startA = pos + 1.2 * speed }
            let room = (end - startA) / speed - MIX_END
            if room < 2.5 { return nil }
            len = min(14.3, room)
        } else {
            let sizes = strategy == .blend ? [16, 12, 8, 6, 4] : [8, 6, 4]
            let maxSec: Double = strategy == .blend ? 22 : strategy == .bridge ? 20 : 17
            let n0 = sizes.first { Double($0) * barOut <= maxSec } ?? 4
            // ~30 % longer, spacier mixes, kept on an even number of bars (8 → 10, 12 → 16, 16 → 20)
            N = max(n0 + 2, 2 * Int((Double(n0) * 0.65).rounded()))
            func need(_ n: Int) -> Double { (MIX_END + (Double(n) + 2.5) * barOut) * speed * rateAmax }
            var latest = phraseBefore(end - need(N))
            if latest < a.dur * 0.55 { latest = a.downbeat(atOrBefore: end - need(N)) }
            startA = latest
            // the outro (energy clearly below the average) is the natural place – if it comes earlier
            if a.outroAt < latest - 1, a.outroAt > a.dur * 0.72 {
                startA = min(latest, a.downbeat(atOrAfter: a.outroAt))
            }
            if startA < a.dur * 0.7 { startA = max(latest, a.downbeat(atOrAfter: a.dur * 0.7)) }
            if startA < pos + 1.2 * speed {
                // too late for the planned spot (seek near the end): a shorter mix soon, if there is still time
                startA = a.downbeat(atOrAfter: pos + 1.2 * speed)
                let avail = (end - startA) / (speed * rateAmax) - MIX_END - 2.5 * barOut
                if let n = (sizes + [2]).first(where: { Double($0) * barOut <= avail }) {
                    N = n
                } else {
                    // no room for bars – a short atmospheric blend
                    startA = pos + 1.2 * speed
                    let room = (end - startA) / speed - MIX_END
                    if room < 2.5 { return nil }
                    strategy = .atmos; len = min(14.3, room); N = 0
                    useTP = false; bridgeA = 1; bridgeB = 1; matched = false; ratio = 1
                }
            }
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
        return Plan(next: next, strategy: strategy, ratio: ratio, matched: matched, useTP: useTP, bridgeA: bridgeA, bridgeB: bridgeB,
                    N: N, len: len, startA: startA, startB: startB, barOut: barOut, beatOut: beatOut, trim: trim,
                    beatA: a.beatSec, anA: a, anB: b)
    }

    /** load the next song on the free deck and start it exactly when A reaches the planned point */
    private func arm(_ p: Plan, urlB: URL) {
        guard tr == nil else { return }
        let A = active, B = decks[1 - cur]
        guard let posA = A.rawPosition else { return }
        guard let f = try? AVAudioFile(forReading: urlB), f.length > 0 else { plan = nil; failedFor = A.trackId; return }
        stopDeck(B)
        attach(f, to: B)
        B.trackId = p.next.id
        syncMode(B)
        // the new song's adaptive EQ is already in place (it is silent now)
        B.resetSmart()
        if smartOn, let g = p.anB.eq, g.count == SMART_BANDS.count {
            B.smartGains = g; B.smartMakeup = p.anB.eqMakeup ?? 1; B.smartFor = B.trackId
            B.set(.smart, 1)
        }
        // cue: B comes in without bass, body and vocal, with a little room
        B.resetFx()
        B.tp.bypass = !p.useTP
        B.set(.gain, 0)
        B.set(.lo, LocalEngine.KILL); B.set(.mid, -14); B.set(.hi, -3); B.set(.vox, -18); B.set(.rev, 0.06)
        B.set(.rate, p.useTP ? p.ratio : 1)
        // with a tempo bridge B starts at A's tempo; both then glide to the middle
        B.set(.bridge, p.matched && !p.useTP ? p.ratio : 1)
        // B starts right now, silent, exactly so far ahead of its first beat as A is ahead of the mix point.
        // Both then run on the same audio clock, sample by sample – no start time on the device clock (that one
        // drifted for players behind the tempo units and after pauses / route changes: B came in late, after the crash).
        // A's position is from its last render; B's first sample is one render later.
        let io = min(0.05, max(0, AVAudioSession.sharedInstance().ioBufferDuration))
        let lead = max(0.05, (p.startA - posA) / A.speed - io)
        let fromB = p.startB - lead * B.speed
        schedule(B, from: max(0, fromB), pad: max(0, -fromB))
        B.pausedPos = p.startB
        B.player.play()
        trGen += 1
        tr = Tr(from: cur, to: 1 - cur, plan: p, t0: LocalEngine.now() + lead + io)
        runMix()
    }

    private func at(_ sec: Double, _ fn: @escaping () -> Void) {
        guard let t = tr else { return }
        actions.append((t.t0 + sec, trGen, fn))
        startTimer()
    }

    /** the opening moves of each strategy (all times in output seconds from the start) */
    private func runMix() {
        guard let t = tr else { return }
        let p = t.plan
        let A = decks[t.from], B = decks[t.to]
        let bar = p.barOut, N = Double(p.N)
        let K = LocalEngine.KILL

        at(0) { [weak self] in
            guard let self else { return }
            let len = p.strategy == .atmos ? p.len : N * bar
            self.store?.mixStarted(bpm: p.beatOut > 0 ? 60 / p.beatOut : 0, len: len + 2.5 * max(bar, 1))
            if p.matched && !p.useTP {
                // tempo bridge: both glide to the middle tempo over the first bars
                self.post(A, 2 * bar, [.bridge: p.bridgeA])
                self.post(B, 2 * bar, [.bridge: p.bridgeB])
            }
        }

        switch p.strategy {
        case .blend:
            at(0) { [weak self] in
                self?.post(B, 2 * bar, [.gain: p.trim * 0.85])
                self?.post(A, 2 * bar, [.gain: 0.92, .hi: -3])
            }
            at(N * 0.25 * bar) { [weak self] in
                self?.post(B, 2 * bar, [.mid: -5, .hi: 0])
                self?.post(A, 2 * bar, [.mid: -2])
            }
        case .bridge:
            at(0) { [weak self] in
                self?.post(B, bar, [.gain: p.trim * 0.9, .mid: -16, .hi: 0])
                self?.post(A, 2 * bar, [.mid: -14, .hi: -2, .vox: -14])
            }
        case .build:
            at(0) { [weak self] in
                self?.post(B, N * 0.5 * bar, [.gain: p.trim * 0.7, .mid: -12, .hi: -4])
                self?.post(A, (N - 1) * bar, [.cut: 1.0])
                self?.post(A, N * bar, [.rev: 0.22, .hi: 1])
            }
            at((N - 1) * bar) { [weak self] in
                guard let self, self.tr?.swapped != true else { return }
                self.post(A, 0.9 * bar, [.gain: 0.6])
                self.post(B, bar, [.hi: 0, .mid: -6])
            }
        case .atmos:
            let len = p.len
            at(0) { [weak self] in
                self?.post(A, len * 0.4, [.rev: 0.4])
                self?.post(A, len * 0.7, [.cut: 0.85])
                self?.post(A, len * 0.6, [.hi: -4])
            }
            at(0.15 * len) { [weak self] in
                self?.post(B, len * 0.5, [.gain: p.trim, .rev: 0.18, .lo: -12, .mid: -6, .hi: -2])
            }
            at(0.3 * len) { [weak self] in
                self?.post(A, len * 0.6, [.gain: 0])
                self?.post(A, len * 0.3, [.lo: K])
                self?.post(B, len * 0.5, [.lo: 0, .mid: 0, .hi: 0])
            }
            at(0.5 * len) { [weak self] in
                guard let self else { return }
                self.riser.stop()
                self.tr?.swapped = true
                self.store?.mixSwapped()
                self.commit()
            }
            at(0.6 * len) { [weak self] in
                self?.post(B, len * 0.2, [.vox: 0])
                self?.post(B, len * 0.35, [.rev: 0])
            }
            tr?.endAt = len + 0.3
            tr?.locked = false
        }
        armRiser()
        startTimer()
    }

    /** the riser climbs to the moment the new song takes over – known ahead, because the song analysis is */
    private func armRiser() {
        guard store?.settings.riser ?? true, let t = tr else { return }
        let p = t.plan
        let end = p.strategy == .atmos ? p.len * 0.5 : forecastSwap(p, speed: decks[t.from].speed)
        var len = min(end, 6)
        var beats = 0.0
        if p.strategy != .atmos {
            let n = [8.0, 6, 4, 2, 1].first { $0 * p.barOut <= min(end + 0.05, 10.5) } ?? 1
            len = min(end, n * p.barOut)
            beats = len / p.beatOut
        }
        guard len > 1.2 else { return }
        riser.arm(start: t.t0 + end - len, end: t.t0 + end, beats: beats,
                  level: min(-9, p.anA.lvlAvg) - (p.strategy == .atmos ? 9 : 5), key: p.anB.songKey?.key)
    }

    /** plays the mix controller through in advance: seconds from the start of the mix to the bass swap */
    private func forecastSwap(_ p: Plan, speed: Double) -> Double {
        let va = speed * p.bridgeA
        let vb = speed * (p.useTP ? p.ratio : p.bridgeB)
        var el = 0.0
        while el < Double(p.N) * p.barOut {
            let posA = p.startA + el * va
            let sa = p.anA.env?.stats(at: posA, since: 0)
            let sb = p.anB.env?.stats(at: p.startB + el * vb, since: p.startB)
            let left = (min(p.anA.lastSound, p.anA.dur) - posA) / max(0.1, va)
            if swapReason(p, bars: el / p.barOut, leftA: left, sa, sb) != nil {
                let db = p.anA.downbeat(atOrAfter: posA + 0.03)
                return el + max(0, min(p.barOut, (db - posA) / max(0.1, va)))
            }
            el += 0.1
        }
        return Double(p.N) * p.barOut
    }

    /** is it time for the bass swap? */
    private func swapReason(_ p: Plan, bars: Double, leftA: Double, _ sa: SongEnvelope.Stats?, _ sb: SongEnvelope.Stats?) -> String? {
        let N = Double(p.N)
        let sMin = max(2, N * 0.25 + 1)
        let sPlan = p.strategy == .build ? N : N * 0.5
        let sMax = p.strategy == .build ? N : N * 0.75
        if leftA < LocalEngine.MIX_END + 2.5 * p.barOut { return "end" }
        guard bars >= sMin else { return nil }
        if let b = sb, dropIn(b) { return "drop" }
        if let a = sa, breakdown(a) { return "breakdown" }
        if bars >= sPlan {
            guard let a = sa, let b = sb else { return "plan" }
            if bassIn(b, a) { return "plan" }
        }
        return bars >= sMax ? "max" : nil
    }

    // telemetry (the desktop measures this live; the iPhone reads it from the song's envelope)
    private func vocalOn(_ s: SongEnvelope.Stats) -> Bool { s.vmS > -58 && s.voxS - s.voxL + 0.5 * (s.vmS - s.vmL) > 1.5 }
    private func bassIn(_ b: SongEnvelope.Stats, _ a: SongEnvelope.Stats) -> Bool { b.loS > a.loS - 8 || b.loS > b.loL + 6 }
    private func dropIn(_ s: SongEnvelope.Stats) -> Bool { s.loS > s.loL + 6 && s.allS > s.allL + 2.5 }
    private func breakdown(_ s: SongEnvelope.Stats) -> Bool { s.loS < s.loL - 9 }

    /** 10×/s: decides when the bass swaps, when vocals hand over and when the old song leaves */
    private func mixControl() {
        guard let t = tr else { return }
        let now = LocalEngine.now()
        let el = now - t.t0
        if el < 0 { return }
        let p = t.plan
        let A = decks[t.from], B = decks[t.to]
        if let e = t.endAt, el >= e { finishTail(); return }
        // safety net: never longer than the planned bars + 10
        if el > max(40, (Double(p.N) + 10) * p.barOut) { finishTail(); return }
        if p.strategy == .atmos { return }
        let bar = p.barOut, N = Double(p.N), bars = el / bar
        let sa = p.anA.env?.stats(at: A.position, since: 0)
        let sb = p.anB.env?.stats(at: B.position, since: p.startB)

        if !t.swapped {
            guard !t.swapPending else { return }
            let leftA = (min(p.anA.lastSound, p.anA.dur) - A.position) / max(0.1, A.speed)
            guard let w = swapReason(p, bars: bars, leftA: leftA, sa, sb) else { return }
            // on A's next downbeat
            let db = p.anA.downbeat(atOrAfter: A.position + 0.03)
            let wait = max(0, min(bar, (db - A.position) / max(0.1, A.speed)))
            tr?.swapPending = true
            // the same downbeat on the device clock, so the crash hits to the sample
            var hit = now + wait
            if let nt = A.player.lastRenderTime, nt.isHostTimeValid {
                let exact = AVAudioTime.seconds(forHostTime: nt.hostTime) + wait
                if abs(exact - hit) < 0.1 { hit = exact }
            }
            riser.fix(end: hit)
            at(el + wait) { [weak self] in self?.doSwap(w) }
            return
        }

        guard p.strategy == .blend else { return }
        // vocals: the old one leaves between two sung lines, the new one comes half a bar later
        if !t.aVoxOut {
            let quiet = sa.map { !vocalOn($0) } ?? true
            if (el >= t.swapAt + 0.5 * bar && quiet) || el >= t.swapAt + 2.5 * bar {
                post(A, bar, [.vox: -18])
                tr?.aVoxOut = true
                tr?.bVoxAt = el + 0.5 * bar
            }
        } else if !t.bVoxIn, let bAt = t.bVoxAt, el >= bAt {
            post(B, bar, [.vox: 0])
            tr?.bVoxIn = true
        }
        if !t.outStarted && bars >= max(t.swapAt / bar + 2, N - 4) {
            startOut(4 * bar)
        }
    }

    /** the bass swap – the moment the new song takes over */
    private func doSwap(_ why: String) {
        guard let t = tr, !t.swapped else { return }
        let p = t.plan
        let A = decks[t.from], B = decks[t.to]
        let el = LocalEngine.now() - t.t0
        let bar = p.barOut, beat = p.beatOut
        riser.stop()
        tr?.swapped = true
        tr?.swapPending = false
        tr?.swapAt = el
        store?.mixSwapped()
        if p.strategy == .build {
            // the drop: everything at once, the old song is pulled away in a beat
            post(B, 0.06, [.lo: 0, .mid: 0, .hi: 0])
            post(B, 0.08, [.gain: p.trim])
            post(B, 0.5 * bar, [.vox: 0])
            post(B, 0.4, [.rev: 0.06])
            post(A, beat, [.gain: 0, .rev: 0.3, .cut: 1.5])
            commit()
            tr?.aVoxOut = true; tr?.bVoxIn = true; tr?.outStarted = true
            tr?.endAt = el + 1.5 * bar + 0.3
            return
        }
        let swapSec = max(0.25, min(0.6, beat * 0.9))
        post(A, swapSec, [.lo: LocalEngine.KILL])
        post(B, swapSec, [.lo: 0])
        post(B, bar, [.gain: p.trim])
        post(B, 0.5, [.rev: 0.04])
        commit()
        if p.strategy == .blend {
            at(el + swapSec + 0.05) { [weak self] in
                self?.post(A, 2 * bar, [.mid: -6, .hi: -7, .gain: 0.72, .rev: 0.08])
                self?.post(B, 2 * bar, [.mid: 0, .hi: 0])
            }
        } else {
            // bridge (keys clash): the old song leaves right away, the new one opens up after two bars
            startOut(2.6 * bar)
            at(el + 2 * bar) { [weak self] in self?.post(B, bar, [.mid: 0, .vox: 0]) }
            tr?.aVoxOut = true; tr?.bVoxIn = true
            tr?.endAt = el + 4 * bar + 0.3
        }
    }

    private func startOut(_ sec: Double) {
        guard let t = tr, !t.outStarted else { return }
        let A = decks[t.from]
        let el = LocalEngine.now() - t.t0
        post(A, sec, [.gain: 0, .hi: -10])
        post(A, min(sec, 2 * t.plan.barOut), [.cut: 1.0, .rev: 0.18])
        tr?.outStarted = true
        let e = el + sec + 0.3
        if tr?.endAt == nil || (tr?.endAt ?? 0) < e { tr?.endAt = e }
    }

    /** A's file ended while the mix still needed it: B takes over at once, the rest of the mix is cut short */
    private func outgoingRanOut() {
        guard let t = tr else { return }
        let el = LocalEngine.now() - t.t0
        if !t.swapped {
            if t.plan.strategy == .atmos || t.plan.barOut <= 0 {
                riser.stop()
                tr?.swapped = true
                store?.mixSwapped()
                post(decks[t.to], 0.5, [.gain: t.plan.trim, .lo: 0, .mid: 0, .hi: 0])
                commit()
            } else {
                doSwap("end")
            }
        }
        tr?.aVoxOut = true; tr?.bVoxIn = true; tr?.outStarted = true
        let e = max(0, el) + 1.2
        if tr?.endAt == nil || (tr?.endAt ?? 0) > e { tr?.endAt = e }
    }

    /** "next" while the mix runs: the new song takes over right now – smooth, no reload, no crash.
        false when there is nothing to hurry (no mix, or it has already handed over) */
    func hurryTransition() -> Bool {
        if tr3 != nil { return hurry3() }
        guard let t = tr, !t.committed else { return false }
        let el = LocalEngine.now() - t.t0
        guard el > -0.3 else { return false }
        let A = decks[t.from], B = decks[t.to]
        riser.calm()
        actions.removeAll()
        trGen += 1
        tr?.swapped = true; tr?.swapPending = false; tr?.locked = false
        tr?.aVoxOut = true; tr?.bVoxIn = true; tr?.outStarted = true
        store?.mixSwapped()
        post(A, 0.45, [.gain: 0, .hi: -8])
        post(B, 0.35, [.gain: t.plan.trim, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0])
        commit()
        tr?.endAt = max(0, el) + 0.6
        startTimer()
        return true
    }

    /** keeps B on A's beat grid while both are audible: a tiny nudge (≤ 2 %), like a DJ on the jog wheel */
    private func beatLock() {
        guard let t = tr, t.locked, t.plan.matched else { return }
        let A = decks[t.from], B = decks[t.to]
        guard let pa = A.rawPosition, let pb = B.rawPosition else { return }
        // from a moment after B's start on – also during its silent lead-in, so it is on the grid when it gets loud
        guard pb > B.segStart + 0.15, pa < A.duration - 0.05 else { return }
        // beats since the mix point on both decks (B's beat as heard against A's tempo); they should be equal
        let ba = (pa - t.plan.startA) / t.plan.beatA
        let bb = (pb - t.plan.startB) / (t.plan.beatA * t.plan.ratio)
        let errSec = (bb - ba) * t.plan.beatOut   // > 0: B is ahead
        let corr = abs(errSec) < 0.004 ? 0 : max(-0.02, min(0.02, -errSec * 0.8))
        B.set(.nudge, 1 + corr)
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
        if t.swapped { riser.stop() } else { riser.cancel() }
        if !t.committed { commit() }
        tr = nil
        plan = nil
        failedFor = ""
        trGen += 1
        let A = decks[t.from], B = decks[t.to]
        ramps.removeAll { $0.deck == A.n }
        A.set(.gain, 0)
        stopDeck(A)
        A.file = nil
        A.trackId = ""
        // A is silent now (its fader sits after the reverb); reset it for its next song
        A.resetFx()
        A.resetSmart()
        A.set(.gain, 0)
        A.tp.bypass = true
        // a loudness trim glides back to unity slowly; like a DJ letting the pitch fader drift back,
        // the new song returns to its own tempo
        post(B, t.plan.trim < 0.999 ? 6 : 0.3, [.gain: 1])
        post(B, 1, [.cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0])
        post(B, 2.5, [.rev: 0])
        let back = abs(B.v(.bridge) - 1) > 0.001 || abs(B.v(.rate) - 1) > 0.001
        let backSec = back ? 10.0 : 1.5
        post(B, backSec, [.rate: 1, .bridge: 1])
        post(B, 0.5, [.nudge: 1])
        unstretch(B, after: max(backSec, t.plan.trim < 0.999 ? 6 : 0.3) + 0.3)
        store?.mixEnded()
    }

    /** the time-stretch (timePitch) is only for the mix: left in the path at rate 1 it still smears the sound
        (the song after a big-tempo-gap transition sounded muddy). Once the tempo is back, take it out –
        under a very short volume dip, so the switch doesn't click. */
    private func unstretch(_ d: Deck, after sec: Double) {
        guard !d.tp.bypass else { return }
        let gen = trGen
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(sec * 1_000_000_000))
            guard let self, self.tr == nil, self.tr3 == nil, self.trGen == gen, d === self.active, !d.tp.bypass else { return }
            // a ramp still running on the rate? wait for it
            if self.ramps.contains(where: { $0.deck == d.n && ($0.key == .rate || $0.key == .gain) }) {
                self.unstretch(d, after: 0.5); return
            }
            let g = d.v(.gain)
            self.ramp(d, .gain, to: g * 0.08, sec: 0.04)
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard self.trGen == gen, d === self.active else { d.set(.gain, g); return }
            d.set(.rate, 1)
            d.tp.bypass = true
            self.ramp(d, .gain, to: g, sec: 0.08)
        }
    }

    /** stop a running transition right now (skip, seek, pause) */
    private func abortTransition(keepNew: Bool) {
        if tr3 != nil { abort3(keepNew: keepNew); return }
        guard let t = tr else { return }
        riser.cancel()
        tr = nil
        plan = nil
        trGen += 1
        actions.removeAll()
        ramps.removeAll()
        let A = decks[t.from], B = decks[t.to]
        if t.committed || keepNew {
            if !t.committed { cur = t.to; store?.transitionCommitted(to: t.plan.next) }
            stopDeck(A); A.file = nil; A.trackId = ""; A.resetFx(); A.resetSmart()
            post(B, 0.25, [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .nudge: 1])
            post(B, 1.2, [.rate: 1, .bridge: 1])
            unstretch(B, after: 1.5)
        } else {
            stopDeck(B); B.file = nil; B.trackId = ""; B.resetFx(); B.resetSmart(); B.tp.bypass = true
            post(A, 0.2, [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .rate: 1, .bridge: 1, .nudge: 1])
        }
        settleSmart()
        store?.mixEnded()
    }

    // MARK: AI Transition 3.0 (port of the desktop's runMix3)
    //
    // Both songs are measured once (Mix3Analyze.swift), the planner (Mix3Plan.swift) picks exit bar, entry bar and
    // technique and writes a score of events around the "one" (A's bar ka = B's bar kb). Here B is started on the
    // same audio clock as A, silent until its first sound, and the score runs on the host clock.

    private struct P3 {
        let aId: String
        let bId: String
        /** the 4.0 setting this was planned with (nil = 3.0) */
        var flow: String? = nil
        var plan: Mix3PlanResult?
        var failed = false
        var started = false
    }
    private struct T3 {
        let from: Int
        let to: Int
        let p: Mix3PlanResult
        let next: Track
        /** host seconds of the one */
        let t0: Double
        var committed = false
    }
    private var p3: P3?
    private var tr3: T3?

    /** true = 3.0 has this transition (planned, waiting or running); false = 2.0 takes it */
    private func check3(_ A: Deck, next nx: Track, urlB: URL, pos: Double, dur: Double) -> Bool {
        let rate = A.modeRate > 0 ? A.modeRate : 1
        let kind: String = store?.settings.transitionCold == "blend" ? "blend" : "mix" // "cut" of the first 4.0 = dynamic now
        let flow: String? = store?.settings.transitionVersion == 4 ? kind : nil
        if p3 == nil || p3?.aId != A.trackId || p3?.bId != nx.id || p3?.flow != flow { p3 = P3(aId: A.trackId, bId: nx.id, flow: flow) }
        guard let st = p3, !st.failed else { return false }
        var plan = st.plan
        if plan == nil {
            let maps = Mix3Maps.shared
            let ma = maps.now(st.aId), mb = maps.now(st.bId)
            guard let a = ma, let b = mb else {
                if !st.started {
                    p3?.started = true
                    if ma == nil, let u = Downloads.shared.localURL(st.aId) { maps.measure(st.aId, file: u) { _ in } }
                    if mb == nil { maps.measure(st.bId, file: urlB) { _ in } }
                } else if !maps.measuring(st.aId) && !maps.measuring(st.bId) {
                    NSLog("[mix3] no map → 2.0")
                    p3?.failed = true
                    return false
                }
                // the maps are still being measured: wait – unless the song ends soon (then 2.0 still has time)
                return (dur - pos) / max(0.1, A.speed) > 47
            }
            // never in the middle of a song (the planner itself prefers the last bars of A's music)
            guard pos >= dur * 0.35 else { return true }
            let minPos = max(pos, dur * 0.6 - 12 * rate)
            guard let p = Mix3Planner.makePlan(a, b, Mix3Opts(posA: minPos, rate: rate, reverb: A.modeWet > 0.05, prep: 16, flow: flow)) else {
                NSLog("[mix3] no plan → 2.0")
                p3?.failed = true
                return false
            }
            NSLog("[mix3] plan \(p.label)")
            p3?.plan = p
            plan = p
        }
        guard let p = plan else { return false }
        // B is loaded ~9 s before the one (plus its pickup)
        let startAt = p.c.exitT - (9 + max(0, -p.lead)) * rate
        // a handover needs its whole build-up: jumped into the middle of it = plan again
        let need = p.c.tech == .melt ? max(3, 2 - p.lead) : 3
        if pos < startAt { return true }
        if pos < p.c.exitT - need * rate { arm3(p, next: nx, urlB: urlB); return true }
        // A is already past the plan (a seek): plan again from here
        p3?.plan = nil
        return true
    }

    private func arm3(_ p: Mix3PlanResult, next: Track, urlB: URL) {
        guard tr == nil, tr3 == nil else { return }
        let A = active, B = decks[1 - cur]
        guard let posA = A.rawPosition else { return }
        guard let f = try? AVAudioFile(forReading: urlB), f.length > 0 else { p3?.failed = true; return }
        // A's position is from its last render; B's first sample is one render later
        let io = min(0.05, max(0, AVAudioSession.sharedInstance().ioBufferDuration))
        let lead = (p.c.exitT - posA) / max(0.1, A.speed) - io
        guard lead + p.bIn > 1.2 else { p3?.plan = nil; return }
        stopDeck(B)
        attach(f, to: B)
        B.trackId = next.id
        syncMode(B)
        B.resetSmart()
        if smartOn, let an = SongAnalyzer.shared.cached(next.id), let g = an.eq, g.count == SMART_BANDS.count {
            B.smartGains = g; B.smartMakeup = an.eqMakeup ?? 1; B.smartFor = B.trackId
            B.set(.smart, 1)
        }
        B.resetFx()
        B.set(.gain, 0)
        // B at its tempo factor against its own tempo (blend / handover): time-stretched, the key stays
        let stretch = abs(p.c.mul - 1) > 0.0005
        B.tp.bypass = !stretch
        B.set(.rate, stretch ? p.c.mul : 1)
        // B's first sound (its pickup) sits exactly at bIn – silence before it, on the same audio clock as A
        let leadB = lead + p.bIn
        let firstB = p.c.entryT + p.bIn * p.rateB
        schedule(B, from: max(0, firstB), pad: leadB * B.speed + max(0, -firstB))
        B.pausedPos = p.c.entryT
        B.player.play()
        trGen += 1
        let t0 = LocalEngine.now() + lead + io
        tr3 = T3(from: cur, to: 1 - cur, p: p, next: next, t0: t0)
        setTimerFast(true)

        // the score
        for e in p.events {
            let d = e.deckA ? A : B
            var t = e.t
            // B is silent until its first sample: its level can be set a moment early, so no tick can make it late
            if !e.deckA, let g = e.msg.gain, g > 0, (e.msg.gainSec ?? 0) <= 0.01, abs(e.t - p.bIn) < 0.002 { t = p.bIn - 0.03 }
            at3(t) { [weak self] in self?.apply3(d, e.msg) }
        }
        // the cut's riser: rendered now, started on the device clock, its hall ducks on the one
        if store?.settings.riser ?? true, let r = p.events.first(where: { $0.msg.riser != nil }), let sec = r.msg.riser {
            riser3.arm(end: t0 + r.t + sec, sec: sec, lvl: max(0, min(0.6, r.msg.riserLvl ?? 0.2)))
            let one = r.t + sec
            at3(one - 0.03) { [weak self] in self?.riser3.duck(0.75) }
            at3(one - 0.015) { [weak self] in self?.riser3.duck(0.55) }
            at3(one + 0.01) { [weak self] in self?.riser3.duck(0.35) }
        }
        at3(p.lead) { [weak self] in
            self?.store?.mixStarted(bpm: p.bpmA, len: p.endT - p.lead + 1)
        }
        at3(p.commitT) { [weak self] in self?.commit3() }
        at3(p.endT) { [weak self] in self?.finish3() }
        startTimer()
    }

    private func at3(_ sec: Double, _ fn: @escaping () -> Void) {
        guard let t = tr3 else { return }
        actions.append((t.t0 + sec, trGen, fn))
        startTimer()
    }

    /** a value right now (no glide) or over `sec` */
    private func go(_ d: Deck, _ k: FxKey, _ v: Double, _ sec: Double) {
        if sec <= 0.0005 {
            ramps.removeAll { $0.deck == d.n && $0.key == k }
            d.set(k, v)
        } else {
            ramp(d, k, to: v, sec: sec)
        }
    }

    /** one event of the score – the same keys as the desktop's deck messages */
    private func apply3(_ d: Deck, _ m: Mix3Msg) {
        if let v = m.echoTime { d.ecDl.delayTime = max(0.05, min(2, v)) }
        if let v = m.echoFb { d.ecDl.feedback = Float(max(0, min(0.8, v)) * 100) }
        if let v = m.echoOut { go(d, .echoOut, max(0, v), m.echoOutSec ?? 0) }
        if let v = m.echo { go(d, .echoSend, max(0, min(1, v)), m.echoSec ?? 0) }
        if let v = m.rev {
            if v > 0 { go(d, .trevOut, 1, 0) }
            go(d, .trev, max(0, min(1, v)), m.revSec ?? 0)
        }
        if let v = m.gain { go(d, .gain, max(0, v), m.gainSec ?? 0) }
        if let v = m.cut { go(d, .cut, LocalEngine.cut3(v), m.cutSec ?? 0) }
        let eq = m.eqSec ?? 0
        if let v = m.lo { go(d, .lo, v, eq) }
        if let v = m.mid { go(d, .mid, v, eq) }
        if let v = m.hi { go(d, .hi, v, eq) }
        // the desktop turns the vocal stem down; here the sung range of the EQ stands in for it
        if let v = m.vocal { go(d, .vox, v >= 0.99 ? 0 : max(-18, 20 * log10(max(0.01, v))), m.stemSec ?? 0) }
    }

    /** the desktop's cut amount (high-pass at 20 · 21^k Hz) as this deck's cut value (see Deck.cutHz) */
    static func cut3(_ k: Double) -> Double {
        if k <= 0.01 { return 0 }
        let hz = 20 * pow(21, k)
        return hz <= 250 ? log(hz / 20) / log(12.5) : 1 + log(hz / 250) / log(6) / 2
    }

    /** blend / handover: B stays on A's grid while both play (tiny nudges ≤ 2 %, like a DJ on the jog wheel) */
    private func beatLock3() {
        guard let t = tr3, t.p.c.tech == .blend || t.p.c.tech == .vox || t.p.c.matched else { return }
        let el = LocalEngine.now() - t.t0
        let until: Double = t.p.c.tech == .melt ? 2 : t.p.endT - 0.3 // A is only an echo of itself after that
        guard el >= t.p.bIn, el < until else { return }
        let A = decks[t.from], B = decks[t.to]
        guard let pa = A.rawPosition, let pb = B.rawPosition, pa < A.duration - 0.05 else { return }
        // audible seconds past the one on both decks; they should be equal
        let eA = (pa - t.p.c.exitT) / t.p.rateA
        let eB = (pb - t.p.c.entryT) / t.p.rateB
        let err = eB - eA // > 0: B is ahead
        let corr = abs(err) < 0.004 ? 0 : max(-0.02, min(0.02, -err * 0.8))
        if abs(B.v(.nudge) - (1 + corr)) > 0.0002 { B.set(.nudge, 1 + corr) }
    }

    /** the new song becomes the current one (UI, lock screen, history follow) */
    private func commit3() {
        guard var t = tr3, !t.committed else { return }
        t.committed = true
        tr3 = t
        cur = t.to
        store?.transitionCommitted(to: t.next)
        store?.mixSwapped()
    }

    /** the score is over: the old deck is stopped (its echo / reverb tails ring out on their own), the new one
        glides back to unity, flat EQ and its own tempo */
    private func finish3() {
        guard let t = tr3 else { return }
        if !t.committed { commit3() }
        tr3 = nil
        p3 = nil
        failedFor = ""
        trGen += 1
        setTimerFast(false)
        let A = decks[t.from], B = decks[t.to]
        ramps.removeAll { $0.deck == A.n }
        A.set(.gain, 0)
        stopDeck(A)
        A.file = nil
        A.trackId = ""
        A.resetFx()
        A.resetSmart()
        A.set(.gain, 0)
        A.tp.bypass = true
        let g = t.p.c.gainB
        let gSec = abs(g - 1) > 0.001 ? 6.0 : 0.3
        post(B, gSec, [.gain: 1])
        post(B, 1, [.cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0])
        post(B, 2.5, [.rev: 0, .trev: 0, .echoSend: 0])
        let back = abs(B.v(.bridge) - 1) > 0.001 || abs(B.v(.rate) - 1) > 0.001
        let backSec = back ? 10.0 : 1.5
        post(B, backSec, [.rate: 1, .bridge: 1])
        post(B, 0.5, [.nudge: 1])
        unstretch(B, after: max(backSec, gSec) + 0.3)
        guardPeaks()
        store?.mixEnded()
    }

    /** "next" while the 3.0 mix runs: the new song takes over right now */
    private func hurry3() -> Bool {
        guard let t = tr3, !t.committed else { return false }
        let el = LocalEngine.now() - t.t0
        // B isn't playing yet (still in its silent lead-in): a normal skip is better
        guard el > t.p.bIn - 0.1 else { return false }
        let A = decks[t.from], B = decks[t.to]
        riser3.kill()
        actions.removeAll()
        trGen += 1
        killTails(A)
        post(A, 0.45, [.gain: 0, .hi: -8])
        post(B, 0.35, [.gain: t.p.c.gainB, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0])
        commit3()
        at3(max(0, el) + 0.6) { [weak self] in self?.finish3() }
        startTimer()
        return true
    }

    /** echo repeats and reverb of a deck fade out fast (a stopped transition) */
    private func killTails(_ d: Deck, sec: Double = 0.15) {
        ramp(d, .echoOut, to: 0, sec: sec)
        ramp(d, .trevOut, to: 0, sec: sec)
        ramp(d, .echoSend, to: 0, sec: 0.05)
        ramp(d, .trev, to: 0, sec: 0.05)
        d.ecDl.feedback = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard d.v(.trevOut) < 0.01, d.v(.trev) < 0.001 else { return }
            d.rvHall.reset()
            d.set(.trevOut, 1)
        }
    }

    /** stop a running 3.0 transition right now (skip, seek, pause, route change) */
    private func abort3(keepNew: Bool) {
        guard let t = tr3 else { return }
        riser3.kill()
        tr3 = nil
        p3 = nil
        trGen += 1
        actions.removeAll()
        ramps.removeAll()
        setTimerFast(false)
        let A = decks[t.from], B = decks[t.to]
        if t.committed || keepNew {
            if !t.committed { cur = t.to; store?.transitionCommitted(to: t.next) }
            stopDeck(A); A.file = nil; A.trackId = ""; A.resetFx(); A.resetSmart()
            killTails(A)
            post(B, 0.25, [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .nudge: 1, .echoSend: 0, .trev: 0])
            post(B, 1.2, [.rate: 1, .bridge: 1])
            unstretch(B, after: 1.5)
        } else {
            stopDeck(B); B.file = nil; B.trackId = ""; B.resetFx(); B.resetSmart(); B.tp.bypass = true
            killTails(A)
            post(A, 0.2, [.gain: 1, .cut: 0, .lo: 0, .mid: 0, .hi: 0, .vox: 0, .rev: 0, .rate: 1, .bridge: 1, .nudge: 1])
        }
        settleSmart()
        guardPeaks()
        store?.mixEnded()
    }
}
