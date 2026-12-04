import Foundation
import Testing
@testable import UntypeCore
@testable import UntypeMac

// FR-90, plan-082: talking about a video with a voice model.

private func object(_ json: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

// The messages are as the two services sent them on 2026-11-29 (shortened).

@Test func geminiMessagesBecomeEvents() {
    func events(_ json: String) -> [LiveVoiceEvent] { LiveVoiceWire.geminiEvents(Data(json.utf8)) }
    #expect(events(#"{"setupComplete":{}}"#) == [.ready])
    #expect(events(#"{"sessionResumptionUpdate":{"newHandle":"94eb4c2c","resumable":true}}"#) == [.resumeHandle("94eb4c2c")])
    #expect(events(#"{"voiceActivity":{"type":"ACTIVITY_START","audioOffset":"0.200s"}}"#).isEmpty)
    #expect(events(#"{"voiceActivity":{"type":"ACTIVITY_END","audioOffset":"5.080s"}}"#) == [.userSpeechEnded])
    #expect(events(#"{"goAway":{"timeLeft":"5s"}}"#) == [.goingAway])
    #expect(events(#"{"toolCall":{"functionCalls":[{"name":"web_search","args":{"query":"latest stable version of Swift"},"id":"call_29"}]}}"#)
        == [.toolCalls([LiveVoiceToolCall(id: "call_29", name: "web_search", arguments: #"{"query":"latest stable version of Swift"}"#)])])
    let pcm = Data([1, 0, 2, 0])
    #expect(events(#"{"serverContent":{"inputTranscription":{"text":"Ποια "},"outputTranscription":{"text":"Τα τρία"},"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"\#(pcm.base64EncodedString())"}}]},"turnComplete":true}}"#)
        == [.userText("Ποια ", id: nil, replaces: false), .modelText("Τα τρία"), .audio(pcm, item: nil), .turnComplete])
    #expect(events(#"{"serverContent":{"interrupted":true}}"#) == [.interrupted])
    #expect(events(#"{"serverContent":{"generationComplete":true}}"#).isEmpty)
    #expect(events("not json").isEmpty)
}

@Test func openAIMessagesBecomeEvents() {
    func events(_ json: String) -> [LiveVoiceEvent] { LiveVoiceWire.openAIEvents(Data(json.utf8)) }
    #expect(events(#"{"type":"session.created"}"#).isEmpty)
    #expect(events(#"{"type":"session.updated"}"#) == [.ready])
    #expect(events(#"{"type":"input_audio_buffer.speech_started"}"#) == [.userSpeechStarted])
    #expect(events(#"{"type":"input_audio_buffer.committed","item_id":"item_1"}"#) == [.userTurn(id: "item_1")])
    #expect(events(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","transcript":"Ψάξε στο web"}"#) == [.userText("Ψάξε στο web", id: "item_1", replaces: true)])
    #expect(events(#"{"type":"response.output_audio_transcript.delta","delta":"Οκ"}"#) == [.modelText("Οκ")])
    #expect(events(#"{"type":"response.output_audio.delta","item_id":"item_2","delta":"AQAC"}"#) == [.audio(Data([1, 0, 2]), item: "item_2")])
    #expect(events(#"{"type":"response.done","response":{"status":"completed","output":[{"type":"message"},{"type":"function_call","name":"web_page","call_id":"call_7","arguments":"{\"number\":3}"}]}}"#)
        == [.toolCalls([LiveVoiceToolCall(id: "call_7", name: "web_page", arguments: #"{"number":3}"#)])])
    #expect(events(#"{"type":"response.done","response":{"status":"completed","output":[{"type":"message"}]}}"#) == [.turnComplete])
    #expect(events(#"{"type":"error","error":{"message":"Invalid value"}}"#) == [.failure("Invalid value")])
}

@Test func whatIsSentToTheModelsHasTheInstructionTheToolsAndTheResults() {
    let gemini = object(LiveVoiceWire.geminiSetup(model: "gemini-example", instruction: "Talk.", tools: WebSearchTool.tools, resumeHandle: "h1"))["setup"] as? [String: Any]
    #expect(gemini?["model"] as? String == "models/gemini-example")
    #expect((gemini?["sessionResumption"] as? [String: Any])?["handle"] as? String == "h1")
    let declared = ((gemini?["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
    #expect(declared == ["web_search", "web_page"])
    #expect(object(LiveVoiceWire.geminiSetup(model: "models/x", instruction: "", tools: [], resumeHandle: nil))["setup"].flatMap { ($0 as? [String: Any])?["tools"] } == nil)

    let openAI = object(LiveVoiceWire.openAISetup(instruction: "Talk.", tools: WebSearchTool.tools, transcriptionModel: "transcribe-example"))["session"] as? [String: Any]
    #expect(openAI?["instructions"] as? String == "Talk.")
    #expect((openAI?["tools"] as? [[String: Any]])?.map { $0["type"] as? String } == ["function", "function"])
    let input = (openAI?["audio"] as? [String: Any])?["input"] as? [String: Any]
    #expect((input?["transcription"] as? [String: Any])?["model"] as? String == "transcribe-example")
    #expect((input?["format"] as? [String: Any])?["rate"] as? Int == 24_000)

    let call = LiveVoiceToolCall(id: "c1", name: "web_search", arguments: "{}")
    let response = ((object(LiveVoiceWire.geminiToolResults([(call, #"{"results":[]}"#)]))["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])?.first
    #expect(response?["id"] as? String == "c1")
    #expect((response?["response"] as? [String: Any])?["results"] != nil)
    let sent = LiveVoiceWire.openAIToolResults([(call, #"{"results":[]}"#)]).map(object)
    #expect(sent.map { $0["type"] as? String } == ["conversation.item.create", "response.create"])
    #expect((sent[0]["item"] as? [String: Any])?["call_id"] as? String == "c1")
    let truncate = object(LiveVoiceWire.openAITruncate(item: "item_2", playedMilliseconds: 1_250))
    #expect(truncate["audio_end_ms"] as? Int == 1_250)
    #expect(truncate["item_id"] as? String == "item_2")
}

/// A made-up search service: five results, pages of 3,000 characters.
private final class SearchService: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    var calls: [String] { lock.withLock { paths } }

    func http(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.lastPathComponent
        let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        lock.withLock { paths.append(path) }
        let answer: [String: Any]
        if path == "search" {
            let count = body["max_results"] as? Int ?? 0
            answer = ["results": (1...max(1, count)).map { ["title": "Page \($0)", "url": "https://example.com/\($0)", "content": "Extract \($0)"] }]
        } else {
            answer = ["results": (body["urls"] as? [String] ?? []).filter { !$0.hasSuffix("/2") }.map { ["url": $0, "raw_content": String(repeating: "x", count: 3_000)] }]
        }
        return (try JSONSerialization.data(withJSONObject: answer), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func aSearchListsResultsWithTheContentOfTheFirstOnesAndGivesAnotherOnRequest() async throws {
    let service = SearchService()
    let tool = WebSearchTool(apiKey: "k", settings: try WebSearchSettings(results: 5, contents: 2, characters: 1_000), http: service.http)

    let found = object(await tool.run(name: "web_search", arguments: #"{"query":"a made-up question"}"#))
    let results = found["results"] as? [[String: Any]] ?? []
    #expect(results.map { $0["number"] as? Int } == [1, 2, 3, 4, 5])
    #expect((results[0]["content"] as? String)?.hasSuffix("[cut: 1000 of 3000 characters]") == true)
    // The second page could not be read: said, not left out.
    #expect(results[1]["content"] as? String == "[the page could not be read]")
    #expect(results[2]["content"] == nil)
    #expect((found["note"] as? String)?.contains("first 2 of 5") == true)

    // Another result's content, by number or by address; the settings changed meanwhile.
    tool.settings = try WebSearchSettings(results: 3, contents: 0, characters: 5_000)
    #expect((object(await tool.run(name: "web_page", arguments: #"{"number":4}"#))["content"] as? String)?.count == 3_000)
    #expect(object(await tool.run(name: "web_page", arguments: #"{"url":"https://example.com/5"}"#))["url"] as? String == "https://example.com/5")
    #expect(object(await tool.run(name: "web_page", arguments: #"{"url":"https://example.org/elsewhere"}"#))["error"] != nil)
    #expect(object(await tool.run(name: "web_page", arguments: #"{"number":9}"#))["error"] != nil)
    #expect(object(await tool.run(name: "web_search", arguments: "{}"))["error"] != nil)

    let fewer = object(await tool.run(name: "web_search", arguments: #"{"query":"again"}"#))["results"] as? [[String: Any]] ?? []
    #expect(fewer.count == 3)
    #expect(fewer.allSatisfy { $0["content"] == nil })
    // No page is read when none is asked for.
    #expect(service.calls == ["search", "extract", "extract", "extract", "search"])
}

@Test func searchSettingsAreCheckedAndNoneIsAssumed() throws {
    #expect(throws: VideoDigestError.self) { try WebSearchSettings(results: 0, contents: 0, characters: 1_000) }
    #expect(throws: VideoDigestError.self) { try WebSearchSettings(results: 3, contents: 4, characters: 1_000) }
    #expect(throws: VideoDigestError.self) { try WebSearchSettings(results: 3, contents: 1, characters: 100) }

    let all = [
        "UNTYPE_VIDEO_TALK_PROVIDER": "gemini", "UNTYPE_VIDEO_TALK_GEMINI_MODEL": "gemini-example", "GOOGLE_API_KEY": "g",
        "UNTYPE_VIDEO_TALK_OPENAI_MODEL": "realtime-example", "UNTYPE_VIDEO_TALK_OPENAI_TRANSCRIPTION_MODEL": "transcribe-example", "OPENAI_API_KEY": "o",
        "TAVILY_API_KEY": "t", "UNTYPE_WEB_SEARCH_RESULTS": "5", "UNTYPE_WEB_SEARCH_CONTENTS": "2", "UNTYPE_WEB_SEARCH_CONTENT_CHARACTERS": "6000"
    ]
    let gemini = try VideoConversationSettings.load(all)
    #expect(gemini.provider == .gemini)
    #expect(gemini.model == "gemini-example")
    #expect(gemini.transcriptionModel == nil)
    #expect(gemini.search == (try WebSearchSettings(results: 5, contents: 2, characters: 6_000)))
    let openAI = try VideoConversationSettings.load(all, provider: .openai)
    #expect(openAI.apiKey == "o")
    #expect(openAI.transcriptionModel == "transcribe-example")

    // Every missing setting of the chosen model is named at once; the other model's are not asked for.
    var partial = all
    for key in ["UNTYPE_VIDEO_TALK_GEMINI_MODEL", "TAVILY_API_KEY", "UNTYPE_WEB_SEARCH_CONTENTS", "OPENAI_API_KEY"] { partial[key] = nil }
    do {
        _ = try VideoConversationSettings.load(partial)
        Issue.record("the missing settings were not refused")
    } catch {
        let message = error.localizedDescription
        #expect(message.contains("UNTYPE_VIDEO_TALK_GEMINI_MODEL, TAVILY_API_KEY, UNTYPE_WEB_SEARCH_CONTENTS"))
        #expect(!message.contains("OPENAI_API_KEY"))
    }
    #expect(throws: VideoDigestError.self) { try VideoConversationSettings.load(all.merging(["UNTYPE_VIDEO_TALK_PROVIDER": "someone"]) { $1 }) }
    #expect(throws: VideoDigestError.self) { try VideoConversationSettings.load(all.filter { $0.key != "UNTYPE_VIDEO_TALK_PROVIDER" }) }
    #expect(VideoConversationSettings.provider(in: [:]) == nil)
}

@Test func theModelGetsTheTranscriptInTimedLines() {
    func segment(_ second: Int, _ text: String, speaker: String? = nil) -> MeetingSegment {
        MeetingSegment(startMs: second * 1000, endMs: second * 1000 + 4000, side: .call, speaker: speaker, language: "en", text: text)
    }
    #expect(VideoConversationContext.transcript([segment(0, "so today"), segment(5, "we talk"), segment(65, "about the release")]) == "[0:00] so today we talk\n[1:05] about the release")
    #expect(VideoConversationContext.transcript([segment(0, "hello", speaker: "1"), segment(4, "hi", speaker: "2")]) == "[0:00] (Speaker 1) hello\n[0:04] (Speaker 2) hi")
    let instruction = VideoConversationContext.instruction(title: "A made-up talk", transcript: "[0:00] words", tools: WebSearchTool.tools)
    #expect(instruction.contains("VIDEO: A made-up talk"))
    #expect(instruction.contains("web_search"))
    #expect(instruction.hasSuffix("TRANSCRIPT\n[0:00] words"))
    #expect(!VideoConversationContext.instruction(title: "", transcript: "", tools: []).contains("web_search"))
    #expect(VideoConversationContext.estimatedTokens(String(repeating: "a", count: 300)) == 100)
    #expect(VideoConversationContext.estimatedTokens(String(repeating: "α", count: 300)) == 200)
}

@Test func whatIsPlayedIsHandedToTheEchoCancellerInOrderWithSilenceBetween() {
    var timeline = LiveVoiceReferenceTimeline(sampleRate: 1_000)
    // The first call starts the stream 0.2 s before it.
    #expect(timeline.take(upTo: 10.0)?.samples == [Int16](repeating: 0, count: 200))
    timeline.schedule([5, 5, 5, 5], at: 10.010)
    timeline.schedule([7, 7], at: 10.014)
    let first = timeline.take(upTo: 10.012)
    #expect(first?.start == 10.0)
    #expect(first?.samples == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 5])
    // Stopped at 10.015: the second piece was to play until 10.016.
    timeline.drop(after: 10.015)
    #expect(timeline.take(upTo: 10.018)?.samples == [5, 5, 7, 0, 0, 0])
    #expect(timeline.take(upTo: 10.018) == nil)
    #expect(LiveVoiceReferenceTimeline.doubled([0, 100, 200]) == [0, 50, 100, 150, 200, 200])
    #expect(LiveVoiceReferenceTimeline.halved([0, 100, 200, 400, 9]) == [50, 300])
}

@MainActor @Test func aToolResultIsShownWithoutItsContent() {
    let output = #"{"results":[{"number":1,"title":"Page 1","url":"https://example.com/1","content":"abcdef"},{"number":2,"title":"Page 2","url":"https://example.com/2"}]}"#
    #expect(VideoConversation.summary(of: output) == "1. Page 1 — https://example.com/1 [content: 6 characters]\n2. Page 2 — https://example.com/2")
    #expect(VideoConversation.summary(of: #"{"error":"The page could not be read."}"#) == "Failed: The page could not be read.")
    #expect(VideoConversation.summary(of: #"{"url":"https://example.com/3","content":"abc"}"#) == "https://example.com/3 [content: 3 characters]")
}
