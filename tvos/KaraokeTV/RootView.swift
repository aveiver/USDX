import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            HomeView()
        }
        .task { await model.run() }
        .fullScreenCover(item: $model.session) { session in
            SessionScreen(session: session)
        }
        .alert("Karaoke", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
    }
}

struct SessionScreen: View {
    @ObservedObject var session: SongSession

    var body: some View {
        switch session.phase {
        case .playing:
            SingView(session: session)
        case .finished:
            ResultsView(session: session)
        }
    }
}
