import Foundation

/// Keeps short sounds from cutting off the model while it speaks (plan-087).
///
/// While the model's voice plays (`guarding`), the microphone reaches the
/// model only once it has been loud for `openAfter` of the last `window`
/// 20 ms frames; until then the model gets silence of the same length, and
/// the frames held back are sent when the gate opens, so the first word is
/// not lost. A click, a cough or a knock is too short to open it. Once open,
/// it stays open until the model stops speaking. When the model is not
/// speaking, the microphone passes unchanged.
///
/// Input and output: PCM16 mono at `LiveVoice.sampleRate`.
public struct LiveVoiceBargeInGate: Sendable {
    /// 20 ms at 24 kHz.
    public static let frameSamples = LiveVoice.sampleRate / 50

    /// What happened while the model spoke, for the log (numbers only).
    public struct Report: Equatable, Sendable {
        /// Sounds loud enough to count, too short to open the gate.
        public var heldBack = 0
        /// How long the speech that opened the gate had lasted (ms), when it opened.
        public var openedAfterMilliseconds: Int?
        /// The loudest 20 ms the gate kept back, in dBFS.
        public var loudestHeldBackDecibels: Double?
    }

    /// RMS level (0 to 1) of a frame that counts as sound.
    public let threshold: Float
    public let openAfter: Int
    public let window: Int

    private var pending = Data()
    private var recent: [Bool] = []
    private var held: [Data] = []
    private var open = false
    private var guarding = false
    private var inSound = false
    private var report = Report()

    /// Defaults: -40 dBFS, 200 ms of sound within 300 ms. First values, to
    /// be tuned from the log on the iPhone.
    public init(threshold: Float = 0.01, openAfter: Int = 10, window: Int = 15) {
        self.threshold = threshold
        self.openAfter = max(1, openAfter)
        self.window = max(self.openAfter, window)
    }

    /// What to send in place of `pcm`. When the model stops speaking, the
    /// report of that answer is given back once (and the gate starts anew).
    public mutating func process(_ pcm: Data, guarding now: Bool) -> (send: Data, report: Report?) {
        guard now else {
            var finished: Report?
            if guarding {
                finished = report
            }
            let out = pending.isEmpty ? pcm : pending + pcm
            reset()
            return (out, finished)
        }
        guarding = true
        if open {
            let out = pending.isEmpty ? pcm : pending + pcm
            pending = Data()
            return (out, nil)
        }
        pending.append(pcm)
        let frameBytes = Self.frameSamples * 2
        var out = Data()
        var offset = 0
        while pending.count - offset >= frameBytes {
            let frame = pending.subdata(in: pending.startIndex + offset ..< pending.startIndex + offset + frameBytes)
            offset += frameBytes
            if open {
                out.append(frame)
                continue
            }
            let level = Self.rms(frame)
            let loud = level >= threshold
            recent.append(loud)
            if recent.count > window {
                recent.removeFirst(recent.count - window)
            }
            held.append(frame)
            if held.count > window {
                held.removeFirst(held.count - window)
            }
            if recent.filter({ $0 }).count >= openAfter {
                open = true
                report.openedAfterMilliseconds = recent.count * 20
                // The sound that opened the gate was speech, not one held back.
                if inSound {
                    report.heldBack -= 1
                }
                out.append(contentsOf: held.reduce(Data(), +))
                held = []
                continue
            }
            if loud {
                if !inSound {
                    inSound = true
                    report.heldBack += 1
                }
                let decibels = 20 * log10(Double(max(level, 1e-6)))
                report.loudestHeldBackDecibels = max(report.loudestHeldBackDecibels ?? -120, decibels)
            } else if !recent.suffix(3).contains(true) {
                inSound = false
            }
            out.append(Data(count: frameBytes))
        }
        pending = offset == 0 ? pending : pending.subdata(in: pending.startIndex + offset ..< pending.endIndex)
        return (out, nil)
    }

    private mutating func reset() {
        pending = Data()
        recent = []
        held = []
        open = false
        guarding = false
        inSound = false
        report = Report()
    }

    static func rms(_ frame: Data) -> Float {
        frame.withUnsafeBytes { raw -> Float in
            let samples = raw.bindMemory(to: Int16.self)
            guard !samples.isEmpty else { return 0 }
            var sum: Double = 0
            for sample in samples {
                let value = Double(Int16(littleEndian: sample)) / 32_768
                sum += value * value
            }
            return Float((sum / Double(samples.count)).squareRoot())
        }
    }
}
