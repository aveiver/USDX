import Foundation
import QuartzCore

/// Collects the phones' pitch readings from the server (a few times a second)
/// and converts their timestamps to this device's clock.
@MainActor
final class PitchPoller {
    private let api: API
    private var task: Task<Void, Never>?
    private var seq = 0
    private var offset: Double?               // server clock minus local clock, seconds
    private var samples: [Int: [PitchSample]] = [:]

    init(api: API) {
        self.api = api
    }

    func start() {
        if task != nil { return }
        seq = 0
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func poll() async {
        guard let r = try? await api.pitch(since: seq) else { return }
        let localNow = CACurrentMediaTime()
        let measured = Double(r.now) / 1000.0 - localNow
        if let o = offset {
            offset = o * 0.9 + measured * 0.1
        } else {
            offset = measured
        }
        let off = offset ?? measured
        seq = r.seq
        for f in r.frames {
            let s = PitchSample(time: Double(f.t) / 1000.0 - off, midi: f.midi, vol: f.vol)
            samples[f.slot, default: []].append(s)
        }
        let cutoff = localNow - 12
        for key in Array(samples.keys) {
            samples[key]?.removeAll { $0.time < cutoff }
        }
    }

    /// The reading closest to `time` (local clock), if one is near enough.
    func sample(slot: Int, at time: Double, window: Double = 0.09) -> PitchSample? {
        guard let arr = samples[slot] else { return nil }
        var best: PitchSample?
        var bestDistance = window
        for s in arr.reversed() {
            let d = abs(s.time - time)
            if d < bestDistance {
                best = s
                bestDistance = d
            }
            if s.time < time - window { break }
        }
        return best
    }

    /// Most recent reading, for showing the live pitch.
    func latest(slot: Int) -> PitchSample? {
        guard let s = samples[slot]?.last else { return nil }
        return CACurrentMediaTime() - s.time < 0.4 ? s : nil
    }

    /// True if a phone has sent audio in the last few seconds.
    func isActive(slot: Int) -> Bool {
        guard let s = samples[slot]?.last else { return false }
        return CACurrentMediaTime() - s.time < 3
    }
}
