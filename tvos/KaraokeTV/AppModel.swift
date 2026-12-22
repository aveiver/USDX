import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let settings: Settings
    let api: API
    let poller: PitchPoller

    @Published var songs: [SongSummary] = []
    @Published var queue: [QueueItem] = []
    @Published var session: SongSession?
    @Published var loading = false
    @Published var connectionError: String?
    @Published var alertMessage: String?

    init() {
        let s = Settings()
        let a = API(settings: s)
        self.settings = s
        self.api = a
        self.poller = PitchPoller(api: a)
    }

    /// Keeps the queue (and song list) up to date; run from a `.task`.
    func run() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    func refresh() async {
        do {
            let st = try await api.state()
            queue = st.queue
            connectionError = nil
            if st.songs != songs.count {
                songs = try await api.songs()
            }
        } catch {
            connectionError = "Can't reach the karaoke server at \(settings.server)"
        }
    }

    func play(songId: String, queueID: String?) {
        if session != nil || loading { return }
        loading = true
        Task {
            do {
                let s = try await SongSession.load(songId: songId, api: api,
                                                   poller: poller, settings: settings)
                if let q = queueID { try? await api.claim(qid: q) }
                loading = false
                session = s
                s.begin()
                await refresh()
            } catch {
                loading = false
                alertMessage = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }

    func playNext() {
        guard let q = queue.first else { return }
        play(songId: q.songId, queueID: q.qid)
    }

    func addToQueue(_ song: SongSummary) {
        Task {
            do {
                try await api.enqueue(songId: song.id, name: "TV")
                await refresh()
            } catch {
                alertMessage = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }

    /// Leave the singing / results screen.
    func endSession() {
        session?.stop()
        poller.stop()
        session = nil
    }

    /// From the results screen: straight on to the next queued song, or back home.
    func continueAfterResults() {
        endSession()
        if !queue.isEmpty {
            // small delay so the cover can dismiss before the next one appears
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                playNext()
            }
        }
    }
}
