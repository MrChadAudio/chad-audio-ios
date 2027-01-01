import SwiftUI

/** the pages behind the settings list */
enum SettingsPage: Hashable, CaseIterable {
    case look, playback, sound, hearing, lyrics, storage, about

    var title: String {
        switch self {
        case .look: return L("Darstellung")
        case .playback: return L("Wiedergabe")
        case .sound: return L("Klang und Übergänge")
        case .hearing: return L("Hörprofil")
        case .lyrics: return L("Lyrics und Game")
        case .storage: return L("Speicher und Verlauf")
        case .about: return L("Über Chad Audio Pro")
        }
    }
    var icon: String {
        switch self {
        case .look: return "paintpalette.fill"
        case .playback: return "play.fill"
        case .sound: return "waveform"
        case .hearing: return "ear.fill"
        case .lyrics: return "quote.bubble.fill"
        case .storage: return "internaldrive.fill"
        case .about: return "info"
        }
    }
    var color: Color {
        switch self {
        case .look: return Color(rgb: [88, 86, 214])
        case .playback: return Color(rgb: [255, 55, 95])
        case .sound: return Color(rgb: [255, 149, 0])
        case .hearing: return Color(rgb: [0, 122, 255])
        case .lyrics: return Color(rgb: [48, 176, 90])
        case .storage, .about: return Color(rgb: [120, 120, 128])
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image("ChadFace").resizable().scaledToFill().frame(width: 58, height: 58).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Chad Audio Pro").font(.system(size: 20, weight: .semibold))
                        Text("Version \(appVersion)").font(.system(size: 15)).foregroundStyle(Color.dim)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text(L("Einstellungen")).font(DS.F.display).foregroundStyle(Color.ink).textCase(nil)
                    .listRowInsets(EdgeInsets(top: 12, leading: 2, bottom: 12, trailing: 0))
            }
            .listRowBackground(SettingsForm<EmptyView>.rowFill)
            links([.look, .playback])
            links([.sound, .hearing, .lyrics])
            links([.storage, .about])
        }
        .scrollContentBackground(.hidden)
        .pausesBackdrop()
        .scrollIndicators(.hidden)
    }

    private func links(_ pages: [SettingsPage]) -> some View {
        Section {
            ForEach(pages, id: \.self) { p in
                NavigationLink(value: Route.settings(p)) {
                    HStack(spacing: 14) {
                        Image(systemName: p.icon)
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.color.gradient))
                        Text(p.title).foregroundStyle(Color.ink)
                    }
                }
            }
        }
        .listRowBackground(SettingsForm<EmptyView>.rowFill)
    }
}

private var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0" }

/** the native grouped list on the background of the app */
struct SettingsForm<C: View>: View {
    static var rowFill: Color { Color.white.opacity(0.09) }
    @EnvironmentObject var store: AppStore
    @ViewBuilder var content: () -> C
    var body: some View {
        Form { Group { content() }.listRowBackground(Self.rowFill) }
            .scrollContentBackground(.hidden)
            .pausesBackdrop()
            .tint(store.accentInk)
    }
}

/** a switch in the system green (a white track would hide the white knob) that can be felt */
struct SettingSwitch: View {
    var title: String
    @Binding var on: Bool
    init(_ title: String, _ on: Binding<Bool>) { self.title = title; _on = on }
    var body: some View {
        Toggle(title, isOn: $on)
            .tint(DS.C.live)
            .onChange(of: on) { _, _ in Haptics.select() }
    }
}

/** a slider with its name and value above */
struct SettingSlider: View {
    var title: String
    var value: Binding<Double>
    var range: ClosedRange<Double>
    var step: Double
    /** one tick to feel per this much */
    var tick: Double
    var label: (Double) -> String
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(label(value.wrappedValue)).monospacedDigit().foregroundStyle(Color.dim)
            }
            Slider(value: value, in: range, step: step)
                .onChange(of: Int((value.wrappedValue / tick).rounded())) { _, _ in Haptics.tick() }
                .accessibilityLabel(title)
        }
        .padding(.vertical, 3)
    }
}

struct SettingsPageView: View {
    @EnvironmentObject var store: AppStore
    let page: SettingsPage

    var body: some View {
        SettingsForm {
            switch page {
            case .look: LookSettings()
            case .playback: PlaybackSettings()
            case .sound: SoundSettings()
            case .hearing: HearingSettings()
            case .lyrics: LyricsSettings()
            case .storage: StorageSettings()
            case .about: about
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var about: some View {
        Section {
            LabeledContent("Version", value: appVersion)
        } footer: {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Songs starten sofort über YouTube und werden im Hintergrund gespeichert; danach laufen sie über die eigene Audio-Engine mit allen Effekten. Liedtexte von lrclib.net."))
                Text(L("Mit kostenloser Apple-ID installiert: Die App muss alle 7 Tage mit Sideloadly neu installiert werden. Deine Bibliothek bleibt dabei erhalten."))
            }
        }
    }
}

private struct LookSettings: View {
    @EnvironmentObject var store: AppStore

    private var accent: Binding<String> {
        Binding(get: { store.settings.accent }, set: { v in
            Haptics.select()
            withAnimation(DS.A.smooth) { store.settings.accent = v; store.settings.design = nil }
        })
    }

    var body: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 12) {
                ForEach(DESIGNS) { d in
                    let on = store.settings.design == d.id
                    Button {
                        Haptics.select()
                        withAnimation(DS.A.smooth) { store.settings.design = on ? nil : d.id }
                    } label: { DesignSwatch(d: d, active: on) }
                    .buttonStyle(PressScale())
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text("Designs")
        } footer: {
            Text(L("Ein Design färbt die ganze App in zwei passende Farben. „Stars“: schwarzer Sternenhimmel mit Galaxie. Nochmal tippen schaltet es aus."))
        }
        Section {
            Picker(L("Akzentfarbe"), selection: accent) {
                ForEach(ACCENT_OPTIONS, id: \.self) { opt in
                    Text(opt == "auto" ? "Cover" : opt == "#ffffff" ? L("Weiß") : L("Schwarz")).tag(opt)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text(L("Akzentfarbe"))
        } footer: {
            Text(L("„Auto“ übernimmt die Farbe des aktuellen Covers."))
        }
        Section {
            Picker(L("Hintergrund"), selection: $store.settings.theme) {
                Text("Deep").tag(ThemeName.deep)
                Text("OLED").tag(ThemeName.oled)
                Text("Space").tag(ThemeName.space)
            }
            .pickerStyle(.segmented)
            .onChange(of: store.settings.theme) { _, _ in Haptics.select() }
            SettingSlider(title: L("Hintergrund-Reaktion"), value: $store.settings.bgReact, range: 0...100, step: 1, tick: 10) { "\(Int($0.rounded())) %" }
        } header: {
            Text(L("Hintergrund"))
        } footer: {
            Text(L("Wie stark das Licht im Hintergrund pulsiert, während Musik läuft. Ganz links = ruhig."))
        }
        Section {
            SettingSwitch("Low Performance Mode", $store.settings.lowPerf)
        } footer: {
            Text(L("Galaxie, Sterne und Leucht-Effekte im Hintergrund laufen mit 24 statt 60 fps – spart Akku auf älteren iPhones."))
        }
    }
}

private struct PlaybackSettings: View {
    @EnvironmentObject var store: AppStore
    @AppStorage("haptics") private var haptics = true

    var body: some View {
        Section {
            SettingSwitch(L("Autoplay – ähnliche Songs weiterspielen"), $store.settings.autoplay)
            SettingSwitch(L("Haptisches Feedback"), $haptics)
        }
        Section {
            SettingSlider(title: "Slowed", value: $store.settings.slowedRate, range: RATE_RANGE[.slowed]!, step: 0.01, tick: 0.05) { String(format: "%.2f×", $0) }
            SettingSlider(title: "Nightcore", value: $store.settings.speedRate, range: RATE_RANGE[.speed]!, step: 0.01, tick: 0.05) { String(format: "%.2f×", $0) }
        } header: {
            Text("Tempo")
        }
        Section {
            Picker(store.lang == .de ? "Sprache · Language" : "Language · Sprache", selection: $store.settings.language) {
                Text(L("Automatisch (DE/EN)")).tag(LanguageSetting.auto)
                Text("Deutsch").tag(LanguageSetting.de)
                Text("English").tag(LanguageSetting.en)
            }
            .onChange(of: store.settings.language) { _, _ in Haptics.select() }
        } footer: {
            Text(L("Automatisch: Deutsch, wenn dein iPhone auf Österreich oder Deutschland eingestellt ist, sonst Englisch. Erkannt: {lang}.",
                   ["lang": Lang.system == .de ? "Deutsch" : "English"]))
        }
    }
}

private struct SoundSettings: View {
    @EnvironmentObject var store: AppStore

    /** like the desktop's hero: lock % and a word for it */
    private var enhLockText: String {
        guard let l = store.enhLock else { return L("Analysiert") }
        return "\(l) % · " + (l >= 85 ? L("Stabil") : l >= 50 ? L("Läuft an") : L("Unsicher"))
    }

    /** dynamic or blends only; the "cut" of the first 4.0 shows as dynamic */
    private var kind: Binding<String> {
        Binding(get: { store.settings.transitionCold == "blend" ? "blend" : "mix" }, set: { store.settings.transitionCold = $0 })
    }

    var body: some View {
        Section {
            SettingSwitch(L("KI-Übergang"), $store.settings.aiTransition)
            if store.settings.aiTransition {
                Picker(L("Version"), selection: $store.settings.transitionVersion) {
                    Text("2.0").tag(2)
                    Text("3.0").tag(3)
                    Text("4.0").tag(4)
                }
                .pickerStyle(.segmented)
                .onChange(of: store.settings.transitionVersion) { _, _ in Haptics.select() }
                if store.settings.transitionVersion == 4 {
                    Picker(L("Art der Übergänge"), selection: kind) {
                        Text(L("Dynamisch")).tag("mix")
                        Text(L("Nur Blends")).tag("blend")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: store.settings.transitionCold) { _, _ in Haptics.select() }
                }
            }
        } footer: {
            if store.settings.transitionVersion == 4 {
                Text(L("Jeder Übergang fließt: Der neue Song kommt unter dem alten hoch, auf die Eins wechselt der Bass, und der alte klingt in Echo und Hall weich aus. Keine harten Schnitte.") + " " + L("Dynamisch: Passen beide Songs gut zusammen, kommt ein langer Blend, sonst eine kurze, fließende Übergabe. Oder immer nur Blends."))
            } else if store.settings.transitionVersion == 3 {
                Text(L("Transition 3.0 wie am PC: vermisst jeden Song (Takt, Downbeat, Phrasen, Gesang, Tonart) und wählt Phrasen-Blend mit Bass-Tausch, Schnitt auf die Eins mit Riser und Hall-/Delay-Fahne, Echo-Out oder Gesangs-Übergabe."))
            } else {
                Text(L("Transition 2.0 wie am PC: wählt je nach Tempo, Tonart und Lautstärke Blend, Bridge, Build oder Atmos, gleicht das Tempo in der Mitte an und tauscht den Bass auf dem Drop."))
            }
        }
        Section {
            SettingSwitch(L("Riser + Crash im Übergang"), $store.settings.riser)
        } footer: {
            Text(L("Ein Effekt steigt in der Transition an, und ein Crash schlägt genau dann ein, wenn der neue Song übernimmt."))
        }
        Section {
            SettingSwitch(L("Mixing Engine (adaptiver EQ)"), $store.settings.smartEq)
        } footer: {
            Text(L("Analysiert jeden Song und gleicht seinen Klang sanft aus – Bass, Mitten und Höhen wie gemastert, gleich laut."))
        }
        Section {
            SettingSwitch("AI Enhance", $store.settings.enhance)
            if store.settings.enhance {
                Picker(L("Modus"), selection: $store.settings.enhMode) {
                    Text("Lite").tag("realtime")
                    Text("Ultra").tag("ultra")
                }
                .pickerStyle(.segmented)
                .onChange(of: store.settings.enhMode) { _, _ in Haptics.select() }
                SettingSlider(title: L("Stärke"), value: $store.settings.enhStrength, range: 0...100, step: 1, tick: 10) { "\(Int($0.rounded())) %" }
                HStack {
                    Text(L("Sicherheit"))
                    Spacer()
                    Text(enhLockText).monospacedDigit().foregroundStyle(Color.dim)
                }
            }
        } footer: {
            Text(L("Die AI Enhancement Engine vom PC: misst jeden geladenen Song live und verbessert EQ, Resonanzen, Bass, Brillanz, Bandbreite und Stereobreite, gleich laut wie das Original. Ultra greift überall deutlich stärker ein. Max klingt noch voller, klarer und breiter und kündigt jeden Drop mit einem leichten Rauschen an. Die Mixing Engine ist dabei aus."))
        }
        Section {
            SettingSwitch("8D Audio", $store.settings.eightD)
        } footer: {
            Text(L("60 % Mix in einem großen Raum (30 % Hall). Mit mehr Hall bei Slowed + Reverb kommt kein extra Hall dazu."))
        }
        Section {
            SettingSwitch(L("Ein Player auf dem Sperrbildschirm"), $store.settings.onePlayer)
        } footer: {
            Text(L("Nur der Chad-Audio-Player mit Modus, 8D und BP – ohne Apples Player daneben. Dafür steuern AirPods und Kontrollzentrum die Musik nicht mehr, und andere Apps pausieren sie nicht."))
        }
        Section {
            SettingSwitch("BP", $store.settings.distortion)
        } footer: {
            Text(L("Harte TikTok-Verzerrung (wie in Speed-up-Edits). Im Player schaltet der Knopf rechts neben 8D sie an und aus."))
        }
        Section {
            SettingSlider(title: L("Hall bei Slowed"), value: $store.settings.reverb, range: 0...0.6, step: 0.01, tick: 0.05) { "\(Int(($0 * 100).rounded())) %" }
        } footer: {
            Text(L("Effekte, 8D und Übergänge wirken auf gespeicherte Songs. Jeder Song wird beim ersten Abspielen automatisch gespeichert und wechselt dann sekundengenau auf die Datei."))
        }
    }
}

private struct LyricsSettings: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Section {
            SettingSwitch(L("Kino-Modus"), $store.settings.lyricsCinema)
        } header: {
            Text("Lyrics")
        } footer: {
            Text(L("Live-Lyrics im Vollbild: Cover als Hintergrund, Sternenstaub und jedes Wort leuchtet auf, sobald es gesungen wird. Öffnen über den Kino-Knopf im Lyrics-Tab."))
        }
        Section {
            Picker(L("Lyrics-Game"), selection: $store.settings.gameMode) {
                Text(L("Klassisch")).tag("classic")
                Text(L("Tasten")).tag("keys")
                Text(L("Takt (Test)")).tag("beat")
                Text("Tiles").tag("tiles")
            }
            .pickerStyle(.segmented)
            .onChange(of: store.settings.gameMode) { _, _ in Haptics.select() }
            if store.settings.gameMode == "beat" || store.settings.gameMode == "tiles" {
                Stepper(value: $store.settings.gameOffset, in: -200...300, step: 10) {
                    LabeledContent(L("Timing"), value: "\(store.settings.gameOffset) ms")
                }
            }
        } header: {
            Text(L("Lyrics-Game"))
        } footer: {
            Text(store.settings.gameMode == "tiles"
                 ? L("Tiles: Kacheln fallen im Takt des Songs auf vier Spuren, nie zweimal hintereinander auf dieselbe. Tippe jede genau auf der Linie, halte die langen, tipp nie in eine leere Spur. Geht mit gespeicherten Songs.")
                 : store.settings.gameMode == "beat"
                 ? L("Takt: Du spielst die Drums des Songs mit, beim Drop mit beiden Daumen. Geht mit gespeicherten Songs. Kommen die Kästchen zu früh an, stell das Timing höher, kommen sie zu spät, niedriger.")
                 : store.settings.gameMode == "keys"
                 ? L("Tasten: Die Wörter fallen auf vier Tasten. Tippe, halte oder wische genau dann, wenn ein Wort seine Taste erreicht. Lange Serien bringen mehr Punkte.")
                 : L("Klassisch: Tippe jedes Wort genau dann, wenn es gesungen wird."))
        }
    }
}

private struct StorageSettings: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var dl = Downloads.shared
    @State private var manage = false

    var body: some View {
        let searched = store.searchedSaved
        let size = ByteCountFormatter.string(fromByteCount: Int64(searched.reduce(0) { $0 + $1.bytes }), countStyle: .file)
        Section {
            LabeledContent(L("Gespeicherte Songs"), value: "\(dl.done.count) · \(ByteCountFormatter.string(fromByteCount: Int64(dl.totalBytes), countStyle: .file))")
            Button(L("Songs einzeln löschen")) { Haptics.touch(); manage = true }
                .disabled(dl.done.isEmpty)
                .sheet(isPresented: $manage) {
                    DownloadManagerView()
                        .environmentObject(store)
                        .presentationDetents([.large])
                        .sheetGlass()
                }
        } footer: {
            if !dl.progress.isEmpty { Text(L("{n} werden gerade geladen …", ["n": dl.progress.count])) }
        }
        Section {
            SettingSwitch(L("Gesuchte Songs nach 12 Stunden löschen"), $store.settings.autoCleanSearched)
                .onChange(of: store.settings.autoCleanSearched) { _, on in if on { store.cleanSearched() } }
            Button(role: .destructive) {
                store.confirm = ConfirmState(title: L("Alle gesuchten Songs löschen?"),
                                             text: L("{n} Songs werden entfernt, {size} werden frei. Songs aus Playlists und Favoriten bleiben gespeichert.", ["n": searched.count, "size": size]),
                                             confirm: L("Löschen"), danger: true) {
                    store.deleteSearched()
                }
            } label: {
                HStack {
                    Text(L("Alle gesuchten Songs löschen"))
                    Spacer()
                    Text(searched.isEmpty ? "0 MB" : size).monospacedDigit().foregroundStyle(Color.dim)
                }
            }
            .disabled(searched.isEmpty)
        } footer: {
            Text(L("Songs aus Playlists und Favoriten bleiben immer gespeichert."))
        }
        Section {
            Button(L("Gespeicherte Songs löschen"), role: .destructive) {
                store.confirm = ConfirmState(title: L("Gespeicherte Songs löschen?"),
                                             text: L("Alle gespeicherten Audiodateien werden entfernt. Deine Playlists bleiben, die Songs werden beim nächsten Abspielen neu geladen."),
                                             confirm: L("Löschen"), danger: true) {
                    Downloads.shared.removeAll(except: store.isLocal ? store.current?.id : nil)
                }
            }
            .disabled(dl.done.isEmpty)
        }
        Section {
            LabeledContent(L("Lieblingssongs"), value: "\(store.favorites.count)")
            LabeledContent("Playlists", value: "\(store.playlists.count)")
            LabeledContent(L("Verlauf"), value: "\(store.history.count)")
        } header: {
            Text(L("Bibliothek"))
        }
        Section {
            Button(L("Suchverlauf löschen"), role: .destructive) { store.recentSearches = [] }
                .disabled(store.recentSearches.isEmpty)
            Button(L("Verlauf löschen"), role: .destructive) {
                store.confirm = ConfirmState(title: L("Verlauf löschen?"), text: L("Dein gesamter Hörverlauf wird entfernt."), confirm: L("Löschen"), danger: true) {
                    store.clearHistory()
                }
            }
            .disabled(store.history.isEmpty)
        }
    }
}
