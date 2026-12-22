import Foundation

struct SongSummary: Identifiable, Decodable, Hashable {
    let id: String
    let title: String
    let artist: String
    let year: String
    let duet: Bool
    let cover: Bool
}

struct SongList: Decodable {
    let songs: [SongSummary]
}

struct SongDetail: Decodable {
    let id: String
    let title: String
    let artist: String
    let year: String
    let duet: Bool
    let bpm: Double
    let gap: Double        // milliseconds
    let videoGap: Double   // seconds
    let start: Double      // seconds
    let end: Double        // milliseconds (0 = whole song)
    let txt: String?
    let audio: String?
    let video: String?
    let cover: String?
    let instrumental: String?
    let audioPlayable: Bool
    let videoPlayable: Bool
}

struct QueueItem: Decodable, Identifiable {
    let qid: String
    let songId: String
    let title: String
    let artist: String
    let by: String
    var id: String { qid }

    enum CodingKeys: String, CodingKey {
        case qid
        case songId = "id"
        case title
        case artist
        case by
    }
}

struct NowPlaying: Decodable {
    let title: String
    let artist: String
    let id: String?
    let elapsed: Double
    let duration: Double
}

struct ServerState: Decodable {
    let now: NowPlaying?
    let queue: [QueueItem]
    let songs: Int
}

struct PitchFrame: Decodable {
    let seq: Int
    let slot: Int
    let t: Int64
    let midi: Double
    let vol: Double
}

struct PitchResponse: Decodable {
    let now: Int64
    let seq: Int
    let frames: [PitchFrame]
}
