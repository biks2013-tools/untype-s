import Foundation
import Testing
@testable import UntypeCore

private let frame = LiveVoiceBargeInGate.frameSamples

/// `milliseconds` of a tone at `amplitude` (0 to 1), PCM16.
private func tone(_ milliseconds: Int, amplitude: Double) -> Data {
    let count = LiveVoice.sampleRate * milliseconds / 1000
    var samples = [Int16](repeating: 0, count: count)
    for index in 0..<count {
        samples[index] = Int16(amplitude * 32_000 * sin(Double(index) * 2 * .pi * 220 / Double(LiveVoice.sampleRate)))
    }
    return samples.withUnsafeBufferPointer { Data(buffer: $0) }
}

private func silence(_ milliseconds: Int) -> Data {
    Data(count: LiveVoice.sampleRate * milliseconds / 1000 * 2)
}

private func isSilent(_ data: Data) -> Bool {
    data.allSatisfy { $0 == 0 }
}

@Test func gatePassesTheMicrophoneUnchangedWhenTheModelIsSilent() {
    var gate = LiveVoiceBargeInGate()
    // Odd lengths too, as iOS gives them.
    for chunk in [tone(37, amplitude: 0.3), silence(100), tone(5, amplitude: 0.01), Data([1, 2])] {
        let out = gate.process(chunk, guarding: false)
        #expect(out.send == chunk)
        #expect(out.report == nil)
    }
}

@Test func gateHoldsBackAShortSoundWhileTheModelSpeaks() {
    var gate = LiveVoiceBargeInGate()
    var sent = Data()
    for chunk in [silence(100), tone(60, amplitude: 0.3), silence(400), tone(40, amplitude: 0.5), silence(200)] {
        sent += gate.process(chunk, guarding: true).send
    }
    #expect(isSilent(sent))
    #expect(sent.count == silence(800).count)
    let finished = gate.process(silence(20), guarding: false)
    #expect(finished.report?.heldBack == 2)
    #expect(finished.report?.openedAfterMilliseconds == nil)
    #expect((finished.report?.loudestHeldBackDecibels ?? -120) > -12)
    // The report comes once.
    #expect(gate.process(silence(20), guarding: false).report == nil)
}

@Test func gateLetsSpeechThroughWithItsBeginning() {
    var gate = LiveVoiceBargeInGate()
    let speech = tone(400, amplitude: 0.2)
    var sent = Data()
    // In uneven pieces, as the microphone gives them.
    var offset = 0
    for size in [1_000, 3_333, 7_000, 2_222, 5_645] {
        let end = min(speech.count, offset + size)
        sent += gate.process(speech.subdata(in: offset..<end), guarding: true).send
        offset = end
    }
    sent += gate.process(speech.subdata(in: offset..<speech.count), guarding: true).send
    // 180 ms went as silence; the 20 ms frame that opened the gate is sent
    // with the 180 ms held back, then the rest.
    let silentPart = frame * 2 * 9
    #expect(isSilent(sent.prefix(silentPart)))
    #expect(sent.dropFirst(silentPart).prefix(speech.count) == speech)
    #expect(sent.count == silentPart + speech.count)
    let report = gate.process(Data(), guarding: false).report
    #expect(report?.openedAfterMilliseconds == 200)
    #expect(report?.heldBack == 0)
}

@Test func gateIgnoresAQuietRoom() {
    var gate = LiveVoiceBargeInGate()
    var sent = Data()
    for _ in 0..<20 {
        sent += gate.process(tone(50, amplitude: 0.005), guarding: true).send
    }
    #expect(isSilent(sent))
    #expect(gate.process(Data(), guarding: false).report == LiveVoiceBargeInGate.Report())
}

@Test func openAISetupSendsTheNoiseFilterOnlyWhenAsked() {
    func input(_ text: String) -> [String: Any]? {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        return (((object?["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"]) as? [String: Any]
    }
    #expect(input(LiveVoiceWire.openAISetup(instruction: "", tools: [], transcriptionModel: "t"))?["noise_reduction"] == nil)
    let far = input(LiveVoiceWire.openAISetup(instruction: "", tools: [], transcriptionModel: "t", noiseReduction: .farField))
    #expect((far?["noise_reduction"] as? [String: Any])?["type"] as? String == "far_field")
    #expect((far?["turn_detection"] as? [String: Any])?["type"] as? String == "semantic_vad")
    let near = input(LiveVoiceWire.openAISetup(instruction: "", tools: [], transcriptionModel: "t", noiseReduction: .nearField))
    #expect((near?["noise_reduction"] as? [String: Any])?["type"] as? String == "near_field")
}

// A written conversation (FR-101).

private func parsed(_ text: String) -> [String: Any] {
    ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]) ?? [:]
}

@Test func aTypedMessageIsAUserTurnTheModelAnswers() {
    let openAI = LiveVoiceWire.openAIText("Γεια").map(parsed)
    #expect(openAI.count == 2)
    let item = openAI[0]["item"] as? [String: Any]
    #expect(openAI[0]["type"] as? String == "conversation.item.create")
    #expect(item?["role"] as? String == "user")
    #expect((item?["content"] as? [[String: Any]])?.first?["type"] as? String == "input_text")
    #expect((item?["content"] as? [[String: Any]])?.first?["text"] as? String == "Γεια")
    #expect(openAI[1]["type"] as? String == "response.create")

    let content = parsed(LiveVoiceWire.geminiText("Γεια"))["clientContent"] as? [String: Any]
    let turn = (content?["turns"] as? [[String: Any]])?.first
    #expect(content?["turnComplete"] as? Bool == true)
    #expect(turn?["role"] as? String == "user")
    #expect((turn?["parts"] as? [[String: Any]])?.first?["text"] as? String == "Γεια")
}

@Test func openAIAnswersInTextOnlyWhenTheConversationIsWritten() {
    func modalities(_ text: String) -> [String]? {
        (parsed(text)["session"] as? [String: Any])?["output_modalities"] as? [String]
    }
    #expect(modalities(LiveVoiceWire.openAISetup(instruction: "", tools: [], transcriptionModel: "t")) == ["audio"])
    #expect(modalities(LiveVoiceWire.openAISetup(instruction: "", tools: [], transcriptionModel: "t", textOnly: true)) == ["text"])
    let piece = #"{"type":"response.output_text.delta","delta":"Καλη"}"#
    #expect(LiveVoiceWire.openAIEvents(Data(piece.utf8)) == [.modelText("Καλη")])
}
