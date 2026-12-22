import Foundation
import AVFoundation
import QuartzCore

/// One song being sung: audio (the clock), optional background video, lyrics
/// timing and scoring for each player.
@MainActor
final class SongSession: ObservableObject, Identifiable {
    enum Phase { case playing, finished }

    let id: String
    let detail: SongDetail
    let parsed: ParsedSong
    let audio: AVPlayer
    let video: AVPlayer?
    let coverURL: URL?
    let slots: [Int]
    let scorers: [Int: Scorer]

    @Published var phase: Phase = .playing
    @Published var scores: [Int: Int] = [:]
    @Published var paused = false

    private let api: API
    private let poller: PitchPoller
    private let settings: Settings
    private var timer: Timer?
    private var tick = 0
    private var endObserver: NSObjectProtocol?
    private var duration: Double

    private init(detail: SongDetail, parsed: ParsedSong, audio: AVPlayer, video: AVPlayer?,
                 coverURL: URL?, api: API, poller: PitchPoller, settings: Settings) {
        self.id = detail.id
        self.detail = detail
        self.parsed = parsed
        self.audio = audio
        self.video = video
        self.coverURL = coverURL
        self.api = api
        self.poller = poller
        self.settings = settings
        var s: [Int] = []
        var sc: [Int: Scorer] = [:]
        for slot in 1...max(settings.players, 1) {
            s.append(slot)
            sc[slot] = Scorer(song: parsed, range: settings.tolerance)
        }
        self.slots = s
        self.scorers = sc
        self.duration = audio.currentItem?.asset.duration.seconds ?? 0
    }

    /// Downloads the song description and note file, readies the players.
    static func load(songId: String, api: API, poller: PitchPoller, settings: Settings) async throws -> SongSession {
        let d = try await api.detail(songId)
        guard d.audioPlayable, let audioPath = d.audio, let audioURL = api.url(audioPath) else {
            throw APIError(message: "\"\(d.title)\" has an audio format Apple TV can't play (e.g. .ogg).")
        }
        guard let txtPath = d.txt else { throw APIError(message: "Song file is missing") }
        let text = try await api.text(path: txtPath)
        let parsed = SongParser.parse(text, bpm: d.bpm, gap: d.gap)
        if parsed.lines.isEmpty { throw APIError(message: "No notes found in \"\(d.title)\"") }

        let item = AVPlayerItem(url: audioURL)
        let audio = AVPlayer(playerItem: item)
        audio.automaticallyWaitsToMinimizeStalling = false
        var waited = 0
        while item.status == .unknown && waited < 150 {
            try await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        if item.status != .readyToPlay { throw APIError(message: "Couldn't load the audio") }

        var video: AVPlayer?
        if d.videoPlayable, let vp = d.video, let vu = api.url(vp) {
            let v = AVPlayer(url: vu)
            v.isMuted = true
            v.automaticallyWaitsToMinimizeStalling = false
            video = v
        }
        var cover: URL?
        if let c = d.cover { cover = api.url(c) }

        // like the game: skip a long intro, starting 5 s before the first note
        var startPos = max(0, d.start)
        let firstNote = parsed.time(ofBeat: Double(parsed.firstBeat))
        if firstNote - startPos > 6 { startPos = firstNote - 5 }
        let t = CMTime(seconds: startPos, preferredTimescale: 600)
        _ = await audio.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        if let v = video {
            let vt = CMTime(seconds: max(0, startPos + d.videoGap), preferredTimescale: 600)
            _ = await v.seek(to: vt, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        return SongSession(detail: d, parsed: parsed, audio: audio, video: video,
                           coverURL: cover, api: api, poller: poller, settings: settings)
    }

    func songTime() -> Double {
        let t = audio.currentTime().seconds
        return t.isFinite ? t : 0
    }

    func begin() {
        poller.start()
        audio.playImmediately(atRate: 1.0)
        video?.playImmediately(atRate: 1.0)
        if let item = audio.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.finish() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
        reportNowPlaying(state: "playing")
    }

    func togglePause() {
        paused.toggle()
        if paused {
            audio.pause()
            video?.pause()
        } else {
            audio.play()
            video?.play()
        }
    }

    private func onTick() {
        if phase != .playing || paused { return }
        tick += 1
        let t = songTime()

        // score everything up to a little in the past, so phone readings have arrived
        let lag = 0.25
        let beatNow = Int(floor(parsed.beat(atTime: t - lag)))
        let localNow = CACurrentMediaTime()
        let delay = Double(settings.micDelayMs) / 1000.0
        for slot in slots {
            guard let scorer = scorers[slot] else { continue }
            scorer.advance(toBeat: beatNow) { songTime in
                let local = localNow - (t - songTime) + delay
                return self.poller.sample(slot: slot, at: local)
            }
            let shown = scorer.displayScore
            if scores[slot] != shown { scores[slot] = shown }
        }

        // keep the background video in step with the audio
        if tick % 20 == 0, let v = video {
            let expected = t + detail.videoGap
            let vt = v.currentTime().seconds
            if vt.isFinite && abs(vt - expected) > 0.3 {
                v.seek(to: CMTime(seconds: max(0, expected), preferredTimescale: 600),
                       toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        if tick % 100 == 0 { reportNowPlaying(state: "playing") }

        let lastNoteTime = parsed.time(ofBeat: Double(parsed.lastBeat))
        let endByTag = detail.end > 0 && t * 1000.0 >= detail.end
        if t > lastNoteTime + 3.0 || endByTag { finish() }
    }

    private func reportNowPlaying(state: String) {
        let id = detail.id
        let elapsed = songTime()
        // NaN/infinite numbers would make the JSON encoder throw an exception
        let total = duration.isFinite ? duration : 0
        Task { try? await api.nowPlaying(id: id, state: state, elapsed: elapsed, duration: total) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let o = endObserver {
            NotificationCenter.default.removeObserver(o)
            endObserver = nil
        }
        audio.pause()
        video?.pause()
        reportNowPlaying(state: "idle")
    }

    private func finish() {
        if phase != .playing { return }
        stop()
        phase = .finished
    }
}
