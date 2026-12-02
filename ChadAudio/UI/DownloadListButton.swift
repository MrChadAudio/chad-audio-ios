import SwiftUI

/** round download button for a whole list (playlist, favourites, YouTube playlist):
    not downloaded → download all (kept on the iPhone), loading → ring (tap: stop), done → check (tap: remove) */
struct DownloadListButton: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var dl = Downloads.shared
    var tracks: [Track]

    var body: some View {
        let total = dl.savable(tracks).count
        let have = dl.count(of: tracks)
        let complete = dl.allPinned(tracks) && have == total
        let busy = !complete && tracks.contains { dl.progress[$0.id] != nil }
        Button { tap(complete: complete, busy: busy) } label: {
            ZStack {
                if complete {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(store.accentInk)
                } else if busy {
                    ProgressRing(value: total > 0 ? Double(have) / Double(total) : 0).frame(width: 22, height: 22)
                } else {
                    Image(systemName: "arrow.down.circle").font(.system(size: 20, weight: .semibold))
                }
            }
            .frame(width: 44, height: 44).glass(22)
        }
        .buttonStyle(PlainPress())
        .foregroundStyle(Color.ink)
        .disabled(tracks.isEmpty)
        .accessibilityLabel(complete ? L("Download entfernen") : L("Herunterladen"))
    }

    /** songs that belong to another downloaded list (or the favourites) – they stay on the iPhone */
    private func keptElsewhere() -> Set<String> {
        let lists = store.playlists.map(\.tracks) + [store.favorites]
        return Set(lists.filter { $0 != tracks && dl.allPinned($0) }.flatMap { $0.map(\.id) })
    }

    private func tap(complete: Bool, busy: Bool) {
        let list = tracks
        if busy {
            // stop: songs still waiting are dropped, the finished ones stay
            let keep = keptElsewhere()
            dl.unpin(list.filter { !keep.contains($0.id) && !dl.has($0.id) })
            Haptics.tap()
            return
        }
        if !complete {
            Haptics.tap()
            let ok = dl.savable(list)
            let missing = ok.count - dl.count(of: ok)
            dl.download(ok)
            let skipped = list.count - ok.count
            var msg = missing > 0 ? L("{n} Songs werden geladen", ["n": missing]) : L("Alle Songs auf dem iPhone")
            if skipped > 0 { msg += " · " + L("{n} über 10 Min. übersprungen", ["n": skipped]) }
            store.toast(msg)
            return
        }
        store.confirm = ConfirmState(title: L("Downloads entfernen?"), text: L("Die Songs dieser Liste werden vom iPhone gelöscht. Streamen geht weiterhin."), confirm: L("Entfernen"), danger: true) {
            let playing = store.isLocal ? store.current?.id : nil
            let drop = list.filter { !keptElsewhere().contains($0.id) }
            dl.remove(drop, except: playing)
        }
    }
}

/** "x of y on the iPhone" line under a list header */
struct DownloadStatusLine: View {
    @ObservedObject private var dl = Downloads.shared
    var tracks: [Track]
    var body: some View {
        let have = dl.count(of: tracks)
        let total = dl.savable(tracks).count
        if have > 0 {
            Label(have >= total ? L("Alle Songs auf dem iPhone") : L("{n}/{m} geladen", ["n": have, "m": total]),
                  systemImage: have >= total ? "arrow.down.circle.fill" : "arrow.down.circle")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.dim)
        }
    }
}
