# CI Mac only: makes three test songs, or patches the mix log into the engine ("patch").
import io, sys, json, math, struct, wave, random, time

def song(path, bpm, root, secs):
    sr = 44100
    beat = 60 / bpm
    n = int(sr * secs)
    out = bytearray()
    random.seed(bpm)
    for i in range(n):
        t = i / sr
        b = t % beat
        k = math.sin(2 * math.pi * (50 * b + 60 * (1 - math.exp(-b * 30)) / 30)) * math.exp(-b * 9) * (0.6 if int(t / beat) % 4 else 0.8)
        h = (random.random() * 2 - 1) * math.exp(-((t + beat / 2) % beat) * 40) * 0.15
        bar = int(t / (beat * 4)) % 4
        f = root * (1, 1.3348, 1.4983, 1)[bar]
        c = sum(math.sin(2 * math.pi * f * m * t) for m in (2, 2.3784, 2.9966, 4)) * 0.07
        s = math.sin(2 * math.pi * f / 2 * t) * 0.18 * min(1, b * 8)
        v = max(-1, min(1, (k + h + c + s) * 0.8))
        out += struct.pack('<hh', int(v * 32000), int(v * 32000))
    w = wave.open(path, 'wb')
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(sr)
    w.writeframes(bytes(out)); w.close()

SONGS = [('mixtestAAAA', 120, 110.0, 100), ('mixtestBBBB', 120, 110.0, 100),
         ('mixtestCCCC', 120, 155.56, 100), ('mixtestDDDD', 128, 155.56, 100), ('mixtestEEEE', 97, 110.0, 100)]
if sys.argv[1] == 'songs':
    now = time.time() * 1000
    idx = {}
    for id, bpm, root, secs in SONGS:
        song('mix/' + id + '.wav', bpm, root, secs)
        idx[id] = {'track': {'id': id, 'title': id, 'artist': 'Test', 'duration': secs}, 'bytes': 1000000, 'at': now, 'usedAt': now, 'pinned': True}
    json.dump(idx, open('mix/index.json', 'w'))
else:
    p = 'ChadAudio/Player/LocalEngine.swift'
    s = io.open(p, encoding='utf-8', newline='').read().replace('\r\n', '\n')
    a = '    private func checkTransition() {\n'
    assert a in s
    s = s.replace(a, '''    /** writes what is heard, and each song alone after its fader */
    func record() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for (name, node) in [("out", hear as AVAudioNode), ("a", decks[0].fader), ("b", decks[1].fader)] {
            let f = node.outputFormat(forBus: 0)
            guard let file = try? AVAudioFile(forWriting: dir.appendingPathComponent(name + ".caf"), settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: f.sampleRate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false], commonFormat: .pcmFormatFloat32, interleaved: false) else { print("MIX no file"); continue }
            node.installTap(onBus: 0, bufferSize: 4096, format: f) { buf, when in
                guard let m = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: buf.frameLength), let d = buf.floatChannelData, let o = m.floatChannelData else { return }
                m.frameLength = buf.frameLength
                for i in 0..<Int(buf.frameLength) { o[0][i] = d[0][i] }
                if file.length == 0 { print("REC", name, AVAudioTime.seconds(forHostTime: when.hostTime)) }
                try? file.write(from: m)
            }
        }
        print("REC now", LocalEngine.now())
    }
    private func mixLog() {
        guard let s = store else { print("MIX no store"); return }
        let A = active, nx = s.peekNext()
        let o = decks[1 - cur]
        var why = ""
        if let p = plan { why = "plan \\(p.strategy) start \\(Int(p.startA)) N \\(p.N)" }
        if let t = tr { why = "TR \\(t.plan.strategy) swapped \\(t.swapped) el \\(Int(LocalEngine.now() - t.t0))" }
        print("MIX", String(format: "%.1f", LocalEngine.now()), "playing", playing, "isLocal", s.isLocal, "deck", A.trackId, "cur", s.current?.id ?? "-", "next", nx?.id ?? "-",
              "pos", Int(A.position), "/", Int(A.duration), "hold", s.gameHold, "ai", s.settings.aiTransition, "rep", s.settings.repeatMode,
              "has", nx.map { Downloads.shared.has($0.id) } ?? false, "anA", SongAnalyzer.shared.cached(A.trackId).map { "\\(Int($0.bpm))/\\($0.conf)" } ?? "-",
              "anB", nx.flatMap { SongAnalyzer.shared.cached($0.id) } != nil, "failed", failedFor, why,
              "gain", String(format: "%.2f %.2f", A.v(.gain), o.v(.gain)), "dl", Downloads.shared.progress)
        fflush(stdout)
    }
    private static var mixN = 0
    private func checkTransition() {
        LocalEngine.mixN += 1
        if LocalEngine.mixN % 4 == 0 { mixLog() }
''')
    io.open(p, 'w', encoding='utf-8').write(s)
    p = 'ChadAudio/Demo.swift'
    s = io.open(p, encoding='utf-8').read()
    a = '    private func fill() {\n'
    assert a in s
    s = s.replace(a, a + '''        if DEMO == "mix" {
            setvbuf(stdout, nil, _IONBF, 0)
            let ids = ["mixtestAAAA", "mixtestBBBB", "mixtestCCCC", "mixtestDDDD", "mixtestEEEE"]
            let list = ids.map { Track(id: $0, title: $0, artist: "Test", channelId: nil, duration: 100, thumb: nil) }
            print("MIX saved", ids.map { Downloads.shared.has($0) })
            store.playList(list)
            store.nowPlayingOpen = true
            // every song: play a little, then jump close to the mix
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let l = store.local
                    if !l.inTransition, l.position > 26, l.position < 50, l.active.trackId != "mixtestEEEE" { store.seek(60) }
                }
            }
            store.local.record()
            return
        }
        if DEMO == "real" {
            setvbuf(stdout, nil, _IONBF, 0)
            store.playList(Array(DEMO_TRACKS.prefix(4)))
            for k in 1...40 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 2) {
                    print("REAL local", store.isLocal, "playing", store.playing, "pos", store.position, "saved", Downloads.shared.done.keys.sorted(), "dl", Downloads.shared.progress)
                }
            }
            return
        }
''')
    io.open(p, 'w', encoding='utf-8').write(s)
