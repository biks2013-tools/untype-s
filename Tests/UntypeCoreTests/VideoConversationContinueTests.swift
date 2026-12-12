import Foundation
import Testing
@testable import UntypeCore

// FR-95, plan-086: going on with an earlier conversation; OpenAI's realtime
// models on Azure (Microsoft Foundry).

private func settings(_ provider: LiveVoiceProvider = .openai) throws -> VideoConversationSettings {
    VideoConversationSettings(provider: provider, model: "a-model", apiKey: "k", transcriptionModel: "t", searchKey: "s", search: try WebSearchSettings(results: 3, contents: 1, characters: 1_000))
}

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("untype-continue-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private let earlierRecord = VideoConversationRecord(provider: .gemini, model: "old-model", started: Date(timeIntervalSince1970: 1_000_000), turns: [
    VideoConversationTurn(id: 0, role: .user, text: "What is the release about?", at: Date(timeIntervalSince1970: 1_000_010)),
    VideoConversationTurn(id: 0, role: .model, text: "It is about the new parser.", at: Date(timeIntervalSince1970: 1_000_020)),
    VideoConversationTurn(id: 5, role: .tool, text: "web_search {\"query\":\"parser\"}\n1. A page — https://example.com/1", at: Date(timeIntervalSince1970: 1_000_030)),
    VideoConversationTurn(id: 7, role: .model, text: "The page says it is faster.", at: Date(timeIntervalSince1970: 1_000_040))
])

@MainActor @Test func aContinuedConversationGoesOnInTheSameFileWithWhatWasSaid() throws {
    let kept = try temporaryFolder()
    let search = WebSearchTool(apiKey: "s", settings: try WebSearchSettings(results: 3, contents: 1, characters: 1_000))
    let fresh = VideoConversation(title: "A video", instruction: "BASE", toolbox: search, search: search, keptIn: kept, settings: try settings(), audio: LiveVoiceFileAudio())
    // A name no start would make here (another time zone's, say).
    let earlierFile = kept.appendingPathComponent("2026-01-02-03-04-05.json")
    let saved = VideoConversationRecord.Saved(file: earlierFile, record: earlierRecord)
    try Data("<html></html>".utf8).write(to: kept.appendingPathComponent("2026-01-02-03-04-05-document-2.html"))
    let continued = VideoConversation(title: "A video", instruction: "BASE", toolbox: search, search: search, keptIn: kept, settings: try settings(), audio: LiveVoiceFileAudio(), continuing: saved)

    // The same file as the earlier one: its own name is kept.
    #expect(continued.file == earlierFile)
    #expect(fresh.file != continued.file)
    // The turns are shown again, numbered anew (ids must be unique).
    #expect(continued.turns.map(\.text) == earlierRecord.turns.map(\.text))
    #expect(continued.turns.map(\.id) == [0, 1, 2, 3])
    // The model is told what was said, after its own instruction.
    #expect(continued.instruction.hasPrefix("BASE\n"))
    #expect(continued.instruction.contains("EARLIER IN THIS CONVERSATION"))
    #expect(continued.instruction.contains("User: What is the release about?\nYou: It is about the new parser.\n(Tool) web_search"))
    #expect(!continued.instruction.contains("open_video"))
    #expect(fresh.instruction == "BASE")

    // In a new file when asked (a copy of the agent's conversation kept with a video).
    let apart = VideoConversation(title: "", instruction: "", toolbox: search, search: search, keptIn: kept, settings: try settings(), audio: LiveVoiceFileAudio(), continuing: saved, sameFile: false)
    #expect(apart.file != earlierFile)
    #expect(apart.turns.count == 4)
}

@Test func theEarlierTurnsKeepToTheRoomLeftAndTheLatestStay() {
    let long = (0..<10).map { VideoConversationTurn(id: $0, role: $0 % 2 == 0 ? .user : .model, text: "turn \($0) " + String(repeating: "x", count: 300), at: Date()) }
    let text = VideoConversationContext.earlier(long, started: Date(), agent: true, tokens: 350)
    #expect(text.contains("turn 9"))
    #expect(text.contains("turn 8"))
    #expect(!text.contains("turn 0 "))
    #expect(text.contains("its oldest part left out"))
    // The agent is told that its lists and transcripts are gone.
    #expect(text.contains("open_video or open_article before you answer"))
    let all = VideoConversationContext.earlier(Array(long.prefix(2)), started: Date(), agent: false, tokens: 10_000)
    #expect(!all.contains("left out"))
    #expect(!all.contains("open_video"))
}

@MainActor @Test func documentsOfAContinuedConversationAreNumberedOnNotWrittenOver() throws {
    let kept = try temporaryFolder()
    for name in ["2026-01-02-10-00-00-document-1.html", "2026-01-02-10-00-00-document-3.html", "2026-01-02-11-00-00-document-7.html", "notes.html"] {
        try Data().write(to: kept.appendingPathComponent(name))
    }
    #expect(VideoConversation.documentsWritten(in: kept, stamp: "2026-01-02-10-00-00") == 3)
    #expect(VideoConversation.documentsWritten(in: kept, stamp: "2026-01-02-12-00-00") == 0)
}

@Test func aRecordWithoutTheAgentsVideosStillReads() throws {
    let old = #"{"provider":"openai","model":"m","started":"2026-11-29T10:00:00Z","turns":[]}"#
    let record = try VideoDigestInbox.decoder.decode(VideoConversationRecord.self, from: Data(old.utf8))
    #expect(record.videos == nil)
    let withVideos = VideoConversationRecord(provider: .azure, model: "d", started: Date(timeIntervalSince1970: 0), turns: [], videos: ["Alpha/One"])
    let again = try VideoDigestInbox.decoder.decode(VideoConversationRecord.self, from: VideoDigestInbox.encoder.encode(withVideos))
    #expect(again.videos == ["Alpha/One"])
    #expect(again.provider == .azure)
}

@Test func azureTakesTheResourcesAddressAndTheDeployment() throws {
    #expect(try LiveVoiceWire.azureURL(endpoint: "https://name.openai.azure.com", deployment: "gpt-realtime-2.1").absoluteString
            == "wss://name.openai.azure.com/openai/v1/realtime?model=gpt-realtime-2.1")
    // A trailing slash or a path pasted with the address is dropped.
    #expect(try LiveVoiceWire.azureURL(endpoint: " https://name.services.ai.azure.com/openai/v1/ ", deployment: "voice").absoluteString
            == "wss://name.services.ai.azure.com/openai/v1/realtime?model=voice")
    #expect(throws: VideoDigestError.self) { try LiveVoiceWire.azureURL(endpoint: "name.openai.azure.com", deployment: "voice") }
    #expect(throws: VideoDigestError.self) { try LiveVoiceWire.azureURL(endpoint: "http://name.openai.azure.com", deployment: "voice") }
    #expect((LiveVoiceProvider.azure.wire == .realtime))
    #expect((LiveVoiceProvider.openai.wire == .realtime))
    #expect(!(LiveVoiceProvider.gemini.wire == .realtime))
}

@Test func azureSettingsAreItsOwnAndNoneIsAssumed() throws {
    let all = [
        "UNTYPE_VIDEO_TALK_PROVIDER": "azure",
        "UNTYPE_VIDEO_TALK_AZURE_ENDPOINT": "https://name.openai.azure.com",
        "UNTYPE_VIDEO_TALK_AZURE_DEPLOYMENT": "voice-deployment",
        "UNTYPE_VIDEO_TALK_AZURE_TRANSCRIPTION_DEPLOYMENT": "transcribe-deployment",
        "UNTYPE_VIDEO_TALK_AZURE_API_KEY": "a",
        "AZURE_OPENAI_API_KEY": "chat-key",
        "TAVILY_API_KEY": "t", "UNTYPE_WEB_SEARCH_RESULTS": "5", "UNTYPE_WEB_SEARCH_CONTENTS": "2", "UNTYPE_WEB_SEARCH_CONTENT_CHARACTERS": "6000"
    ]
    let azure = try VideoConversationSettings.load(all)
    #expect(azure.provider == .azure)
    #expect(azure.model == "voice-deployment")
    #expect(azure.transcriptionModel == "transcribe-deployment")
    #expect(azure.endpoint == "https://name.openai.azure.com")
    #expect(azure.apiKey == "a")

    // The chat model's Azure key is not taken in place of the voice one.
    var partial = all
    partial["UNTYPE_VIDEO_TALK_AZURE_API_KEY"] = nil
    partial["UNTYPE_VIDEO_TALK_AZURE_ENDPOINT"] = nil
    do {
        _ = try VideoConversationSettings.load(partial)
        Issue.record("the missing settings were not refused")
    } catch {
        #expect(error.localizedDescription.contains("UNTYPE_VIDEO_TALK_AZURE_ENDPOINT, UNTYPE_VIDEO_TALK_AZURE_API_KEY"))
    }
    #expect(throws: VideoDigestError.self) { try VideoConversationSettings.load(all.merging(["UNTYPE_VIDEO_TALK_AZURE_ENDPOINT": "name.openai.azure.com"]) { $1 }) }
}

@Test func aRefusedConnectionSaysWhy() {
    func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
    #expect(LiveVoiceSession.refused(response(401), provider: .azure) == "Azure OpenAI Realtime refused the key (HTTP 401).")
    #expect(LiveVoiceSession.refused(response(404), provider: .azure)?.contains("no realtime deployment of that name") == true)
    #expect(LiveVoiceSession.refused(response(101), provider: .azure) == nil)
    #expect(LiveVoiceSession.refused(nil, provider: .openai) == nil)
}

@Test func aWrongAzureAddressEndsTheSessionWithTheReason() async throws {
    let session = LiveVoiceSession(.init(provider: .azure, model: "voice", apiKey: "k", transcriptionModel: "t", endpoint: "not an address", instruction: "", tools: []))
    var events: [LiveVoiceEvent] = []
    for await event in session.events() { events.append(event) }
    #expect(events.count == 1)
    guard case .closed(let reason) = events.first else {
        Issue.record("no closed event")
        return
    }
    #expect(reason.contains("Azure endpoint"))
}

@Test func deletingAConversationRemovesItsFileAndTheAgentsCopies() throws {
    let library = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: library) }
    let agent = VideoAgent.conversations(in: library)
    let video = try VideoDigestFolder(url: library.appendingPathComponent("A video recording-2026-12-01-08-00", isDirectory: true))
    let other = try VideoDigestFolder(url: library.appendingPathComponent("Another video recording-2026-12-01-09-00", isDirectory: true))
    var record = earlierRecord
    record.videos = ["A video recording-2026-12-01-08-00", "A video that is gone recording-2026-11-01-08-00"]
    let data = try VideoDigestInbox.encoder.encode(record)
    for folder in [agent, video.conversations, other.conversations] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("20261201-080000.json"))
    }
    // A document written from it, and another conversation: both stay.
    try Data("<html>".utf8).write(to: agent.appendingPathComponent("20261201-080000-document-1.html"))
    try data.write(to: agent.appendingPathComponent("20261130-080000.json"))

    // From a video's own list: that file only.
    let copy = try #require(VideoConversationRecord.all(in: other.conversations).first)
    #expect(try VideoConversationRecord.delete(copy) == 1)
    #expect(VideoConversationRecord.all(in: other.conversations).isEmpty)
    #expect(VideoConversationRecord.all(in: agent).count == 2)

    // From the agent's list: the file and the copies with the videos it opened.
    let saved = try #require(VideoConversationRecord.all(in: agent).first { $0.file.lastPathComponent == "20261201-080000.json" })
    #expect(try VideoConversationRecord.delete(saved, copiesIn: library) == 2)
    #expect(VideoConversationRecord.all(in: agent).map(\.file.lastPathComponent) == ["20261130-080000.json"])
    #expect(VideoConversationRecord.all(in: video.conversations).isEmpty)
    #expect(VideoConversationRecord.documents(in: agent).count == 1)
    // Gone already: said, not hidden.
    #expect(throws: (any Error).self) { try VideoConversationRecord.delete(saved, copiesIn: library) }
}

@Test func deletingADocumentRemovesItsPageItsWordFileAndTheAgentsCopies() throws {
    let library = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: library) }
    let agent = VideoAgent.conversations(in: library)
    let video = try VideoDigestFolder(url: library.appendingPathComponent("A video recording-2026-12-01-08-00", isDirectory: true))
    for folder in [agent, video.conversations] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["20261201-080000-document-1.html", "20261201-080000-document-1.docx", "20261201-080000-document-2.html", "20261201-080000.json"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
    }
    // From a video's own list: its page and Word file only.
    #expect(try VideoConversationRecord.deleteDocument(video.conversations.appendingPathComponent("20261201-080000-document-2.html")) == 1)
    #expect(VideoConversationRecord.documents(in: agent).count == 2)
    // From the agent's list: the copies with the videos too; the conversation stays.
    #expect(try VideoConversationRecord.deleteDocument(agent.appendingPathComponent("20261201-080000-document-1.html"), copiesIn: library) == 4)
    #expect(VideoConversationRecord.documents(in: agent).map(\.lastPathComponent) == ["20261201-080000-document-2.html"])
    #expect(VideoConversationRecord.documents(in: video.conversations).isEmpty)
    #expect(FileManager.default.fileExists(atPath: agent.appendingPathComponent("20261201-080000.json").path))
}

// A written conversation (FR-101).
@MainActor @Test func aWrittenConversationTellsTheModelSoAndKeepsWhatWasSaid() throws {
    let kept = try temporaryFolder()
    let search = WebSearchTool(apiKey: "s", settings: try WebSearchSettings(results: 3, contents: 1, characters: 1_000))
    let spoken = VideoConversation(title: "A video", instruction: "BASE", toolbox: search, search: search, keptIn: kept, settings: try settings(), audio: LiveVoiceFileAudio())
    #expect(!spoken.typed)
    #expect(spoken.instruction == "BASE")

    let earlierFile = kept.appendingPathComponent("2026-01-02-03-04-05.json")
    let written = VideoConversation(title: "A video", instruction: "BASE", toolbox: search, search: search, keptIn: kept, settings: try settings(), audio: LiveVoiceNoAudio(), continuing: .init(file: earlierFile, record: earlierRecord), typed: true)
    #expect(written.typed)
    // The note on writing comes after the base and before what was said earlier.
    let note = try #require(written.instruction.range(of: "THIS CONVERSATION IS WRITTEN"))
    let earlier = try #require(written.instruction.range(of: "EARLIER IN THIS CONVERSATION"))
    #expect(written.instruction.hasPrefix("BASE\n"))
    #expect(note.lowerBound < earlier.lowerBound)
    #expect(written.instruction.contains("User: What is the release about?"))
    // Nothing is sent before a conversation is started.
    written.send("hello")
    #expect(written.turns.count == earlierRecord.turns.count)
}
