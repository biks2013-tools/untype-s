#if os(macOS)
@preconcurrency import AVFoundation
import Foundation

/// The Mac's microphone and loudspeaker for a spoken conversation (FR-90).
///
/// The microphone is an ordinary capture of its own, never with Apple's
/// voice processing (it silences every other capture in the app, the
/// dictation's too: plan-065). The model's own voice coming back from the
/// loudspeaker is removed in software with the meeting's echo canceller
/// (plan-072), whose reference here is exactly what is played and when.
public final class LiveVoiceMacAudio: LiveVoiceAudio, @unchecked Sendable {
    /// The canceller's rate (it takes 8, 16, 32 or 48 kHz): twice the models'.
    private static let captureRate = LiveVoice.sampleRate * 2

    private let lock = NSLock()
    private let source = AVFoundationAudioSource(options: AVFoundationAudioSourceOptions(sampleRate: LiveVoiceMacAudio.captureRate))
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(LiveVoice.sampleRate), channels: 1)!
    private var canceller: MeetingEchoCanceller?
    private var timeline = LiveVoiceReferenceTimeline(sampleRate: LiveVoiceMacAudio.captureRate)
    private var muted = false
    private var running = false
    /// When what is queued will have played (uptime clock).
    private var playEnd: TimeInterval = 0
    private var item: String?
    private var itemStart: TimeInterval = 0
    private var itemSeconds: TimeInterval = 0
    private var outputLatency: TimeInterval = 0

    /// The microphone's level after the echo is removed, 0 to 1, about ten times a second.
    public var onLevel: (@Sendable (Float) -> Void)?
    /// False when the echo canceller could not be made: use headphones.
    public private(set) var removesEcho = false

    public init() {}

    public var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }

    public func start(microphone: @escaping @Sendable (Data) -> Void) async throws {
        let onLevel = self.onLevel
        let deliver: @Sendable (Data) -> Void = { cleaned in
            let samples = LiveVoiceReferenceTimeline.halved(MeetingAudioRecorder.samples(cleaned))
            if let onLevel {
                let peak = samples.reduce(0) { max($0, abs(Int($1))) }
                onLevel(Float(peak) / 32_768)
            }
            microphone(samples.withUnsafeBufferPointer { Data(buffer: $0) })
        }
        let canceller = MeetingEchoCanceller.make(sampleRate: Self.captureRate) { cleaned, _ in deliver(cleaned) }
        lock.withLock {
            self.canceller = canceller
            removesEcho = canceller != nil
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw UntypeError.microphoneCapture("The loudspeaker could not be started: \(error.localizedDescription)")
        }
        player.play()
        lock.withLock {
            outputLatency = engine.outputNode.presentationLatency
            running = true
        }

        try await source.start(handlers: AudioSourceEventHandlers(
            audio: { _ in },
            timedAudio: { [weak self] pcm, capturedAt in
                self?.captured(pcm, at: capturedAt, deliver: deliver)
            },
            error: { _ in },
            end: {}
        ))
    }

    private func captured(_ pcm: Data, at capturedAt: TimeInterval, deliver: @Sendable (Data) -> Void) {
        lock.lock()
        let heard = muted ? Data(count: pcm.count) : pcm
        guard let canceller else {
            lock.unlock()
            deliver(heard)
            return
        }
        // The canceller looks a little ahead of each microphone frame for its reference.
        let end = capturedAt + Double(pcm.count / 2) / Double(Self.captureRate)
        if let reference = timeline.take(upTo: end + 0.05) {
            canceller.pushReference(reference.samples.withUnsafeBufferPointer { Data(buffer: $0) }, capturedAt: reference.start)
        }
        canceller.pushMicrophone(heard, capturedAt: capturedAt)
        lock.unlock()
    }

    public func play(_ pcm: Data, item: String?) {
        let samples = MeetingAudioRecorder.samples(pcm)
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let channel = buffer.floatChannelData?[0] else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for index in samples.indices {
            channel[index] = Float(samples[index]) / 32_768
        }
        let seconds = Double(samples.count) / Double(LiveVoice.sampleRate)
        lock.lock()
        defer { lock.unlock() }
        guard running else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let startAt: TimeInterval
        if playEnd <= now + 0.08 {
            // Nothing is playing (or it is about to run dry): start a little
            // ahead, at a known time that the reference handed to the
            // canceller has not reached yet.
            startAt = max(playEnd, now + 0.15)
            player.scheduleBuffer(buffer, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: startAt)))
        } else {
            startAt = playEnd
            player.scheduleBuffer(buffer)
        }
        playEnd = startAt + seconds
        if item != self.item || itemSeconds == 0 {
            self.item = item
            itemStart = startAt
            itemSeconds = 0
        }
        itemSeconds += seconds
        timeline.schedule(LiveVoiceReferenceTimeline.doubled(samples), at: startAt + outputLatency)
    }

    public func interrupt() -> (item: String?, playedMilliseconds: Int) {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard running, playEnd > now else {
            itemSeconds = 0
            return (nil, 0)
        }
        let played = min(max(0, now - itemStart), itemSeconds)
        player.stop()
        player.play()
        playEnd = 0
        itemSeconds = 0
        timeline.drop(after: now + outputLatency)
        return (item, Int(played * 1000))
    }

    public func stop() async {
        let wasRunning = lock.withLock {
            let was = running
            running = false
            return was
        }
        guard wasRunning else {
            return
        }
        try? await source.stop()
        player.stop()
        engine.stop()
        let canceller = lock.withLock {
            let canceller = self.canceller
            self.canceller = nil
            return canceller
        }
        _ = canceller?.finish()
    }
}
#endif
