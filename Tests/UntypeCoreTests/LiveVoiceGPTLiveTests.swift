import Foundation
import Testing
@testable import UntypeCore

private func object(_ message: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any] ?? [:]
}

/// 100 ms of sound at 24 kHz whose every sample is `level`.
private func sound(_ level: Int16) -> Data {
    var data = Data()
    for _ in 0..<2_400 {
        withUnsafeBytes(of: level.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

private func delta(_ level: Int16) -> Data {
    Data(#"{"type":"session.output_audio.delta","delta":"\#(sound(level).base64EncodedString())"}"#.utf8)
}

private let tool = LiveVoiceTool(name: "current_time", description: "The time now.", parameters: [], required: [])

@Test func gptLiveIsStartedWithTheRulesForTheVoiceAndEverythingForTheBackend() {
    let instruction = ["You discuss a video with the user, by voice.", "Keep answers short.", "", "VIDEO: An example talk", "TRANSCRIPT", "[00:00] The secret word is orange."].joined(separator: "\n")
    let session = object(LiveVoiceWire.liveSetup(model: "live-example", backendModel: "backend-example", instruction: instruction, tools: [tool], voice: "marin", pace: .slower))["session"] as? [String: Any]
    #expect(session?["model"] as? String == "live-example")
    #expect(((session?["audio"] as? [String: Any])?["output"] as? [String: Any])?["voice"] as? String == "marin")
    #expect(((session?["audio"] as? [String: Any])?["format"] as? [String: Any])?["rate"] as? Int == 24_000)

    let voice = session?["instructions"] as? String ?? ""
    #expect(voice.hasPrefix(LiveVoicePace.slower.instruction))
    #expect(voice.contains("Keep answers short.") && voice.contains("VIDEO: An example talk"))
    #expect(!voice.contains("secret word"))

    let delegation = session?["delegation"] as? [String: Any]
    #expect(delegation?["type"] as? String == "responses")
    let backend = delegation?["responses"] as? [String: Any]
    #expect(backend?["model"] as? String == "backend-example")
    #expect((backend?["instructions"] as? String)?.contains("The secret word is orange.") == true)
    #expect(backend?["parallel_tool_calls"] as? Bool == false)
    let declared = (backend?["tools"] as? [[String: Any]])?.first
    #expect(declared?["type"] as? String == "function" && declared?["name"] as? String == "current_time")

    // No voice chosen: none is named, the service uses its own.
    let plain = object(LiveVoiceWire.liveSetup(model: "m", backendModel: "b", instruction: "Talk.", tools: [], voice: nil, pace: nil))["session"] as? [String: Any]
    #expect((plain?["audio"] as? [String: Any])?["output"] == nil)
    #expect((plain?["instructions"] as? String)?.hasPrefix("You are the voice") == true)
}

@Test func theRulesForTheVoiceOfGPTLiveStayUnderItsLimit() {
    let long = String(repeating: "Κανόνας της συνομιλίας που επαναλαμβάνεται. ", count: 3_000)
    let voice = LiveVoiceWire.liveInstruction(long, pace: nil)
    #expect(voice.utf8.count < LiveVoiceWire.liveInstructionBytes + 2_000)
}

@Test func gptLiveSilenceIsDroppedAndEndsTheAnswer() {
    var reader = LiveVoiceLiveReader()
    #expect(reader.events(Data(#"{"type":"session.started","session":{"id":"live_1"}}"#.utf8)) == [.ready])
    // Silence before anything was said is not played.
    #expect(reader.events(delta(0)).isEmpty)
    #expect(reader.events(delta(6_000)) == [.audio(sound(6_000), item: nil)])
    // A pause inside the answer is played as it was spoken (0.7 s kept)…
    for _ in 0..<7 {
        #expect(reader.events(delta(0)) == [.audio(sound(0), item: nil)])
    }
    // …and a longer one ends the answer, once.
    #expect(reader.events(delta(0)) == [.turnComplete])
    #expect(reader.events(delta(0)).isEmpty)
    #expect(reader.events(delta(40)).isEmpty)
    #expect(reader.events(delta(6_000)) == [.audio(sound(6_000), item: nil)])
}

@Test func gptLiveWordsAndTheBackendsCallsAreRead() {
    var reader = LiveVoiceLiveReader()
    #expect(reader.events(Data(#"{"type":"session.input_transcript.delta","delta":" Γεια σου.","start_ms":0,"end_ms":900}"#.utf8)) == [.userText(" Γεια σου.", id: nil, replaces: false)])
    #expect(reader.events(Data(#"{"type":"session.output_transcript.delta","delta":" Μισό λεπτάκι."}"#.utf8)) == [.modelText(" Μισό λεπτάκι.")])
    #expect(reader.events(Data(#"{"type":"session.delegation.created","offset_ms":3400,"delegation":{"id":"item_1","type":"delegation","response_id":"resp_1","target":"responses"}}"#.utf8)).isEmpty)

    func nested(_ event: String) -> Data {
        Data(#"{"type":"response.event","delegation_id":"item_1","event":\#(event)}"#.utf8)
    }
    #expect(reader.events(nested(#"{"type":"response.created","response":{"id":"resp_1","output":[]}}"#)).isEmpty)
    #expect(reader.events(nested(#"{"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"rs_1","summary":[]}}"#)).isEmpty)
    #expect(reader.events(nested(#"{"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","id":"fc_1","call_id":"call_1","name":"current_time","arguments":"{}","status":"completed"}}"#)).isEmpty)
    #expect(reader.events(nested(#"{"type":"response.output_item.done","output_index":2,"item":{"type":"function_call","id":"fc_2","call_id":"call_2","name":"web_search","arguments":"{\"query\":\"x\"}","status":"completed"}}"#)).isEmpty)
    // While a tool is running, a long silence does not end the answer.
    _ = reader.events(delta(6_000))
    for _ in 0..<12 {
        #expect(!reader.events(delta(0)).contains(.turnComplete))
    }
    // Both calls of the response come together, when it is complete.
    #expect(reader.events(nested(#"{"type":"response.completed","response":{"id":"resp_1","output":[]}}"#)) == [.toolCalls([
        LiveVoiceToolCall(id: "call_1", name: "current_time", arguments: "{}"),
        LiveVoiceToolCall(id: "call_2", name: "web_search", arguments: #"{"query":"x"}"#)
    ])])
    // The next response has no calls: nothing to run.
    #expect(reader.events(nested(#"{"type":"response.created","response":{"id":"resp_2"}}"#)).isEmpty)
    #expect(reader.events(nested(#"{"type":"response.output_item.done","output_index":0,"item":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Τώρα είναι 10:42."}]}}"#)).isEmpty)
    #expect(reader.events(nested(#"{"type":"response.completed","response":{"id":"resp_2","output":[]}}"#)).isEmpty)

    #expect(reader.events(Data(#"{"type":"error","error":{"code":"invalid_value","message":"Instructions must not exceed 16384 tokens."}}"#.utf8)) == [.failure("Instructions must not exceed 16384 tokens.")])
}

@Test func gptLiveGetsEachResultAndThenTheRequestToGoOn() {
    let calls = [LiveVoiceToolCall(id: "call_1", name: "current_time", arguments: "{}"), LiveVoiceToolCall(id: "call_2", name: "web_search", arguments: "{}")]
    let sent = LiveVoiceWire.liveToolResults([(calls[0], #"{"time":"10:42"}"#), (calls[1], #"{"results":[]}"#)]).map(object)
    #expect(sent.map { $0["type"] as? String } == ["response.item.create", "response.item.create", "response.create"])
    #expect((sent[0]["item"] as? [String: Any])?["call_id"] as? String == "call_1")
    #expect((sent[1]["item"] as? [String: Any])?["type"] as? String == "function_call_output")
    #expect(object(LiveVoiceWire.liveAudio(Data([1, 2])))["type"] as? String == "session.input_audio.append")
    let typed = object(LiveVoiceWire.liveText("Καλημέρα"))
    #expect(typed["type"] as? String == "session.thinking.append" && typed["delegation_id"] is NSNull)
}

@Test func theVoiceAndTheSpeedOfRealtimeAreSentOnlyWhenChosen() {
    let plain = (object(LiveVoiceWire.openAISetup(instruction: "Talk.", tools: [], transcriptionModel: "t"))["session"] as? [String: Any])?["audio"] as? [String: Any]
    #expect((plain?["output"] as? [String: Any])?.keys.sorted() == ["format"])
    let chosen = (object(LiveVoiceWire.openAISetup(instruction: "Talk.", tools: [], transcriptionModel: "t", voice: "cedar", pace: .faster))["session"] as? [String: Any])?["audio"] as? [String: Any]
    #expect((chosen?["output"] as? [String: Any])?["voice"] as? String == "cedar")
    #expect((chosen?["output"] as? [String: Any])?["speed"] as? Double == 1.25)
    // Gemini has no setting for it: the pace is the first line of its instruction.
    let gemini = object(LiveVoiceWire.geminiSetup(model: "g", instruction: "Talk.", tools: [], resumeHandle: nil, pace: .slightlySlower))["setup"] as? [String: Any]
    let parts = (gemini?["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]]
    #expect(parts?.first?["text"] as? String == LiveVoicePace.slightlySlower.instruction + "\nTalk.")
}

@Test func aGPTLiveConversationIsSavedSoThatAnOlderBuildReadsIt() throws {
    #expect(LiveVoiceProvider.openaiLive.recorded == .openai)
    #expect(LiveVoiceProvider.gemini.recorded == .gemini && LiveVoiceProvider.azure.recorded == .azure)
    #expect(LiveVoiceProvider(rawValue: "openai-live") == .openaiLive)
    let settings = try VideoConversationSettings.load([
        "UNTYPE_VIDEO_TALK_PROVIDER": "openai-live", "UNTYPE_VIDEO_TALK_OPENAI_LIVE_MODEL": "live-example", "UNTYPE_VIDEO_TALK_OPENAI_LIVE_BACKEND_MODEL": "backend-example", "OPENAI_API_KEY": "k",
        "TAVILY_API_KEY": "t", "UNTYPE_WEB_SEARCH_RESULTS": "5", "UNTYPE_WEB_SEARCH_CONTENTS": "2", "UNTYPE_WEB_SEARCH_CONTENT_CHARACTERS": "4000"
    ])
    #expect(settings.provider == .openaiLive && settings.model == "live-example" && settings.backendModel == "backend-example")
}
