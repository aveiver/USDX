import SwiftUI
import AVFoundation

private let playerColors: [Color] = [.pink, .cyan, .green, .orange]

struct SingView: View {
    @ObservedObject var session: SongSession
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            backdrop
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Spacer()
                TimelineView(.animation) { _ in
                    stage()
                }
            }
            if session.paused {
                Text("Paused").font(.system(size: 80, weight: .bold))
            }
        }
        .onExitCommand { model.endSession() }
        .onPlayPauseCommand { session.togglePause() }
    }

    @ViewBuilder
    private var backdrop: some View {
        if let v = session.video {
            VideoView(player: v).ignoresSafeArea()
        } else if let url = session.coverURL {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill().blur(radius: 40)
            } placeholder: {
                Color.black
            }
            .ignoresSafeArea()
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.detail.title).font(.title2).bold()
                Text(session.detail.artist).font(.callout).opacity(0.8)
            }
            Spacer()
            HStack(spacing: 40) {
                ForEach(session.slots, id: \.self) { slot in
                    VStack {
                        Text("Player \(slot)").font(.caption)
                        Text("\(session.scores[slot] ?? 0)")
                            .font(.system(size: 54, weight: .heavy))
                            .foregroundColor(color(slot))
                    }
                }
            }
        }
        .padding(.horizontal, 80)
        .padding(.top, 50)
    }

    private func color(_ slot: Int) -> Color {
        return playerColors[(slot - 1) % playerColors.count]
    }

    private func currentLine(beat: Double) -> Int? {
        let lines = session.parsed.lines
        return lines.firstIndex(where: { beat <= Double($0.endBeat) + 1 })
    }

    @ViewBuilder
    private func stage() -> some View {
        let t = session.songTime()
        let beat = session.parsed.beat(atTime: t)
        let lines = session.parsed.lines
        VStack(spacing: 24) {
            if let i = currentLine(beat: beat) {
                NoteLane(song: session.parsed, lineIndex: i, beat: beat,
                         hits: hitList(), sung: sungList())
                    .frame(height: 300)
                LyricLine(line: lines[i], beat: beat)
                if i + 1 < lines.count {
                    LyricLine(line: lines[i + 1], beat: -1000).opacity(0.6)
                }
            } else {
                Text("♪").font(.system(size: 120))
            }
        }
        .padding(.horizontal, 80)
        .padding(.bottom, 60)
    }

    private func hitList() -> [(slot: Int, beats: Set<Int>)] {
        var out: [(slot: Int, beats: Set<Int>)] = []
        for slot in session.slots {
            if let sc = session.scorers[slot] { out.append((slot: slot, beats: sc.hit)) }
        }
        return out
    }

    private func sungList() -> [(slot: Int, sample: PitchSample)] {
        var out: [(slot: Int, sample: PitchSample)] = []
        for slot in session.slots {
            if let s = model.poller.latest(slot: slot), s.midi >= 0 {
                out.append((slot: slot, sample: s))
            }
        }
        return out
    }
}

struct LyricLine: View {
    let line: Line
    let beat: Double

    var body: some View {
        HStack(spacing: 0) {
            ForEach(line.notes) { note in
                let sung = beat >= Double(note.start)
                Text(note.text)
                    .foregroundColor(sung ? Color.pink : Color.white)
            }
        }
        .font(.system(size: 54, weight: .bold))
        .shadow(color: .black, radius: 4)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
}

/// The notes of the current line as bars, your hits filled in, and a dot
/// showing the pitch each phone is hearing right now.
struct NoteLane: View {
    let song: ParsedSong
    let lineIndex: Int
    let beat: Double
    let hits: [(slot: Int, beats: Set<Int>)]
    let sung: [(slot: Int, sample: PitchSample)]

    var body: some View {
        Canvas { context, size in
            if lineIndex >= song.lines.count { return }
            let line = song.lines[lineIndex]
            let startB = Double(line.startBeat) - 4.0
            let endB = Double(line.endBeat) + 2.0
            let span = max(endB - startB, 1.0)

            var minT = 1000
            var maxT = -1000
            for n in line.notes {
                minT = min(minT, n.tone)
                maxT = max(maxT, n.tone)
            }
            minT -= 2
            maxT = max(maxT + 2, minT + 8)
            let rows = Double(maxT - minT) + 1.0
            let rowH = size.height / CGFloat(rows)

            func xPos(_ b: Double) -> CGFloat {
                return CGFloat((b - startB) / span) * size.width
            }
            func yPos(_ tone: Double) -> CGFloat {
                return size.height - CGFloat(tone - Double(minT) + 0.5) * rowH
            }

            // the written notes
            for n in line.notes {
                let x0 = xPos(Double(n.start))
                let x1 = xPos(Double(n.end))
                let rect = CGRect(x: x0, y: yPos(Double(n.tone)) - rowH * 0.4,
                                  width: max(x1 - x0, 4), height: rowH * 0.8)
                var color = Color.white
                if n.kind.isGolden { color = Color.yellow }
                if n.kind == .freestyle { color = Color.gray }
                context.fill(Path(roundedRect: rect, cornerRadius: rowH * 0.4),
                             with: .color(color.opacity(0.35)))
            }

            // beats each player has hit
            for h in hits {
                let color = playerColors[(h.slot - 1) % playerColors.count]
                for n in line.notes {
                    if n.length <= 0 { continue }
                    for b in n.start..<n.end where h.beats.contains(b) {
                        let x0 = xPos(Double(b))
                        let x1 = xPos(Double(b + 1))
                        let rect = CGRect(x: x0, y: yPos(Double(n.tone)) - rowH * 0.4,
                                          width: max(x1 - x0, 2), height: rowH * 0.8)
                        context.fill(Path(roundedRect: rect, cornerRadius: rowH * 0.3),
                                     with: .color(color.opacity(0.9)))
                    }
                }
            }

            // playhead
            let px = xPos(beat)
            var head = Path()
            head.move(to: CGPoint(x: px, y: 0))
            head.addLine(to: CGPoint(x: px, y: size.height))
            context.stroke(head, with: .color(Color.white.opacity(0.6)), lineWidth: 3)

            // what each phone hears now, folded to the octave nearest this line
            let center = Double(minT + maxT) / 2.0
            for s in sung {
                var tone = Double(((Int(s.sample.midi.rounded()) % 12) + 12) % 12)
                while tone < center - 6 { tone += 12 }
                while tone > center + 6 { tone -= 12 }
                let color = playerColors[(s.slot - 1) % playerColors.count]
                let dot = CGRect(x: px - 14, y: yPos(tone) - 14, width: 28, height: 28)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
    }
}
