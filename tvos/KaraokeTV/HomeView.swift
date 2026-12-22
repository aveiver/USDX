import SwiftUI

struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: Settings

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            leftColumn
            rightColumn
        }
        .padding(80)
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Karaoke")
                .font(.system(size: 90, weight: .heavy))
            if let err = model.connectionError {
                Text(err).foregroundColor(.orange)
            }
            if model.loading {
                ProgressView("Loading song…")
            }

            if let next = model.queue.first {
                Button {
                    model.playNext()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Sing next").font(.headline)
                        Text(next.title).font(.title2).bold()
                        Text(subtitle(next)).font(.callout).opacity(0.7)
                    }
                    .frame(maxWidth: 700, alignment: .leading)
                    .padding(10)
                }
                .disabled(model.loading)
            }

            NavigationLink("Browse songs (\(model.songs.count))") {
                LibraryView()
            }
            NavigationLink("Settings") {
                SettingsView()
            }
            Spacer()
        }
    }

    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Up next").font(.title).bold()
            if model.queue.isEmpty {
                Text("Nobody's queued a song yet.").opacity(0.7)
            } else {
                ForEach(Array(model.queue.prefix(6).enumerated()), id: \.element.id) { pair in
                    VStack(alignment: .leading) {
                        Text("\(pair.offset + 1). \(pair.element.title)").font(.headline)
                        Text(subtitle(pair.element)).font(.callout).opacity(0.7)
                    }
                }
            }
            Spacer()
            HStack(spacing: 40) {
                qrBlock(title: "Pick songs", url: model.api.baseString)
                qrBlock(title: "Sing with your phone", url: model.api.micPageURL)
            }
        }
        .frame(maxWidth: 700, alignment: .leading)
    }

    private func qrBlock(title: String, url: String) -> some View {
        VStack(spacing: 10) {
            QRView(text: url).frame(width: 240, height: 240)
            Text(title).font(.callout)
        }
    }

    private func subtitle(_ q: QueueItem) -> String {
        return q.by.isEmpty ? q.artist : "\(q.artist) · \(q.by)"
    }
}
