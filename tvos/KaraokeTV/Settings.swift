import SwiftUI

final class Settings: ObservableObject {
    @Published var server: String {
        didSet { UserDefaults.standard.set(server, forKey: "server") }
    }
    @Published var players: Int {
        didSet { UserDefaults.standard.set(players, forKey: "players") }
    }
    /// 0 easy, 1 medium, 2 hard
    @Published var difficulty: Int {
        didSet { UserDefaults.standard.set(difficulty, forKey: "difficulty") }
    }
    /// Shifts where the singer's pitch is looked up. Raise it if you score
    /// better when you sing slightly late.
    @Published var micDelayMs: Int {
        didSet { UserDefaults.standard.set(micDelayMs, forKey: "micDelayMs") }
    }

    init() {
        let d = UserDefaults.standard
        server = d.string(forKey: "server") ?? "http://karaoke.home"
        players = d.object(forKey: "players") as? Int ?? 1
        difficulty = d.object(forKey: "difficulty") as? Int ?? 1
        micDelayMs = d.object(forKey: "micDelayMs") as? Int ?? 0
    }

    var tolerance: Int { return 2 - difficulty }
}
