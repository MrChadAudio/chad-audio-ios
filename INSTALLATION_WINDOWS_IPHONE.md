# Chad Audio auf dem iPhone installieren – nur mit Windows, ohne Mac, kostenlos

Diese Anleitung bringt die native iPhone-Version von Chad Audio (Swift/SwiftUI) auf dein eigenes iPhone.
Du brauchst **keinen Mac** und **keine bezahlte Apple-Developer-Mitgliedschaft**.

Ablauf in einem Satz: Ein kostenloser Mac in der Cloud (GitHub Actions) baut aus dem Ordner `Ios Build`
eine `.ipa`-Datei. **Sideloadly** auf deinem Windows-PC installiert sie mit deiner normalen Apple-ID auf dem iPhone.

---

## Was kostet was? (geprüft im November 2026)

| Baustein | Kosten | Hinweis |
|---|---|---|
| GitHub-Konto + GitHub Actions | 0 € | **Öffentliches** Repository: Mac-Builds sind gratis. **Privates** Repository: 2.000 Freiminuten im Monat, Mac-Minuten zählen aber 10-fach, also etwa 200 echte Mac-Minuten. Ein Build dauert ca. 5–10 Minuten, das reicht also für 20+ Builds im Monat. |
| Sideloadly (Windows) | 0 € | Signiert die App mit deiner eigenen Apple-ID. |
| Apple-ID (kostenlos) | 0 € | Einschränkungen siehe unten (7 Tage, max. 3 Apps). |
| Apple Developer Program | **nicht nötig** | Würde 99 $/Jahr kosten. Damit wären die Apps 1 Jahr gültig statt 7 Tage. |

**Warum nicht Expo EAS Build?** Das habe ich geprüft:
- EAS Build ist für Expo- bzw. React-Native-Projekte gemacht. Unsere iPhone-App ist native Swift/SwiftUI-Code.
- EAS signiert iPhone-Builds über ein Apple-Developer-Konto (bezahlt).
- Ein offiziell dokumentierter Weg zu einer unsignierten IPA für Sideloadly existiert nicht.
- Der Gratis-Plan hat zusätzlich nur 15 iOS-Builds pro Monat.

GitHub Actions ist für unseren Fall der direkte, kostenlose Weg. Er ist im Projekt schon fertig eingerichtet (`.github/workflows/build-ipa.yml`).

**Ehrlicher Hinweis:** Der Code wurde bis jetzt **noch nie kompiliert**, denn ohne Mac geht das nur in der Cloud. Beim ersten Build können Compilerfehler auftauchen. Die behebe ich dann anhand des Build-Protokolls (siehe Schritt 3).

---

## Einschränkungen mit kostenloser Apple-ID

- Die App läuft **7 Tage**. Danach startet sie nicht mehr und muss mit Sideloadly neu installiert werden.
  Deine Bibliothek (Favoriten, Playlists, Verlauf) **bleibt erhalten**, wenn du über die bestehende App drüber installierst. Vorher also **nicht löschen**.
- Höchstens **3 selbst installierte Apps** gleichzeitig pro Apple-ID.
- Höchstens **10 neue App-IDs pro 7 Tage**. Das ist kein Problem, solange du immer dieselbe App neu installierst.
- Tipp: Du kannst für Sideloadly eine **zweite, extra angelegte Apple-ID** verwenden.

---

## Schritt 1 – Einmalig: Programme auf dem PC installieren

1. **iTunes für Windows**, und zwar die Version **direkt von apple.com**, *nicht* die aus dem Microsoft Store:
   https://www.apple.com/itunes/download/win64
2. **iCloud für Windows**, ebenfalls die Version von apple.com, falls Sideloadly danach fragt.
3. **Sideloadly**: https://sideloadly.io
   - Prüfe auf der Seite, ob deine iOS-Version unterstützt wird (Einstellungen → Allgemein → Info → iOS-Version).
4. **GitHub Desktop**: https://desktop.github.com. Damit lädst du den Ordner ohne Kommandozeile hoch.
5. Ein kostenloses **GitHub-Konto**: https://github.com/signup

## Schritt 2 – Den Ordner `Ios Build` zu GitHub hochladen

1. GitHub Desktop öffnen → mit deinem GitHub-Konto anmelden.
2. **File → Add local repository…** → Ordner wählen:
   `C:\Users\gtitg\OneDrive\Desktop\claude\Music Player\Ios Build`
3. GitHub Desktop meldet „This directory does not appear to be a Git repository“ → **create a repository** klicken.
   - Name z. B. `chad-audio-ios`
   - Branch muss **main** heißen (Standard).
   - **Create repository** klicken.
   - Dabei entsteht nur ein unsichtbarer `.git`-Ordner *innerhalb* von `Ios Build`. Die PC-App wird nicht berührt.
4. **Publish repository** klicken.
   - Option **„Keep this code private“**: angehakt = privat (ca. 200 Mac-Minuten/Monat gratis), nicht angehakt = öffentlich (unbegrenzt gratis, aber jeder kann den Code sehen).
5. Fertig. Der Upload startet automatisch den ersten Cloud-Build.

> Später, nach Änderungen: GitHub Desktop zeigt die geänderten Dateien → unten links kurze Beschreibung eintippen →
> **Commit to main** → **Push origin**. Jeder Push baut automatisch eine neue IPA.

## Schritt 3 – IPA herunterladen

1. Auf github.com dein Repository öffnen → Reiter **Actions**.
2. Den obersten Lauf **„Build IPA“** anklicken und warten, bis er grün ✔ ist (ca. 5–10 Minuten).
3. Unten unter **Artifacts** auf **ChadAudio-ipa** klicken. Du bekommst eine ZIP-Datei.
4. Die ZIP entpacken. Darin liegt **`ChadAudio.ipa`**.

**Wenn der Lauf rot ✘ ist:** Das sind Compilerfehler im Code.
- Lade unter *Artifacts* **build-log** herunter und gib mir die Datei, oder kopiere mir den Inhalt des roten Schritts „Show compiler errors“.
- Ich korrigiere den Code im Ordner `Ios Build`. Danach in GitHub Desktop **Commit** + **Push**, und der nächste Build startet.
- Schneller geht es, wenn du *Git* und die *GitHub CLI* installierst und dich einmal anmeldest (`gh auth login`). Dann kann ich hochladen und die Fehlerprotokolle selbst lesen, und du musst nichts hin und her kopieren.

## Schritt 4 – Mit Sideloadly auf das iPhone installieren

1. iPhone per **USB-Kabel** an den PC anschließen, entsperren und bei „Diesem Computer vertrauen?“ **Vertrauen** tippen.
2. **Sideloadly** starten. Oben sollte dein iPhone erscheinen.
3. Die Datei **`ChadAudio.ipa`** in das Sideloadly-Fenster ziehen (oder auf das IPA-Symbol klicken).
4. Bei **Apple account** deine Apple-ID eintragen → **Start**.
   - Sideloadly fragt nach deinem Apple-ID-Passwort und ggf. dem Bestätigungscode. Das gibst **du selbst** in Sideloadly ein. Die Daten gehen an Apple und stehen **nirgends im Projekt**.
5. Warten, bis „Done“ erscheint.

## Schritt 5 – Auf dem iPhone freigeben (einmalig)

1. **Entwicklermodus** einschalten. Ab iOS 16 ist das Pflicht.
   - Öffne Einstellungen → Datenschutz & Sicherheit → **Entwicklermodus** → einschalten → iPhone startet neu → „Einschalten“ bestätigen.
   - Der Punkt erscheint erst, nachdem Sideloadly einmal eine App installiert hat.
2. **Entwickler vertrauen**:
   - Öffne Einstellungen → Allgemein → **VPN und Geräteverwaltung**.
   - Tippe unter „Entwickler-App“ auf deine Apple-ID → **Vertrauen**.
3. **Chad Audio** auf dem Homescreen starten. 🎧

## Alle 7 Tage: neu signieren

Die App startet nicht mehr? Dann iPhone anschließen → Sideloadly → **dieselbe `ChadAudio.ipa`** → Start.
Die App wird ersetzt, deine Daten bleiben. Sideloadly kann das auch automatisch über WLAN erledigen („Auto Refresh“, siehe Sideloadly-Einstellungen; der PC muss dafür laufen).

---

## Was die iPhone-Version kann

- Suche nach Songs, Künstlern und Playlists, mit Suchvorschlägen. YouTube-Links (Video oder Playlist) kannst du einfügen.
- Home mit „Für dich“, „Zuletzt gespielt“, Lieblingssongs, Trending, Charts & Playlists und deinen Playlists.
- Discover mit denselben 20 Genres wie am PC.
- Künstlerseiten und YouTube-Playlists. YouTube-Playlists kannst du als eigene Playlist speichern.
- Bibliothek mit Favoriten, eigenen Playlists (erstellen, umbenennen, sortieren, löschen) und Verlauf.
- Die drei Modi **Normal**, **Slowed + Reverb** (Hall) und **Speed Up**, mit Tempo-Reglern wie am PC.
- Player-Bildschirm mit Video oder Cover, Mini-Player, Warteschlange (sortieren, löschen), Shuffle, Repeat und Autoplay mit ähnlichen Songs.
- Synchronisierte Lyrics (lrclib.net), AirPlay und Teilen.
- Steuerung über Sperrbildschirm und Kontrollzentrum, inklusive Kopfhörer-Tasten.
- Themes Deep, OLED und Space, Akzentfarbe aus dem Cover, „Liquid Glass“-Optik.
- **Deutsch/Englisch**:
  - Automatisch Deutsch, wenn die Region des iPhones Österreich oder Deutschland ist, sonst Englisch.
  - Umschaltbar unter Einstellungen → Sprache.

## Was (noch) nicht übernommen wurde

- **Crossfade / KI-Übergänge (Beat-Mix)** und der **adaptive EQ**: Am PC laufen dafür zwei YouTube-Player gleichzeitig mit eigener Audio-Analyse. Auf dem iPhone ist das mit dem eingebetteten YouTube-Player nicht zuverlässig möglich.
- **Mini-Fenster, Tray-Symbol, Autostart, Tastenkürzel**: Das sind Windows-Funktionen, die es auf dem iPhone nicht gibt. Ersatz sind Mini-Player, Sperrbildschirm und Kontrollzentrum.
- **Sidebar, rechtes Panel, Fenstersteuerung**: Auf dem iPhone-Bildschirm ist dafür kein Platz. Das Layout ist so übertragen:
  - Die Sidebar wird zur Tab-Leiste.
  - Der untere Player sitzt über der Tab-Leiste.
  - Das Now-Playing-Panel ist der Player-Bildschirm mit den Tabs Jetzt läuft / Warteschlange / Lyrics.
- **AI Transition** und eine **audio-reaktive Visualisierung**: Beides braucht direkten Zugriff auf den Ton, den der eingebettete YouTube-Player nicht zulässt. Deshalb gibt es dafür keine Schaltflächen, also keine Attrappen. Die kleinen Balken neben „Wird abgespielt“ sind nur eine Wiedergabe-Anzeige.
- **Lautstärke**: Der Regler im Player steuert die echte iPhone-Medienlautstärke. Einen eigenen App-Regler erlaubt iOS nicht.

## Bekannte Risiken, erst am iPhone prüfbar

- **Musik im Hintergrund / bei gesperrtem Bildschirm**:
  - iOS pausiert Web-Videos, sobald eine App in den Hintergrund geht.
  - Die App verhindert das auf zwei Wegen: Sie meldet dem YouTube-Player immer „sichtbar“, und sie startet die Wiedergabe nach dem Wechsel sofort wieder.
  - Ob das auf deinem iOS zuverlässig klappt, zeigt erst der Test. Falls die Musik im Slowed-Modus im Hintergrund stoppt, stell in den Einstellungen den Hall auf 0 %.
- **Werbung**: Kommt doch eine Anzeige durch, wird sie wie am PC stumm geschaltet und übersprungen.
- **Nutzungsbedingungen**: Die App nutzt YouTube-Inhalte und ist nur für den privaten Gebrauch gedacht. In den App Store kann sie nicht.

---

## Projektaufbau (für Entwickler)

```
Ios Build/
├─ project.yml                     XcodeGen-Beschreibung (das .xcodeproj wird in der Cloud erzeugt)
├─ Support/Info.plist              App-Name, Hintergrund-Audio, Hochformat
├─ .github/workflows/build-ipa.yml Cloud-Build → unsignierte ChadAudio.ipa
└─ ChadAudio/
   ├─ App/        App-Einstieg
   ├─ Models/     Datenmodell (kompatibel zu src/types.ts der PC-App)
   ├─ Services/   YouTube-Katalog, Lyrics, Cover-Farbe
   ├─ Player/     WKWebView-YouTube-Player + Slowed/Reverb/Speed + Sperrbildschirm
   ├─ Store/      App-Zustand, Warteschlange, Speichern, Deutsch/Englisch
   ├─ UI/         Alle Bildschirme
   └─ Resources/  App-Icon, Bilder
```

Die PC-App (`src/`, `electron/` usw.) wurde dafür **nicht verändert**. Die iPhone-Version ist komplett eigenständig.
