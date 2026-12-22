import Foundation

struct APIError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { return message }
}

@MainActor
final class API {
    let settings: Settings

    init(settings: Settings) {
        self.settings = settings
    }

    var baseString: String {
        var s = settings.server.trimmingCharacters(in: .whitespaces)
        if !s.lowercased().hasPrefix("http") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// `path` starts with "/".
    func url(_ path: String) -> URL? {
        return URL(string: baseString + path)
    }

    /// Phones need https for the microphone: the server's second port.
    var micPageURL: String {
        guard var comps = URLComponents(string: baseString) else { return baseString }
        comps.scheme = "https"
        comps.port = 8443
        comps.path = "/pitch"
        return comps.string ?? baseString
    }

    private func fetch(_ path: String) async throws -> Data {
        guard let u = url(path) else { throw APIError(message: "Bad server address") }
        var req = URLRequest(url: u)
        req.timeoutInterval = 8
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw APIError(message: "The server answered with an error")
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, _ type: T.Type) async throws -> T {
        let data = try await fetch(path)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post(_ path: String, _ body: [String: Any]) async throws {
        guard let u = url(path) else { throw APIError(message: "Bad server address") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            var message = "The server answered with an error"
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let m = obj["error"] as? String {
                message = m
            }
            throw APIError(message: message)
        }
    }

    func songs() async throws -> [SongSummary] {
        return try await get("/api/songs", SongList.self).songs
    }

    func detail(_ id: String) async throws -> SongDetail {
        return try await get("/api/song/\(id)", SongDetail.self)
    }

    func state() async throws -> ServerState {
        return try await get("/api/state", ServerState.self)
    }

    func pitch(since: Int) async throws -> PitchResponse {
        return try await get("/api/pitch?since=\(since)", PitchResponse.self)
    }

    /// Raw song file, decoded as UTF-8 or (older files) Windows-1252.
    func text(path: String) async throws -> String {
        let data = try await fetch(path)
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .windowsCP1252) ?? ""
    }

    func enqueue(songId: String, name: String) async throws {
        try await post("/api/queue", ["id": songId, "name": name])
    }

    func claim(qid: String) async throws {
        try await post("/api/claim", ["qid": qid])
    }

    func nowPlaying(id: String, state: String, elapsed: Double, duration: Double) async throws {
        try await post("/api/nowplaying",
                       ["id": id, "state": state, "elapsed": elapsed, "duration": duration])
    }
}
