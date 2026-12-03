import SwiftUI
import AVFoundation

/** Settings → hearing profile */
struct HearingSettings: View {
    @EnvironmentObject var store: AppStore
    @State private var device = HearRoute.current
    @State private var test = false

    var body: some View {
        let profile = device.flatMap { store.settings.hearing[$0.id] }
        VStack(alignment: .leading, spacing: 14) {
            if let p = profile {
                Toggle(L("Hörprofil"), isOn: $store.settings.hearingOn)
                    .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                    .onChange(of: store.settings.hearingOn) { _, _ in Haptics.select() }
                Text(L("Abgestimmt auf deine Ohren mit „{name}“. Bei anderen Kopfhörern ist es automatisch aus.", ["name": p.device]))
                    .font(.caption).foregroundStyle(Color.dim)
                HearingCurve(profile: p, strength: store.settings.hearingStrength).frame(height: 120)
                HStack {
                    Text(L("Stärke")).font(.subheadline)
                    Spacer()
                    Text("\(Int((store.settings.hearingStrength * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
                }
                Slider(value: $store.settings.hearingStrength, in: 0...1.5, step: 0.05)
                    .onChange(of: Int(store.settings.hearingStrength * 10)) { _, _ in Haptics.tick() }
            } else {
                Text(L("Ein Hörtest findet heraus, wie gut du jeden Ton auf jedem Ohr hörst. Danach passt die App den Klang an deine Ohren und Kopfhörer an. Dauert etwa 4 Minuten."))
                    .font(.caption).foregroundStyle(Color.dim)
            }
            Button { Haptics.touch(); test = true } label: {
                Label(profile == nil ? L("Hörtest starten") : L("Hörtest öffnen"), systemImage: "ear.badge.waveform")
            }
            .font(.subheadline.weight(.semibold))
            if let d = device, profile != nil {
                Button(L("Hörprofil löschen"), role: .destructive) {
                    store.confirm = ConfirmState(title: L("Hörprofil löschen?"), text: L("Danach musst du den Hörtest neu machen."), confirm: L("Löschen"), danger: true) {
                        store.settings.hearing[d.id] = nil
                    }
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { _ in
            device = HearRoute.current
        }
        .fullScreenCover(isPresented: $test) { HearingView().environmentObject(store) }
    }
}

/** the correction of both ears over the pitch */
struct HearingCurve: View {
    @EnvironmentObject var store: AppStore
    let profile: HearingProfile
    var strength: Double = 1

    var body: some View {
        let c = profile.curve(strength: strength)
        let a = store.glowA, b = Color.white
        VStack(spacing: 6) {
            Canvas { ctx, size in
                func line(_ g: [Double]) -> Path {
                    var p = Path()
                    for i in 0...60 {
                        let k = Double(i) / 60
                        let hz = 60 * pow(200, k)
                        let db = max(-10, min(10, HearBands.response(g, hz)))
                        let pt = CGPoint(x: size.width * k, y: size.height * (0.5 - db / 22))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                    return p
                }
                var zero = Path()
                zero.move(to: CGPoint(x: 0, y: size.height / 2))
                zero.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                ctx.stroke(zero, with: .color(.white.opacity(0.14)), lineWidth: 1)
                let st = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                ctx.stroke(line(c.l), with: .color(a), style: st)
                ctx.stroke(line(c.r), with: .color(b.opacity(0.85)), style: st)
            }
            HStack(spacing: 14) {
                Text(L("Bass"))
                Spacer()
                HStack(spacing: 5) { Circle().fill(a).frame(width: 7, height: 7); Text(L("Links")) }
                HStack(spacing: 5) { Circle().fill(b.opacity(0.85)).frame(width: 7, height: 7); Text(L("Rechts")) }
                Spacer()
                Text(L("Höhen"))
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.dim)
        }
    }
}

/** full screen: preparation → test → result → fine tuning with music */
struct HearingView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @StateObject private var test = HearingTest()
    @State private var device = HearRoute.current
    @State private var volume = HearRoute.volume
    @State private var profile: HearingProfile? = nil
    @State private var tuning: Tune? = nil
    @State private var pressed = false
    private let clock = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    private var volumeOk: Bool { volume >= 0.34 && volume <= 0.66 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [store.glowA.opacity(0.28), .clear], center: .center, startRadius: 10, endRadius: 420).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel(L("Schließen"))
                }
                .padding(.horizontal, 18).padding(.top, 8)
                Group {
                    if let t = tuning { tune(t) }
                    else if test.stage == .running { running }
                    else if let p = profile { result(p) }
                    else { intro }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white)
        .statusBarHidden()
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            profile = device.flatMap { store.settings.hearing[$0.id] }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            test.cancel()
            store.applyHearing()
        }
        .onReceive(clock) { _ in
            guard test.stage != .running else { return }
            let d = HearRoute.current, v = HearRoute.volume
            if d != device { device = d }
            if v != volume { volume = v }
        }
        .onChange(of: test.stage) { _, s in
            guard s == .done, let p = test.result, let d = device else { return }
            store.settings.hearing[d.id] = p
            store.settings.hearingOn = true
            profile = p
        }
    }

    // MARK: preparation

    private var intro: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "ear.badge.waveform").font(.system(size: 62, weight: .semibold)).foregroundStyle(store.accentInk)
            Text(L("Hörtest")).font(.system(size: 32, weight: .heavy))
            VStack(alignment: .leading, spacing: 16) {
                need(device != nil, device.map { L("Kopfhörer: {name}", ["name": $0.name]) } ?? L("Verbinde deine Kopfhörer"))
                need(volumeOk, volumeOk ? L("Lautstärke passt – ab jetzt nicht mehr ändern") : L("Stell die Lautstärke auf etwa die Hälfte (jetzt {n} %)", ["n": Int((volume * 100).rounded())]))
                need(nil, L("Geh in einen ruhigen Raum und schalte die Geräuschunterdrückung ein, falls deine Kopfhörer eine haben"))
                need(nil, L("Tippe, sobald du einen Ton hörst – auch wenn er ganz leise ist"))
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color.white.opacity(0.07)))
            if let t = test.problem {
                Text(t).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center).foregroundStyle(Color(rgb: [255, 150, 120]))
            }
            Spacer()
            big(L("Los geht's")) {
                store.pauseIt()
                test.start()
            }
            .disabled(device == nil || !volumeOk)
            .opacity(device == nil || !volumeOk ? 0.4 : 1)
        }
        .padding(.horizontal, 24).padding(.bottom, 24)
    }

    private func need(_ ok: Bool?, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: ok == nil ? "circle.fill" : ok == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: ok == nil ? 7 : 18, weight: .bold))
                .frame(width: 20, height: 20)
                .foregroundStyle(ok == nil ? Color.white.opacity(0.5) : ok == true ? DS.C.live : Color(rgb: [255, 170, 90]))
            Text(text).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func big(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
                .frame(maxWidth: .infinity).frame(height: 54)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(PressScale())
    }

    // MARK: the test – nothing on screen may hint at a tone

    private var running: some View {
        VStack(spacing: 26) {
            Text(test.ear == 0 ? L("Linkes Ohr") : L("Rechtes Ohr")).font(.system(size: 30, weight: .heavy))
                .contentTransition(.opacity).animation(DS.A.smooth, value: test.ear)
            ZStack {
                Circle().fill(Color.white.opacity(pressed ? 0.2 : 0.08))
                Circle().strokeBorder(store.accentInk.opacity(0.7), lineWidth: 2)
                Text(L("Tippe, sobald du\neinen Ton hörst")).font(.system(size: 20, weight: .bold)).multilineTextAlignment(.center)
            }
            .frame(width: 270, height: 270)
            .scaleEffect(pressed ? 0.95 : 1)
            .animation(DS.A.quick, value: pressed)
            ProgressView(value: test.progress).tint(store.accentInk).frame(width: 240)
            Text(L("Die Töne werden absichtlich sehr leise. Manchmal kommt auch keiner.")).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.55)).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !pressed { pressed = true; test.tap() } }
            .onEnded { _ in pressed = false })
        // a call or the home screen swallows the end of the touch
        .onChange(of: scene) { _, _ in pressed = false }
    }

    // MARK: result

    private func result(_ p: HearingProfile) -> some View {
        VStack(spacing: 20) {
            Spacer()
            Text(L("Dein Hörprofil")).font(.system(size: 30, weight: .heavy))
            Text(summary(p)).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.white.opacity(0.7)).multilineTextAlignment(.center)
            HearingCurve(profile: p, strength: store.settings.hearingStrength).frame(height: 190)
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 22).fill(Color.white.opacity(0.07)))
            if test.shaky {
                Text(L("Du hast oft getippt, als kein Ton da war. Für ein genaues Ergebnis mach den Test am besten noch einmal."))
                    .font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center).foregroundStyle(Color(rgb: [255, 170, 90]))
            }
            Spacer()
            if store.isLocal {
                big(L("Mit Musik feinabstimmen")) { startTuning(p) }
            } else {
                Text(L("Spiel einen gespeicherten Song, dann kannst du das Profil hier mit Musik feinabstimmen."))
                    .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.55)).multilineTextAlignment(.center)
            }
            HStack(spacing: 26) {
                Button(L("Test wiederholen")) { profile = nil; test.stage = .intro }
                Button(L("Fertig")) { dismiss() }
            }
            .font(.system(size: 16, weight: .semibold))
        }
        .padding(.horizontal, 24).padding(.bottom, 24)
    }

    private func summary(_ p: HearingProfile) -> String {
        let x = p.loss
        let hl = (x.l[5] + x.l[6] + x.l[7]) / 3, hr = (x.r[5] + x.r[6] + x.r[7]) / 3
        let ml = x.l.reduce(0, +) / 8, mr = x.r.reduce(0, +) / 8
        if abs(ml - mr) > 5 {
            return ml > mr ? L("Dein linkes Ohr hört etwas leiser als das rechte. Das gleicht die App jetzt aus.")
                           : L("Dein rechtes Ohr hört etwas leiser als das linke. Das gleicht die App jetzt aus.")
        }
        if max(hl, hr) > 8 { return L("Hohe Töne hörst du etwas leiser. Die App hebt sie jetzt passend an.") }
        return L("Deine Ohren hören sehr ausgeglichen. Die App macht nur kleine Anpassungen.")
    }

    // MARK: fine tuning – two versions of the same song, equally loud

    struct Tune {
        var base: HearingProfile
        var round = 0
        var flip = Bool.random()
        var second = false // which one plays
        static let steps: [Double] = [2.5, 1.5, 0.8]
        static let rounds = 6
        var treble: Bool { round >= 3 }
        /** the two candidates; which one is called A is random */
        func option(_ b: Bool) -> HearingProfile {
            var p = base
            let d = Tune.steps[round % 3] * (b != flip ? 1 : -1)
            if treble { p.treble += d } else { p.bass += d }
            return p
        }
    }

    private func startTuning(_ p: HearingProfile) {
        var b = p
        b.bass = 0; b.treble = 0
        let t = Tune(base: b)
        tuning = t
        store.previewHearing(t.option(false))
        if !store.playing { store.resume() }
    }

    private func next(_ t: Tune, _ choice: Bool?) {
        var n = t
        if let c = choice {
            n.base = t.option(c)
            n.round += 1
        } else {
            // no difference: this one is settled
            n.round = t.treble ? Tune.rounds : 3
        }
        n.flip = Bool.random()
        n.second = false
        Haptics.select()
        if n.round >= Tune.rounds {
            tuning = nil
            profile = n.base
            if let d = device { store.settings.hearing[d.id] = n.base }
            store.applyHearing()
            Haptics.success()
        } else {
            tuning = n
            store.previewHearing(n.option(false))
        }
    }

    private func tune(_ t: Tune) -> some View {
        VStack(spacing: 24) {
            Spacer()
            Text(L("Was klingt besser?")).font(.system(size: 30, weight: .heavy))
            Text(L("Wechsle zwischen A und B und wähle dann deinen Favoriten.")).font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.7)).multilineTextAlignment(.center)
            HStack(spacing: 16) { side("A", t, false); side("B", t, true) }
            ProgressView(value: Double(t.round), total: Double(Tune.rounds)).tint(store.accentInk).frame(width: 240)
            Spacer()
            big(t.second ? L("B ist besser") : L("A ist besser")) { next(t, t.second) }
            Button(L("Kein Unterschied")) { next(t, nil) }.font(.system(size: 16, weight: .semibold))
        }
        .padding(.horizontal, 24).padding(.bottom, 24)
    }

    private func side(_ name: String, _ t: Tune, _ b: Bool) -> some View {
        let on = t.second == b
        return Button {
            var n = t
            n.second = b
            tuning = n
            store.previewHearing(n.option(b))
        } label: {
            Text(name).font(.system(size: 54, weight: .heavy))
                .frame(maxWidth: .infinity).frame(height: 150)
                .background(RoundedRectangle(cornerRadius: 26).fill(Color.white.opacity(on ? 0.18 : 0.06)))
                .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(on ? store.accentInk : Color.white.opacity(0.1), lineWidth: on ? 2.5 : 1))
        }
        .buttonStyle(PressScale())
    }
}
