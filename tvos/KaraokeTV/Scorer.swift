import Foundation

/// One phone-microphone reading, on this device's clock.
struct PitchSample {
    let time: Double     // CACurrentMediaTime domain
    let midi: Double     // -1 = no clear pitch
    let vol: Double      // 0...1
}

/// Scores one singer, using the game's rules: 9000 points spread over the
/// note beats (golden counts double, freestyle nothing), plus up to 1000
/// line bonus. A beat counts when the sung note is within `range` semitones
/// of the written one, ignoring octaves (range 2 easy, 1 medium, 0 hard).
final class Scorer {
    private let song: ParsedSong
    private let range: Int
    private var flat: [Note] = []
    private var lineOfNote: [Int] = []
    private var noteIndexByBeat: [Int: Int] = [:]
    private var lineMax: [Int] = []
    private var lineEarned: [Int] = []
    private var lineCount: Int = 1
    private var nextLineToClose: Int = 0
    private var lastBeat: Int
    private var points: Double = 0
    private var lineBonus: Double = 0
    private let perWeight: Double
    private(set) var hit: Set<Int> = []

    init(song: ParsedSong, range: Int) {
        self.song = song
        self.range = range
        self.lastBeat = song.firstBeat - 1
        self.perWeight = 9000.0 / Double(max(song.totalWeight, 1))
        var counted = 0
        for (li, line) in song.lines.enumerated() {
            lineMax.append(line.maxWeight)
            lineEarned.append(0)
            if line.maxWeight > 0 { counted += 1 }
            for n in line.notes {
                flat.append(n)
                lineOfNote.append(li)
                let index = flat.count - 1
                if n.length > 0 {
                    for b in n.start..<(n.start + n.length) { noteIndexByBeat[b] = index }
                }
            }
        }
        lineCount = max(counted, 1)
    }

    static func matches(midi: Double, tone: Int, range: Int) -> Bool {
        let sung = Int(midi.rounded())
        let a = ((sung % 12) + 12) % 12
        let b = ((tone % 12) + 12) % 12
        let d = abs(a - b)
        return min(d, 12 - d) <= range
    }

    var displayScore: Int {
        return Int(((points + lineBonus) / 10.0).rounded()) * 10
    }

    /// Scores every beat up to `target`; `sample` returns the microphone
    /// reading for a song time (seconds).
    func advance(toBeat target: Int, sample: (Double) -> PitchSample?) {
        if target <= lastBeat { return }
        var b = lastBeat + 1
        while b <= target {
            if let ni = noteIndexByBeat[b] {
                let n = flat[ni]
                let w = n.kind.weight
                if w > 0 {
                    let t = song.time(ofBeat: Double(b) + 0.5)
                    var isHit = false
                    if let s = sample(t) {
                        if n.kind.isRap {
                            isHit = s.vol > 0.08
                        } else if s.midi >= 0 {
                            isHit = Scorer.matches(midi: s.midi, tone: n.tone, range: range)
                        }
                    }
                    if isHit {
                        points += perWeight * Double(w)
                        lineEarned[lineOfNote[ni]] += w
                        hit.insert(b)
                    }
                }
            }
            while nextLineToClose < song.lines.count && b >= song.lines[nextLineToClose].endBeat - 1 {
                let li = nextLineToClose
                if lineMax[li] > 0 {
                    lineBonus += (1000.0 / Double(lineCount)) * Double(lineEarned[li]) / Double(lineMax[li])
                }
                nextLineToClose += 1
            }
            b += 1
        }
        lastBeat = target
    }
}
