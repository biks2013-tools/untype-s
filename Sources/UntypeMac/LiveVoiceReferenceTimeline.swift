import Foundation

/// What the loudspeaker plays and when, for the echo canceller of a spoken
/// conversation (FR-90): the model's speech is put in at the time it will
/// be heard, and taken out in order, as one unbroken stream with silence
/// where nothing plays. A value without clocks: every call says the time.
struct LiveVoiceReferenceTimeline {
    let sampleRate: Int
    /// The time of the next sample to hand out.
    private var cursor: TimeInterval?
    private var scheduled: [(start: TimeInterval, samples: [Int16])] = []

    init(sampleRate: Int) {
        self.sampleRate = sampleRate
    }

    mutating func schedule(_ samples: [Int16], at start: TimeInterval) {
        guard !samples.isEmpty else {
            return
        }
        scheduled.append((start, samples))
    }

    /// Everything not handed out yet up to `time`; nil when there is nothing new.
    mutating func take(upTo time: TimeInterval) -> (start: TimeInterval, samples: [Int16])? {
        // The first call starts the stream a little before it.
        let from = cursor ?? time - 0.2
        let count = Int(((time - from) * Double(sampleRate)).rounded())
        guard count > 0 else {
            cursor = from
            return nil
        }
        var samples = [Int16](repeating: 0, count: count)
        for piece in scheduled {
            let offset = Int(((piece.start - from) * Double(sampleRate)).rounded())
            let first = max(0, -offset)
            let last = min(piece.samples.count, count - offset)
            guard first < last else {
                continue
            }
            for index in first..<last {
                samples[offset + index] = piece.samples[index]
            }
        }
        let end = from + Double(count) / Double(sampleRate)
        cursor = end
        scheduled.removeAll { $0.start + Double($0.samples.count) / Double(sampleRate) <= end }
        return (from, samples)
    }

    /// The playback was stopped at `time`: what was to play after it never will.
    mutating func drop(after time: TimeInterval) {
        scheduled = scheduled.compactMap { piece in
            let keep = Int(((time - piece.start) * Double(sampleRate)).rounded())
            guard keep > 0 else {
                return nil
            }
            return keep >= piece.samples.count ? piece : (piece.start, Array(piece.samples.prefix(keep)))
        }
    }

    /// 24 kHz to 48 kHz, each new sample halfway between its neighbours.
    static func doubled(_ samples: [Int16]) -> [Int16] {
        var output = [Int16](repeating: 0, count: samples.count * 2)
        for index in samples.indices {
            let next = index + 1 < samples.count ? samples[index + 1] : samples[index]
            output[2 * index] = samples[index]
            output[2 * index + 1] = Int16((Int(samples[index]) + Int(next)) / 2)
        }
        return output
    }

    /// 48 kHz to 24 kHz, each sample the mean of two.
    static func halved(_ samples: [Int16]) -> [Int16] {
        (0..<samples.count / 2).map { Int16((Int(samples[2 * $0]) + Int(samples[2 * $0 + 1])) / 2) }
    }
}
