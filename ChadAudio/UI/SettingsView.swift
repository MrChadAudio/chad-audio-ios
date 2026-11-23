import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @AppStorage("haptics") private var haptics = true
    @AppStorage("diagDesktopUA") private var desktopUA = false
    @AppStorage("expReverb") private var expReverb = false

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
                        Text(L("Akzentfarbe")).font(.subheadline.weight(.semibold))
                        HStack(spacing: 10) {
                            ForEach(ACCENT_OPTIONS, id: \.self) { opt in
                                let on = store.settings.accent == opt
                                Button { withAnimation(DS.A.smooth) { store.settings.accent = opt } } label: {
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
                        .tint(store.settings.accent == "auto" ? store.accentInk : Color(white: 0.42))
                    Toggle(L("Haptisches Feedback"), isOn: $haptics)
                        .tint(store.settings.accent == "auto" ? store.accentInk : Color(white: 0.42))
                        .onChange(of: haptics) { _, on in if on { Haptics.tap() } }
                        .onChange(of: store.settings.autoplay) { _, _ in Haptics.select() }
                        .onChange(of: store.settings.theme) { _, _ in Haptics.select() }
                        .onChange(of: store.settings.language) { _, _ in Haptics.select() }
                    rateSlider(L("Tempo Slowed"), value: $store.settings.slowedRate, range: RATE_RANGE[.slowed]!)
                    rateSlider(L("Tempo Speed Up"), value: $store.settings.speedRate, range: RATE_RANGE[.speed]!)
                }

                group("Reverb-Test", icon: "waveform.badge.magnifyingglass") {
                    Text("Prüft, ob iOS echten Hall auf das YouTube-Audio erlaubt. Starte einen Song, dann „Test starten“. Achtung: Wenn kein Signal da ist, wird der Song stumm – einfach den nächsten Song starten.")
                        .font(.caption).foregroundStyle(Color.dim)
                    Toggle("Desktop-Modus (Test)", isOn: $desktopUA)
                        .tint(Color(white: 0.42))
                        .onChange(of: desktopUA) { _, _ in store.engine.reloadPlayer() }
                    Button {
                        Haptics.tap(); store.runDiagnostics()
                    } label: {
                        HStack {
                            if store.diagRunning { ProgressView().tint(.white) }
                            Text(store.diagRunning ? "Messe …" : "Test starten").font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .glass(20, strong: true)
                    }
                    .buttonStyle(PressScale())
                    .disabled(store.diagRunning)
                    if !store.diagResult.isEmpty {
                        Text(store.diagResult).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Toggle("Echter Reverb bei Slowed (experimentell)", isOn: $expReverb)
                        .tint(Color(white: 0.42))
                        .onChange(of: expReverb) { _, _ in store.engine.setFx(store.fxConfig) }
                    Text("Nur einschalten, wenn der Test ✅ zeigt. Im Hintergrund kann iOS den Hall-Ton anhalten.")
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

                group(L("Über Chad Audio"), icon: "info.circle.fill") {
                    HStack(spacing: 14) {
                        Image("ChadFace").resizable().scaledToFill().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Chad Audio for iPhone").font(.headline)
                            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                                .font(.caption).foregroundStyle(Color.dim)
                        }
                    }
                    Text(L("Musik über den offiziellen YouTube-Player. Liedtexte von lrclib.net."))
                        .font(.caption).foregroundStyle(Color.dim)
                    Text(L("Mit kostenloser Apple-ID installiert: Die App muss alle 7 Tage mit Sideloadly neu installiert werden. Deine Bibliothek bleibt dabei erhalten."))
                        .font(.caption).foregroundStyle(Color.dim)
                }

                BottomSpacer()
            }
        }
        .scrollIndicators(.hidden)
        .tint(store.accentInk)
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
