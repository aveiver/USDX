import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var search = ""
    @State private var picked: SongSummary?

    private var filtered: [SongSummary] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return model.songs }
        return model.songs.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40), count: 5),
                      spacing: 50) {
                ForEach(filtered) { song in
                    Button {
                        picked = song
                    } label: {
                        SongCard(song: song)
                    }
                    .buttonStyle(.card)
                }
            }
            .padding(60)
        }
        .searchable(text: $search)
        .confirmationDialog(picked?.title ?? "", isPresented: Binding(
            get: { picked != nil },
            set: { if !$0 { picked = nil } }), titleVisibility: .visible) {
            Button("Sing now") {
                if let s = picked { model.play(songId: s.id, queueID: nil) }
            }
            Button("Add to queue") {
                if let s = picked { model.addToQueue(s) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(picked?.artist ?? "")
        }
    }
}

struct SongCard: View {
    @EnvironmentObject var model: AppModel
    let song: SongSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            cover
                .frame(height: 260)
                .clipped()
            Text(song.title).font(.callout).bold().lineLimit(1)
            Text(song.artist).font(.caption).opacity(0.7).lineLimit(1)
        }
    }

    @ViewBuilder
    private var cover: some View {
        if song.cover, let url = model.api.url("/api/media/\(song.id)/cover") {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.gray.opacity(0.3)
            }
        } else {
            ZStack {
                Color.gray.opacity(0.3)
                Text("♪").font(.system(size: 80))
            }
        }
    }
}
