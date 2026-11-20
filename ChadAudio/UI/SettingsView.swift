import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore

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
                            Button { store.settings.accent = "auto" } label: {
                                Text("Auto").font(.system(size: 12, weight: .bold))
                                    .frame(width: 44, height: 30)
                                    .background(Capsule().fill(AngularGradient(colors: [.pink, .purple, .blue, .cyan, .green, .yellow, .orange, .pink], center: .center)))
                                    .overlay(Capsule().strokeBorder(.white, lineWidth: store.settings.accent == "auto" ? 2 : 0))
                            }
                            ForEach(ACCENT_SWATCHES, id: \.self) { hex in
                                Button { store.settings.accent = hex } label: {
                                    Circle().fill(Color(hex: hex)).frame(width: 28, height: 28)
                                        .overlay(Circle().strokeBorder(.white, lineWidth: store.settings.accent == hex ? 2.5 : 0))
                                }
                            }
                        }
                        .buttonStyle(.plain)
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
                    Toggle(L("Video im Player anzeigen"), isOn: $store.settings.showVideo)
                    rateSlider(L("Tempo Slowed + Reverb"), value: $store.settings.slowedRate, range: RATE_RANGE[.slowed]!)
                    rateSlider(L("Tempo Speed Up"), value: $store.settings.speedRate, range: RATE_RANGE[.speed]!)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L("Hall bei Slowed + Reverb")).font(.subheadline)
                            Spacer()
                            Text("\(Int((store.settings.reverb * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(Color.dim)
                        }
                        Slider(value: $store.settings.reverb, in: 0...0.6, step: 0.01)
                        Text(L("0 % schaltet den Hall aus. Falls die Musik im Hintergrund stoppt, Hall auf 0 % stellen."))
                            .font(.caption).foregroundStyle(Color.dim)
                    }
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
        .tint(store.accentColor)
    }

    private func group<C: View>(_ title: String, icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(store.accentColor)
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
        }
    }
}
