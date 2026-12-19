import Foundation
import Testing
@testable import UntypeCore
@testable import UntypeMac

// A meeting's live transcription that loses its connection (FR-116): the
// loss is told once, and an ending asked for is not a loss.

/// A socket a test plays the service on.
private final class Socket: RealtimeWebSocketClient, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers = RealtimeWebSocketHandlers()
    private var texts: [String] = []
    private var binary = 0
    private var closedByUs = false

    var sentTexts: [String] { lock.withLock { texts } }
    var sentBytes: Int { lock.withLock { binary } }
    var isClosed: Bool { lock.withLock { closedByUs } }

    func setHandlers(_ handlers: RealtimeWebSocketHandlers) { lock.withLock { self.handlers = handlers } }
    func connect() async throws {}
    func sendText(_ text: String) async throws { lock.withLock { texts.append(text) } }
    func sendBinary(_ data: Data) async throws { lock.withLock { binary += data.count } }
    func close() { lock.withLock { closedByUs = true } }

    func serviceSays(_ text: String) async { await lock.withLock { handlers }.text(text) }
    func serviceFails(_ message: String) async {
        await lock.withLock { handlers }.error(NSError(domain: "test", code: 57, userInfo: [NSLocalizedDescriptionKey: message]))
    }
    func serviceCloses() async { await lock.withLock { handlers }.closed() }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    var errors: [String] { lock.withLock { kept } }
    func add(_ message: String) { lock.withLock { kept.append(message) } }
}

private func stream(_ socket: Socket, _ heard: Heard) -> MeetingSonioxStream {
    let llm = LLMConfig(enabled: false, provider: .azureOpenAI, model: "m", systemPrompt: "", requestTimeoutMs: 1_000,
                        providerConfig: .azureOpenAI(apiKey: "", endpoint: "", deployment: "m", apiVersion: "v"), verbose: false)
    let options = MeetingRecordingOptions(apiKey: "key", model: "model", endpoint: URL(string: "wss://example.invalid")!, folderRoot: FileManager.default.temporaryDirectory, silenceMinutes: 0, language: .original, llm: llm)
    return MeetingSonioxStream(side: .call, options: options, diarize: true, offsetMs: 0, onSegment: { _ in }, onSpeech: {}, onError: { heard.add($0) }, socket: socket)
}

private let words = #"{"tokens":[{"text":"Hello ","is_final":true,"start_ms":0,"end_ms":300,"speaker":"1"},{"text":"there","is_final":true,"start_ms":300,"end_ms":600,"speaker":"1"}]}"#

@Test func aLostConnectionIsToldOnceAndTheLineBeingSpokenIsKept() async throws {
    let socket = Socket(), heard = Heard()
    let stream = stream(socket, heard)
    try await stream.start()
    await socket.serviceSays(words)
    // The network goes: an error, and then the closing.
    await socket.serviceFails("Socket is not connected")
    await socket.serviceCloses()
    await socket.serviceFails("Socket is not connected")
    #expect(heard.errors == ["Socket is not connected"])

    let pending = stream.abandon()
    #expect(pending?.text == "Hello there" && pending?.side == .call)
    #expect(socket.isClosed)
    // Nothing more goes out on it, and giving it up twice gives nothing twice.
    stream.push(Data(count: 3_200))
    #expect(stream.abandon() == nil)
}

@Test func aStreamClosedOrEndedByTheServiceDuringTheMeetingIsALossToo() async throws {
    let closed = Socket(), heardClosed = Heard()
    let first = stream(closed, heardClosed)
    try await first.start()
    await closed.serviceCloses()
    #expect(heardClosed.errors == ["the connection was closed"])

    let ended = Socket(), heardEnded = Heard()
    let second = stream(ended, heardEnded)
    try await second.start()
    await ended.serviceSays(#"{"tokens":[],"finished":true}"#)
    await ended.serviceCloses()
    #expect(heardEnded.errors == ["the service ended the stream"])
}

@Test func anEndingThatWasAskedForIsNotALoss() async throws {
    let socket = Socket(), heard = Heard()
    let stream = stream(socket, heard)
    try await stream.start()
    await socket.serviceSays(words)
    async let rest = stream.finish()
    // The service answers the end of the audio, and closes.
    try await Task.sleep(nanoseconds: 100_000_000)
    await socket.serviceSays(#"{"tokens":[],"finished":true}"#)
    await socket.serviceCloses()
    #expect(await rest.map(\.text) == ["Hello there"])
    #expect(heard.errors.isEmpty)

    // The stream in use changes hands through its slot.
    let slot = MeetingStreamSlot()
    #expect(slot.current == nil)
    slot.push(Data(count: 10))
    #expect(slot.replace(with: stream) == nil)
    #expect(slot.replace(with: nil) === stream && slot.current == nil)
}

@Test func theWaitBeforeConnectingAgainGrowsUnlessTheStreamHeld() {
    var wait = MeetingReconnectWait()
    // A stream that held for the meeting so far is replaced at once; failed tries wait longer and longer.
    #expect(wait.next(streamWasUpFor: 4_000) == 0)
    #expect((0..<7).map { _ in wait.next(streamWasUpFor: nil) } == [1, 2, 4, 8, 16, 30, 30])
    // A service that takes the connection and gives the stream up at once does not start the waits again.
    #expect(wait.next(streamWasUpFor: 2) == 30)
    // After a stream that held, the next loss is answered at once again.
    #expect(wait.next(streamWasUpFor: 600) == 0)
    #expect(wait.next(streamWasUpFor: 0.5) == 1)
}

@Test func aStreamTheServiceRefusesIsKnownAsLostEvenWhenNobodyListens() async throws {
    let socket = Socket(), heard = Heard()
    let stream = stream(socket, heard)
    try await stream.start()
    #expect(!stream.isLost)
    await socket.serviceSays(#"{"error_code":401,"error_message":"Invalid API key."}"#)
    await socket.serviceCloses()
    #expect(stream.isLost && heard.errors == ["Invalid API key."])
    // An ending asked for is not a loss.
    let other = Socket()
    let asked = UntypeMacTests_stream(other)
    try await asked.start()
    async let rest = asked.finish()
    try await Task.sleep(nanoseconds: 50_000_000)
    await other.serviceCloses()
    _ = await rest
    #expect(!asked.isLost)
}

private func UntypeMacTests_stream(_ socket: Socket) -> MeetingSonioxStream {
    stream(socket, Heard())
}
