import AVFoundation
import Foundation
import UntypeCore

/// The iPhone's microphone and loudspeaker for a spoken conversation
/// (FR-90). The audio session is a voice chat and the engine's voice
/// processing is on, so iOS removes the model's own voice from what the
/// microphone hears (on the Mac the app does that itself: plan-082).
/// While the model speaks, a short sound (a click, a knock, what is left of
/// its own voice) does not reach it, so it does not cut the answer off;
/// speech that lasts does (plan-087, `LiveVoiceBargeInGate`).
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
    private var gate = LiveVoiceBargeInGate()
    private var saidRoute = false
    /// Sound still in the room after the last of the model's voice was played.
    private static let echoTail: TimeInterval = 0.3

    /// The filter's account of each answer (numbers only), for the log.
    var onFilter: (@Sendable (String) -> Void)?
    /// What the loudspeaker's side did (where the sound goes, restarts), for the log.
    var onNote: (@Sendable (String) -> Void)?

    /// The phone's own microphone or headphones', as the route is now.
    var noiseReduction: LiveVoiceNoiseReduction? {
        let ports = AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType)
        return ports.allSatisfy({ $0 == .builtInMic }) ? .farField : .nearField
    }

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
            // A voice chat may start on the earpiece, where the model is hardly heard.
            if session.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
                try session.overrideOutputAudioPort(.speaker)
                onNote?("video talk audio: the sound was going to the earpiece, moved to the loudspeaker")
            }
            // The automatic gain raised small sounds while the user was silent,
            // and would make the filter's level meaningless.
            engine.inputNode.isVoiceProcessingAGCEnabled = false
        } catch {
            throw AppError("The microphone and the loudspeaker could not be set up for a conversation: \(error.localizedDescription)")
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        let converter = try PCM16MonoConverter(inputFormat: inputFormat, sampleRate: LiveVoice.sampleRate)
        let onLevel = self.onLevel
        let onFilter = self.onFilter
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
            let filtered = self.filter(pcm)
            if let report = filtered.report, let onFilter {
                onFilter(Self.describe(report))
            }
            if !filtered.send.isEmpty {
                microphone(filtered.send)
            }
        }
        // Headphones connected or removed, or iOS changing the voice processing's
        // format, stop the engine: start it again (watched from before it starts,
        // as the first change can come at once).
        routeChanges = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.running else { return }
            self.revive("the audio setup changed")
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
        onNote?("video talk audio: started, \(Self.routeDescription())")
    }

    /// Brings the engine and the player back when they are not running, so
    /// the model's voice is heard. Call with the lock held.
    private func revive(_ reason: String) {
        var done: [String] = []
        if !engine.isRunning {
            // After a change the old connection may carry nothing.
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            do {
                try engine.start()
                done.append("engine started again")
            } catch {
                done.append("engine could not start again")
            }
            playEnd = 0
        }
        if engine.isRunning, !player.isPlaying {
            player.play()
            done.append("player started again")
        }
        if !done.isEmpty {
            onNote?("video talk audio: \(reason): \(done.joined(separator: ", ")), \(Self.routeDescription())")
        }
    }

    /// Where the sound goes and how loud the phone is set (no names of devices).
    private static func routeDescription() -> String {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
        return "output \(outputs.isEmpty ? "none" : outputs), volume \(Int((session.outputVolume * 100).rounded()))%"
    }

    /// The microphone through the gate, which guards while the model's voice plays.
    private func filter(_ pcm: Data) -> (send: Data, report: LiveVoiceBargeInGate.Report?) {
        lock.lock()
        defer { lock.unlock() }
        let guarding = running && playEnd + Self.echoTail > ProcessInfo.processInfo.systemUptime
        return gate.process(pcm, guarding: guarding)
    }

    static func describe(_ report: LiveVoiceBargeInGate.Report) -> String {
        var parts = ["video talk filter: \(report.heldBack) short sounds held back"]
        if let loudest = report.loudestHeldBackDecibels {
            parts.append("the loudest \(Int(loudest.rounded())) dBFS")
        }
        if let opened = report.openedAfterMilliseconds {
            parts.append("let the user's voice through after \(opened) ms")
        }
        return parts.joined(separator: ", ")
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
        // An answer that begins: make sure it will be heard.
        if playEnd + 1 < now {
            revive("an answer began")
            if engine.isRunning, player.isPlaying, !saidRoute {
                saidRoute = true
                onNote?("video talk audio: first answer, \(Self.routeDescription())")
            }
        }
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
