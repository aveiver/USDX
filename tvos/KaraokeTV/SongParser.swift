import Foundation

enum NoteKind {
    case normal, golden, freestyle, rap, rapGolden

    /// Points factor, same as the game: freestyle 0, normal 1, golden 2.
    var weight: Int {
        switch self {
        case .freestyle: return 0
        case .normal, .rap: return 1
        case .golden, .rapGolden: return 2
        }
    }

    var isRap: Bool { self == .rap || self == .rapGolden }
    var isGolden: Bool { self == .golden || self == .rapGolden }
}

struct Note: Identifiable {
    let id: Int
    let kind: NoteKind
    let start: Int      // beat
    let length: Int     // beats
    let tone: Int       // semitones; pitch class = tone mod 12, 0 = C
    let text: String
    var end: Int { start + length }
}

struct Line: Identifiable {
    let id: Int
    let notes: [Note]
    var startBeat: Int { notes.first?.start ?? 0 }
    var endBeat: Int { notes.last?.end ?? 0 }
    var maxWeight: Int {
        var total = 0
        for n in notes { total += n.kind.weight * n.length }
        return total
    }
}

struct ParsedSong {
    let lines: [Line]
    let bpm: Double
    let gap: Double      // milliseconds

    /// Same formula as the game: GAP/1000 + beat * 60 / (BPM * 4)
    func time(ofBeat beat: Double) -> Double {
        return gap / 1000.0 + beat * 60.0 / (bpm * 4.0)
    }

    func beat(atTime t: Double) -> Double {
        return (t - gap / 1000.0) * bpm * 4.0 / 60.0
    }

    var firstBeat: Int { lines.first?.startBeat ?? 0 }
    var lastBeat: Int { lines.last?.endBeat ?? 0 }

    var totalWeight: Int {
        var total = 0
        for l in lines { total += l.maxWeight }
        return total
    }
}

enum SongParser {
    /// Parses the note section of an UltraStar .txt (the header is read by the server).
    static func parse(_ text: String, bpm: Double, gap: Double) -> ParsedSong {
        var lines: [Line] = []
        var current: [Note] = []
        var noteId = 0
        var onSecondSinger = false

        func flush() {
            if !current.isEmpty {
                lines.append(Line(id: lines.count, notes: current))
                current = []
            }
        }

        for raw in text.components(separatedBy: .newlines) {
            guard let first = raw.first else { continue }
            switch first {
            case "#", "B":
                continue
            case "E":
                flush()
                return ParsedSong(lines: lines, bpm: bpm, gap: gap)
            case "P":
                // duet: only the first singer's part is used for now
                flush()
                onSecondSinger = raw.hasPrefix("P2")
            case "-":
                flush()
            case ":", "*", "F", "R", "G":
                if onSecondSinger { continue }
                guard let parsed = parseNote(Substring(raw.dropFirst())) else { continue }
                let kind: NoteKind
                switch first {
                case "*": kind = .golden
                case "F": kind = .freestyle
                case "R": kind = .rap
                case "G": kind = .rapGolden
                default: kind = .normal
                }
                current.append(Note(id: noteId, kind: kind, start: parsed.0, length: parsed.1,
                                    tone: parsed.2, text: parsed.3))
                noteId += 1
            default:
                continue
            }
        }
        flush()
        return ParsedSong(lines: lines, bpm: bpm, gap: gap)
    }

    /// "<start> <length> <tone> <text...>" -> (start, length, tone, text)
    private static func parseNote(_ rest: Substring) -> (Int, Int, Int, String)? {
        var idx = rest.startIndex

        func readInt() -> Int? {
            while idx < rest.endIndex && rest[idx] == " " { idx = rest.index(after: idx) }
            let begin = idx
            if idx < rest.endIndex && rest[idx] == "-" { idx = rest.index(after: idx) }
            while idx < rest.endIndex && rest[idx].wholeNumberValue != nil && rest[idx].isASCII {
                idx = rest.index(after: idx)
            }
            return Int(rest[begin..<idx])
        }

        guard let start = readInt(), let length = readInt(), let tone = readInt() else { return nil }
        // exactly one space separates the tone from the syllable; any more belong to the text
        if idx < rest.endIndex && rest[idx] == " " { idx = rest.index(after: idx) }
        let text = String(rest[idx...])
        return (start, length, tone, text)
    }
}
