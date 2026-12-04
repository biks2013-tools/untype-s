import Foundation

public struct AudioSourceEventHandlers {
    public let audio: (_ pcm: Data) async -> Void
    /// The same audio with the time its first sample was captured (seconds
    /// on the `ProcessInfo.systemUptime` clock). When set, a source that
    /// knows the capture time calls this instead of `audio`; a source that
    /// does not know it always calls `audio`.
    public let timedAudio: ((_ pcm: Data, _ capturedAt: TimeInterval) async -> Void)?
    public let error: (_ error: Error) async -> Void
    public let end: () async -> Void

    public init(
        audio: @escaping (_ pcm: Data) async -> Void,
        timedAudio: ((_ pcm: Data, _ capturedAt: TimeInterval) async -> Void)? = nil,
        error: @escaping (_ error: Error) async -> Void,
        end: @escaping () async -> Void
    ) {
        self.audio = audio
        self.timedAudio = timedAudio
        self.error = error
        self.end = end
    }
}

public protocol RuntimeAudioSource: AnyObject {
    func start(handlers: AudioSourceEventHandlers) async throws
    func stop() async throws
}

public struct TranscriberEventHandlers {
    public let partial: (_ text: String) -> Void
    public let final: (_ text: String) async -> Void
    public let error: (_ error: Error) async -> Void

    public init(
        partial: @escaping (_ text: String) -> Void,
        final: @escaping (_ text: String) async -> Void,
        error: @escaping (_ error: Error) async -> Void
    ) {
        self.partial = partial
        self.final = final
        self.error = error
    }
}

public protocol RuntimeTranscriber: AnyObject {
    func setHandlers(_ handlers: TranscriberEventHandlers)
    func start() async throws
    func pushAudio(_ pcm: Data) async throws
    func commit() async throws
    func stop() async throws
}

public protocol RuntimeAudioGate: AnyObject, Sendable {
    func isOpen() -> Bool
    /// Every captured PCM16 mono chunk, before gating. Called on the audio
    /// path for each chunk, so implementations must be cheap.
    func observeAudioSamples(_ pcm: Data)
}

public extension RuntimeAudioGate {
    func observeAudioSamples(_ pcm: Data) {}
}

public enum UITranscriptEvent: Sendable, Equatable {
    case partial(String)
    case final(String)
    case turnBoundary
    case processed(String)
}

public enum TranscriptionSessionState: String, Sendable, Equatable {
    case initialized
    case starting
    case listening
    case stopping
    case stopped
}

public enum TranscriptionSessionEvent: Sendable, Equatable {
    case stateChanged(TranscriptionSessionState, reason: String?)
    case ready(message: String)
    case diagnostic(message: String, warning: Bool)
    case audioActivity(AudioActivitySnapshot)
    /// A language model step of a turn did not run (plan-085).
    case llmFailure(LLMOperatorFailure)
}

public struct AudioActivitySnapshot: Sendable, Equatable {
    public let peak: Double
    public let byteCount: Int
    public let mutedByGate: Bool

    public init(peak: Double, byteCount: Int, mutedByGate: Bool) {
        self.peak = peak
        self.byteCount = byteCount
        self.mutedByGate = mutedByGate
    }
}
