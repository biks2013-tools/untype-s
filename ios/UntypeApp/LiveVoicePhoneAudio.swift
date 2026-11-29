import AVFoundation
import Foundation
import UntypeCore

/// The iPhone's microphone and loudspeaker for a spoken conversation
/// (FR-90). The audio session is a voice chat and the engine's voice
/// processing is on, so iOS removes the model's own voice from what the
/// microphone hears (on the Mac the app does that itself: plan-082).
final class LiveVoicePhoneAudio: LiveVoiceAudio, @unchecked Sendable {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(LiveVoice.sampleRate), channels: 1)!
    private var muted = false
    private var running = false
    /// When what is queued will have played (uptime clock).
    private var playEnd: TimeInterval = 0
    private var item: String?
    private var itemStart: TimeInterval = 0
    private var itemSeconds: TimeInterval = 0
    private var routeChanges: NSObjectProtocol?

    /// The microphone's level, 0 to 1.
    var onLevel: (@Sendable (Float) -> Void)?

    var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }

    func start(microphone: @escaping @Sendable (Data) -> Void) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw AppError("untype may not use the microphone: allow it in the iPhone's Settings → untype.")
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            try engine.inputNode.setVoiceProcessingEnabled(true)
        } catch {
            throw AppError("The microphone and the loudspeaker could not be set up for a conversation: \(error.localizedDescription)")
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        let converter = try PCM16MonoConverter(inputFormat: inputFormat, sampleRate: LiveVoice.sampleRate)
        let onLevel = self.onLevel
        input.installTap(onBus: 0, bufferSize: 2_048, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let pcm = try? converter.convert(buffer), !pcm.isEmpty else {
                return
            }
            if self.isMuted {
                onLevel?(0)
                microphone(Data(count: pcm.count))
                return
            }
            if let onLevel {
                let peak = pcm.withUnsafeBytes { raw in
                    raw.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) }
                }
                onLevel(Float(peak) / 32_768)
            }
            microphone(pcm)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw AppError("The microphone could not be started: \(error.localizedDescription)")
        }
        player.play()
        lock.withLock { running = true }
        // Headphones connected or removed stop the engine: start it again.
        routeChanges = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self, self.lock.withLock({ self.running }), !self.engine.isRunning else {
                return
            }
            try? self.engine.start()
            self.player.play()
        }
    }

    func play(_ pcm: Data, item: String?) {
        let count = pcm.count / 2
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let channel = buffer.floatChannelData?[0] else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<count {
                channel[index] = Float(Int16(littleEndian: samples[index])) / 32_768
            }
        }
        let seconds = Double(count) / Double(LiveVoice.sampleRate)
        lock.lock()
        defer { lock.unlock() }
        guard running else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let startAt = max(now, playEnd)
        player.scheduleBuffer(buffer)
        playEnd = startAt + seconds
        if item != self.item || itemSeconds == 0 {
            self.item = item
            itemStart = startAt
            itemSeconds = 0
        }
        itemSeconds += seconds
    }

    func interrupt() -> (item: String?, playedMilliseconds: Int) {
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
        return (item, Int(played * 1000))
    }

    func stop() async {
        let wasRunning = lock.withLock {
            let was = running
            running = false
            return was
        }
        guard wasRunning else {
            return
        }
        if let routeChanges {
            NotificationCenter.default.removeObserver(routeChanges)
        }
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
