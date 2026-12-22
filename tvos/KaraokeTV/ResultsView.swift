import SwiftUI

struct ResultsView: View {
    @ObservedObject var session: SongSession
    @EnvironmentObject var model: AppModel
    @State private var countdown = 15

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 40) {
            Text(session.detail.title).font(.system(size: 60, weight: .heavy))
            Text(session.detail.artist).font(.title2).opacity(0.7)
            HStack(spacing: 120) {
                ForEach(session.slots, id: \.self) { slot in
                    VStack(spacing: 8) {
                        Text("Player \(slot)").font(.title3)
                        Text("\(session.scores[slot] ?? 0)")
                            .font(.system(size: 110, weight: .heavy))
                    }
                }
            }
            .padding(.vertical, 30)

            if let next = model.queue.first {
                Button("Next: \(next.title) (\(countdown))") {
                    model.continueAfterResults()
                }
            } else {
                Button("Done") { model.continueAfterResults() }
            }
        }
        .padding(80)
        .onReceive(ticker) { _ in
            if model.queue.isEmpty { return }
            if countdown > 0 { countdown -= 1 }
            if countdown == 0 { model.continueAfterResults() }
        }
        .onExitCommand { model.endSession() }
    }
}
