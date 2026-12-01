import SwiftUI

/** Settings → saved songs one by one: search, longest song first, delete a single file.
 *  The song playing from its file right now cannot be deleted. */
struct DownloadManagerView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var dl = Downloads.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var items: [DownloadedTrack] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return dl.done.values
            .filter { q.isEmpty || $0.track.title.lowercased().contains(q) || $0.track.artist.lowercased().contains(q) }
            // longest first; unknown length (0) sorts by file size
            .sorted { a, b in
                let da = a.track.duration > 0 ? a.track.duration : Double(a.bytes) / 16000
                let db = b.track.duration > 0 ? b.track.duration : Double(b.bytes) / 16000
                return da != db ? da > db : a.track.title < b.track.title
            }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items, id: \.track.id) { d in
                        row(d)
                    }
                } footer: {
                    Text("\(dl.done.count) · \(ByteCountFormatter.string(fromByteCount: Int64(dl.totalBytes), countStyle: .file))")
                }
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if items.isEmpty {
                    Text(query.isEmpty ? L("Keine gespeicherten Songs") : L("Nichts gefunden"))
                        .foregroundStyle(DS.C.text2)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Gespeicherte Songs durchsuchen"))
            .navigationTitle(L("Gespeicherte Songs"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Fertig")) { dismiss() }
                }
            }
        }
    }

    private func row(_ d: DownloadedTrack) -> some View {
        let t = d.track
        let playing = store.isLocal && store.current?.id == t.id
        return HStack(spacing: 12) {
            CoverImage(id: t.id, radius: 8).frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(t.artist).font(.system(size: 13)).foregroundStyle(DS.C.text2).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(t.duration > 0 ? fmtTime(t.duration) : "–").font(.system(size: 13, weight: .semibold).monospacedDigit())
                Text(ByteCountFormatter.string(fromByteCount: Int64(d.bytes), countStyle: .file))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(DS.C.text3)
            }
            Button {
                Haptics.tap()
                withAnimation(DS.A.spring) { Downloads.shared.remove(t.id) }
            } label: {
                Image(systemName: "trash").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(playing ? DS.C.text3 : Color(rgb: [255, 95, 110]))
                    .frame(width: 36, height: 36)
                    .glassButton(Circle()) { Circle().fill(Color.white.opacity(0.08)) }
            }
            .buttonStyle(PlainPress())
            .disabled(playing)
            .accessibilityLabel(L("Löschen"))
        }
        .listRowBackground(Color.white.opacity(0.04))
        .swipeActions {
            if !playing {
                Button(role: .destructive) { Downloads.shared.remove(t.id) } label: { Label(L("Löschen"), systemImage: "trash") }
            }
        }
    }
}
