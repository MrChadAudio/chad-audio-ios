import UIKit
import AVFoundation
import QuartzCore

// The hearing test: for each ear and 8 tones it finds the quietest level you still hear.
// Every answer sharpens an estimate (with the chance of a missed tone or a tap by mistake built in), and the next
// tone is played right where it tells the most. Simulated listeners were measured to about 2.5 dB.

/** the headphones that play right now */
enum HearRoute {
    struct Device: Equatable { let id: String; let name: String }
    static var current: Device? {
        guard let o = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return nil }
        let ok: [AVAudioSession.Port] = [.headphones, .bluetoothA2DP, .bluetoothLE, .usbAudio]
        guard ok.contains(o.portType) else { return nil }
        return Device(id: o.uid, name: o.portName)
    }
    static var volume: Double { Double(AVAudioSession.sharedInstance().outputVolume) }
}

/** three soft pulses of a pure tone on one ear */
private final class ToneDSP {
    /** main → render thread: 0 frequency, 1 level left, 2 level right, 3 start counter, 4 sounding */
    let p = UnsafeMutablePointer<Float>.allocate(capacity: 5)
    private var seen: Float = 0
    private var n = 0
    private var ph: Double = 0
    private var env: Float = 0
    init() { p.initialize(repeating: 0, count: 5) }
    deinit { p.deallocate() }

    func render(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ frames: Int) {
        if seen != p[3] { seen = p[3]; n = 0; ph = 0; env = 0 }
        let sr = 44100.0
        let dp = 2 * Double.pi * Double(p[0]) / sr
        let step: Float = 1.0 / 882.0
        for i in 0..<frames {
            // 220 ms on, 140 ms off, three times
            let on = p[4] > 0.5 && n < 47600 && n % 15876 < 9702
            // 20 ms ramps: no click that would give the tone away
            if on { env = min(1, env + step) } else { env = max(0, env - step) }
            let w = 0.5 - 0.5 * cosf(Float.pi * env)
            let s = Float(sin(ph)) * w
            ph += dp
            if ph > 2 * Double.pi { ph -= 2 * Double.pi }
            l[i] = s * p[1]
            r[i] = s * p[2]
            n += 1
        }
    }
}

private final class TonePlayer {
    private let engine = AVAudioEngine()
    private let dsp = ToneDSP()

    init() {
        let dsp = self.dsp
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let node = AVAudioSourceNode(format: fmt) { _, _, frames, abl in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            guard list.count > 1, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            dsp.render(l, r, Int(frames))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
    }
    func start() -> Bool {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            return true
        } catch { return false }
    }
    var running: Bool { engine.isRunning }
    func stop() { engine.stop() }

    func play(_ hz: Double, db: Double, ear: Int) {
        let a = Float(pow(10, db / 20))
        dsp.p[0] = Float(hz)
        dsp.p[1] = ear == 0 ? a : 0
        dsp.p[2] = ear == 1 ? a : 0
        dsp.p[4] = 1
        dsp.p[3] += 1
    }
    func hush() { dsp.p[4] = 0 }
}

/** what is known about one threshold: a probability for every level */
private struct Estimate {
    static let levels: [Double] = (0...100).map { Double($0) - 110 }
    var p: [Double]

    init(around m: Double, sd: Double) {
        p = Estimate.levels.map { x -> Double in
            let d = (x - m) / sd
            return exp(-0.5 * d * d) + 0.012
        }
        norm()
    }
    private mutating func norm() {
        let s = p.reduce(0, +)
        p = p.map { $0 / s }
    }
    var mean: Double { zip(p, Estimate.levels).reduce(0) { $0 + $1.0 * $1.1 } }
    var sd: Double {
        let m = mean
        let v = zip(p, Estimate.levels).reduce(0.0) { acc, x -> Double in
            let d = x.1 - m
            return acc + x.0 * d * d
        }
        return v.squareRoot()
    }
    mutating func answer(level: Double, heard: Bool) {
        for i in 0..<p.count {
            let x: Double = (Estimate.levels[i] - level) / 1.6
            let see: Double = 0.03 + 0.94 / (1 + exp(x))
            p[i] *= heard ? see : 1 - see
        }
        norm()
    }
}

@MainActor
final class HearingTest: ObservableObject {
    enum Stage: Equatable { case intro, running, done }
    @Published var stage: Stage = .intro
    @Published var ear = 0
    @Published var progress = 0.0
    /** why the test stopped */
    @Published var problem: String? = nil
    /** many taps without a tone: the result is shaky */
    @Published var shaky = false
    private(set) var result: HearingProfile? = nil

    private var tone: TonePlayer?
    private var task: Task<Void, Never>?
    private var tapAt: Double = 0
    private var falseTaps = 0
    private var untilCatch = 6
    private var device: HearRoute.Device?
    private var volume = 0.0

    private struct Stop: Error { let text: String }

    func tap() {
        tapAt = CACurrentMediaTime()
        Haptics.touch()
    }

    func start() {
        guard let d = HearRoute.current else { return }
        let t = TonePlayer()
        guard t.start() else { problem = L("Der Ton konnte nicht gestartet werden."); return }
        tone = t
        device = d
        volume = HearRoute.volume
        problem = nil; shaky = false; falseTaps = 0; untilCatch = 6; ear = 0; progress = 0
        stage = .running
        task = Task { [weak self] in
            do {
                try await self?.run(d)
            } catch let e as Stop {
                self?.problem = e.text
                self?.stage = .intro
            } catch {
                self?.stage = .intro
            }
            self?.tone?.stop()
            self?.tone = nil
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        tone?.stop()
        tone = nil
    }

    private func run(_ d: HearRoute.Device) async throws {
        let F = HearingProfile.freqs, ref = HearingProfile.normal
        let order = [2, 3, 4, 5, 6, 7, 1, 0] // 1 kHz first, then up, then the low tones
        var ears: [[Double]] = []
        for e in 0..<2 {
            ear = e
            var got = [Double?](repeating: nil, count: F.count)
            let other: [Double]? = ears.first
            try await sleep(1.6) // time to read which ear is next
            // one clear tone to start with: so you know what to listen for
            _ = try await trial(F[2], db: -42, ear: e)
            for (k, i) in order.enumerated() {
                var est: Estimate
                if k == 0 {
                    if let o = other { est = Estimate(around: o[i], sd: 7) } else { est = Estimate(around: -65, sd: 16) }
                } else {
                    // start from the nearest tone that is known already (and from the other ear)
                    let known = (0..<F.count).filter { got[$0] != nil }
                    let near = known.min { abs(log2(F[$0] / F[i])) < abs(log2(F[$1] / F[i])) } ?? 2
                    let gn = got[near] ?? -65
                    var m = gn - ref[near] + ref[i]
                    if let o = other { m = (m + o[i] + gn - o[near]) / 2 }
                    est = Estimate(around: m, sd: 8)
                }
                got[i] = try await measure(F[i], ear: e, est)
                progress = (Double(e * F.count + k) + 1) / Double(2 * F.count)
            }
            var v = got.map { $0 ?? -65 }
            // a value that sticks out from its neighbours is measured again
            for i in 0..<F.count {
                let nb = [i - 1, i + 1].filter { $0 >= 0 && $0 < F.count }
                var mid: Double = 0
                for j in nb { mid += v[j] - ref[j] }
                mid = mid / Double(nb.count) + ref[i]
                guard abs(v[i] - mid) > 11 else { continue }
                let again = try await measure(F[i], ear: e, Estimate(around: mid, sd: 14))
                if abs(again - v[i]) < 5 {
                    v[i] = (again + v[i]) / 2
                } else {
                    let third = try await measure(F[i], ear: e, Estimate(around: (again + v[i]) / 2, sd: 12))
                    v[i] = [again, third, v[i]].sorted()[1]
                }
            }
            ears.append(v)
        }
        shaky = falseTaps > 8
        result = HearingProfile(device: d.name, date: Date(), left: ears[0], right: ears[1])
        Haptics.success()
        stage = .done
    }

    private func measure(_ hz: Double, ear: Int, _ from: Estimate) async throws -> Double {
        var est = from
        var n = 0
        while n < 9 && !(n >= 4 && est.sd < 2.5) {
            let level = max(-100, min(-18, est.mean.rounded()))
            let heard = try await trial(hz, db: level, ear: ear)
            est.answer(level: level, heard: heard)
            n += 1
        }
        return est.mean
    }

    /** one tone after a pause of random length; true = tapped while it was there */
    private func trial(_ hz: Double, db: Double, ear: Int) async throws -> Bool {
        try await pause()
        untilCatch -= 1
        if untilCatch <= 0 {
            // now and then no tone comes: shows whether taps can be trusted
            untilCatch = Int.random(in: 7...11)
            let t = CACurrentMediaTime()
            try await sleep(1.5)
            if tapAt > t { falseTaps += 1 }
            try await pause()
        }
        try check()
        tone?.play(hz, db: db, ear: ear)
        let t0 = CACurrentMediaTime()
        var heard = false
        while CACurrentMediaTime() - t0 < 1.9 {
            try await sleep(0.02)
            if tapAt > t0 + 0.15 { heard = true; break }
        }
        tone?.hush()
        try check()
        return heard
    }

    private func pause() async throws {
        let t0 = CACurrentMediaTime()
        var from = t0
        var len = Double.random(in: 0.55...1.2)
        while CACurrentMediaTime() - from < len {
            try await sleep(0.02)
            // a tap into the silence (right after a tone it may just be a late one) starts the pause again
            if tapAt > from + 0.3 {
                if CACurrentMediaTime() - t0 < 5 { falseTaps += 1 }
                from = CACurrentMediaTime()
                len = Double.random(in: 0.6...1.2)
            }
        }
    }

    private func sleep(_ s: Double) async throws { try await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    /** the result only counts with the same headphones at the same volume */
    private func check() throws {
        try Task.checkCancellation()
        if HearRoute.current != device { throw Stop(text: L("Die Kopfhörer wurden gewechselt. Starte den Test bitte neu.")) }
        if abs(HearRoute.volume - volume) > 0.02 { throw Stop(text: L("Die Lautstärke wurde geändert. Starte den Test bitte neu und lass sie währenddessen gleich.")) }
        if tone?.running != true || UIApplication.shared.applicationState != .active { throw Stop(text: L("Der Test wurde unterbrochen. Starte ihn bitte neu.")) }
    }
}
