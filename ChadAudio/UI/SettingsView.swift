import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @AppStorage("haptics") private var haptics = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageTitle(title: L("Einstellungen")).padding(.top, 12)

                group(L("Darstellung"), icon: "paintpalette.fill") {
                    row(L("Hintergrund")) {
                        Picker("", selection: $store.settings.theme) {
                            Text("Deep").tag(ThemeName.deep)
                            Text("OLED").tag(ThemeName.oled)
                            Text("Space").tag(ThemeName.space)
                        }
                        .pickerStyle(.segmented)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Designs").font(.subheadline.weight(.semibold))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                            ForEach(DESIGNS) { d in
                                let on = store.settings.design == d.id
                                Button {
                                    Haptics.select()
                                    withAnimation(DS.A.smooth) { store.settings.design = on ? nil : d.id }
                                } label: { DesignSwatch(d: d, active: on) }
                                .buttonStyle(PressScale())
                            }
                        }
                        Text(L("Ein Design färbt die ganze App in zwei passende Farben. „Stars“: schwarzer Sternenhimmel mit Galaxie. Nochmal tippen schaltet es aus."))
                            .font(.caption).foregroundStyle(Color.dim)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Akzentfarbe")).font(.subheadline.weight(.semibold))
                        HStack(spacing: 10) {
                            ForEach(ACCENT_OPTIONS, id: \.self) { opt in
                                let on = store.settings.accent == opt
                                Button { withAnimation(DS.A.smooth) { store.settings.accent = opt; store.settings.design = nil } } label: {
                                    HStack(spacing: 8) {
                                        if opt == "auto" {
                                            Circle().fill(AngularGradient(colors: [Color(hex: "#8a9aff"), Color(hex: "#be8cff"), Color(hex: "#ff7a9a"), Color(hex: "#ffc46b"), Color(hex: "#6bffc4"), Color(hex: "#8a9aff")], center: .center))
                                                .frame(width: 18, height: 18)
                                                .overlay(Image(systemName: "photo").font(.system(size: 8, weight: .bold)).foregroundStyle(.white))
                                        } else {
                                            Circle().fill(Color(hex: opt)).frame(width: 18, height: 18)
                                                .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1))
                                        }
                                        Text(opt == "auto" ? "Cover" : opt == "#ffffff" ? L("Weiß") : L("Schwarz"))
                                            .font(.system(size: 14, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity).frame(height: 40)
                                    .glass(20, strong: on)
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(on ? 0.85 : 0), lineWidth: 1.2))
                                }
                                .buttonStyle(PressScale())
                            }
                        }
                        Text(L("„Auto“ übernimmt die Farbe des aktuellen Covers.")).font(.caption).foregroundStyle(Color.dim)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L("Hintergrund-Reaktion")).font(.subheadline)
                            Spacer()
                            Text("\(Int(store.settings.bgReact.rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
                        }
                        Slider(value: $store.settings.bgReact, in: 0...100, step: 1)
                            .onChange(of: Int(store.settings.bgReact / 10)) { _, _ in Haptics.tick() }
                        Text(L("Wie stark das Licht im Hintergrund pulsiert, während Musik läuft. Ganz links = ruhig.")).font(.caption).foregroundStyle(Color.dim)
                    }
                    Toggle("Low Performance Mode", isOn: $store.settings.lowPerf)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.lowPerf) { _, _ in Haptics.select() }
                    Text(L("Galaxie, Sterne und Leucht-Effekte im Hintergrund laufen mit 24 statt 60 fps – spart Akku auf älteren iPhones."))
                        .font(.caption).foregroundStyle(Color.dim)
                }

                group(store.lang == .de ? "Sprache · Language" : "Language · Sprache", icon: "globe") {
                    Picker("", selection: $store.settings.language) {
                        Text(L("Automatisch (DE/EN)")).tag(LanguageSetting.auto)
                        Text("Deutsch").tag(LanguageSetting.de)
                        Text("English").tag(LanguageSetting.en)
                    }
                    .pickerStyle(.segmented)
                    Text(L("Automatisch: Deutsch, wenn dein iPhone auf Österreich oder Deutschland eingestellt ist, sonst Englisch. Erkannt: {lang}.",
                           ["lang": Lang.system == .de ? "Deutsch" : "English"]))
                        .font(.caption).foregroundStyle(Color.dim)
                }

                group(L("Wiedergabe"), icon: "play.circle.fill") {
                    Toggle(L("Autoplay – ähnliche Songs weiterspielen"), isOn: $store.settings.autoplay)
                        // a white switch track would hide the white knob
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                    Toggle(L("Haptisches Feedback"), isOn: $haptics)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: haptics) { _, on in if on { Haptics.tap() } }
                        .onChange(of: store.settings.autoplay) { _, _ in Haptics.select() }
                        .onChange(of: store.settings.theme) { _, _ in Haptics.select() }
                        .onChange(of: store.settings.language) { _, _ in Haptics.select() }
                    rateSlider(L("Tempo Slowed"), value: $store.settings.slowedRate, range: RATE_RANGE[.slowed]!)
                    rateSlider(L("Tempo Nightcore"), value: $store.settings.speedRate, range: RATE_RANGE[.speed]!)
                }

                group("Pro Sound", icon: "waveform") {
                    Toggle(L("KI-Übergang"), isOn: $store.settings.aiTransition)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.aiTransition) { _, _ in Haptics.select() }
                    Text(L("Transition 2.0 wie am PC: wählt je nach Tempo, Tonart und Lautstärke Blend, Bridge, Build oder Atmos, gleicht das Tempo in der Mitte an und tauscht den Bass auf dem Drop."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Toggle(L("Riser im Übergang"), isOn: $store.settings.riser)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.riser) { _, _ in Haptics.select() }
                    Text(L("Ein Effekt steigt in der Transition an und hört genau dann auf, wenn der neue Song übernimmt."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Toggle(L("Mixing Engine (adaptiver EQ)"), isOn: $store.settings.smartEq)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.smartEq) { _, _ in Haptics.select() }
                    Text(L("Analysiert jeden Song und gleicht seinen Klang sanft aus – Bass, Mitten und Höhen wie gemastert, gleich laut."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Toggle("8D Audio", isOn: $store.settings.eightD)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.eightD) { _, _ in Haptics.select() }
                    Text(L("60 % Mix in einem großen Raum (30 % Hall). Mit mehr Hall bei Slowed + Reverb kommt kein extra Hall dazu."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Toggle("BP", isOn: $store.settings.distortion)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.distortion) { _, _ in Haptics.select() }
                    Text(L("Harte TikTok-Verzerrung (wie in Speed-up-Edits). Im Player schaltet der Knopf rechts neben 8D sie an und aus."))
                        .font(.caption).foregroundStyle(Color.dim)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L("Hall bei Slowed")).font(.subheadline)
                            Spacer()
                            Text("\(Int((store.settings.reverb * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
                        }
                        Slider(value: $store.settings.reverb, in: 0...0.6, step: 0.01)
                            .onChange(of: Int(store.settings.reverb * 20)) { _, _ in Haptics.tick() }
                    }
                    Text(L("Effekte, 8D und Übergänge wirken auf gespeicherte Songs. Jeder Song wird beim ersten Abspielen automatisch gespeichert und wechselt dann sekundengenau auf die Datei."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Toggle(L("Gesuchte Songs nach 12 Stunden löschen"), isOn: $store.settings.autoCleanSearched)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.autoCleanSearched) { _, on in
                            Haptics.select()
                            if on { store.cleanSearched() }
                        }
                    Text(L("Songs aus Playlists und Favoriten bleiben immer gespeichert."))
                        .font(.caption).foregroundStyle(Color.dim)
                    StorageRow()
                }

                group(L("Hörprofil"), icon: "ear.fill") { HearingSettings() }

                group("Lyrics", icon: "quote.bubble.fill") {
                    Toggle(L("Kino-Modus"), isOn: $store.settings.lyricsCinema)
                        .tint(store.colorful ? store.accentInk : Color(white: 0.42))
                        .onChange(of: store.settings.lyricsCinema) { _, _ in Haptics.select() }
                    Text(L("Live-Lyrics im Vollbild: Cover als Hintergrund, Sternenstaub und jedes Wort leuchtet auf, sobald es gesungen wird. Öffnen über den Kino-Knopf im Lyrics-Tab."))
                        .font(.caption).foregroundStyle(Color.dim)
                }

                group(L("Lyrics-Game"), icon: "gamecontroller.fill") {
                    Picker("", selection: $store.settings.gameMode) {
                        Text(L("Klassisch")).tag("classic")
                        Text(L("Tasten")).tag("keys")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: store.settings.gameMode) { _, _ in Haptics.select() }
                    Text(store.settings.gameMode == "keys"
                         ? L("Tasten: Unten liegen vier Tasten. Die Wörter fallen auf vier unsichtbaren Bahnen herunter – tippe die Taste genau dann, wenn das Wort sie erreicht.")
                         : L("Klassisch: Tippe jedes Wort genau dann, wenn es gesungen wird."))
                        .font(.caption).foregroundStyle(Color.dim)
                }

                group(L("Bibliothek"), icon: "books.vertical.fill") {
                    infoRow(L("Lieblingssongs"), "\(store.favorites.count)")
                    infoRow("Playlists", "\(store.playlists.count)")
                    infoRow(L("Verlauf"), "\(store.history.count)")
                    HStack {
                        Button(L("Verlauf löschen"), role: .destructive) {
                            store.confirm = ConfirmState(title: L("Verlauf löschen?"), text: L("Dein gesamter Hörverlauf wird entfernt."), confirm: L("Löschen"), danger: true) {
                                store.clearHistory()
                            }
                        }
                        Spacer()
                        Button(L("Suchverlauf löschen")) { store.recentSearches = [] }
                    }
                    .font(.subheadline.weight(.semibold))
                }

                group(L("Über Chad Audio Pro"), icon: "info.circle.fill") {
                    HStack(spacing: 14) {
                        Image("ChadFace").resizable().scaledToFill().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Chad Audio Pro for iPhone").font(.headline)
                            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                                .font(.caption).foregroundStyle(Color.dim)
                        }
                    }
                    Text(L("Songs starten sofort über YouTube und werden im Hintergrund gespeichert; danach laufen sie über die eigene Audio-Engine mit allen Effekten. Liedtexte von lrclib.net."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Text(L("Mit kostenloser Apple-ID installiert: Die App muss alle 7 Tage mit Sideloadly neu installiert werden. Deine Bibliothek bleibt dabei erhalten."))
                        .font(.caption).foregroundStyle(Color.dim)
                }

                BottomSpacer()
            }
        }
        .pausesBackdrop()
        .scrollIndicators(.hidden)
        .tint(store.accentInk)
    }

    private struct StorageRow: View {
        @EnvironmentObject var store: AppStore
        @ObservedObject private var dl = Downloads.shared
        @State private var manage = false
        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("Gespeicherte Songs")).font(.subheadline)
                    Spacer()
                    Text("\(dl.done.count) · \(ByteCountFormatter.string(fromByteCount: Int64(dl.totalBytes), countStyle: .file))")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
                }
                if !dl.progress.isEmpty {
                    Text(L("{n} werden gerade geladen …", ["n": dl.progress.count])).font(.caption).foregroundStyle(Color.dim)
                }
                Button { Haptics.touch(); manage = true } label: {
                    Label(L("Songs einzeln löschen"), systemImage: "magnifyingglass")
                }
                .font(.subheadline.weight(.semibold))
                .disabled(dl.done.isEmpty)
                .sheet(isPresented: $manage) {
                    DownloadManagerView()
                        .environmentObject(store)
                        .presentationDetents([.large])
                        .sheetGlass()
                }
                let searched = store.searchedSaved
                let size = ByteCountFormatter.string(fromByteCount: Int64(searched.reduce(0) { $0 + $1.bytes }), countStyle: .file)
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
                    .contentShape(Rectangle())
                }
                .font(.subheadline.weight(.semibold))
                .disabled(searched.isEmpty)
                Button(L("Gespeicherte Songs löschen"), role: .destructive) {
                    store.confirm = ConfirmState(title: L("Gespeicherte Songs löschen?"),
                                                 text: L("Alle gespeicherten Audiodateien werden entfernt. Deine Playlists bleiben, die Songs werden beim nächsten Abspielen neu geladen."),
                                                 confirm: L("Löschen"), danger: true) {
                        Downloads.shared.removeAll(except: store.isLocal ? store.current?.id : nil)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .disabled(dl.done.isEmpty)
            }
        }
    }

    private func group<C: View>(_ title: String, icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(store.accentInk)
                Text(title).font(.system(size: 13, weight: .bold)).textCase(.uppercase).tracking(1).foregroundStyle(Color.dim)
            }
            VStack(alignment: .leading, spacing: 16) { content() }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glass(20)
        }
        .padding(.horizontal, 18)
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
        }
    }

    private func rateSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(String(format: "%.2f×", value.wrappedValue)).font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
            }
            Slider(value: value, in: range, step: 0.01)
                .onChange(of: Int((value.wrappedValue * 20).rounded())) { _, _ in Haptics.tick() } // tick every 0.05×
        }
    }
}
