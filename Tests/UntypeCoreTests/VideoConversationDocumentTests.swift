import Foundation
import Testing
@testable import UntypeCore

// FR-92, plan-084: a document written from a spoken conversation. Every
// name, video and address here is made up.

private let video = VideoInfo(id: "aaaaaaaaaa1", url: "https://www.youtube.com/watch?v=aaaaaaaaaa1", title: "A <made-up> talk", channel: "Alpha Talks", durationSeconds: 600, description: "", chapters: [], thumbnailURL: "")

private func material(transcript: String? = "[0:00] first words\n[1:05] later words") -> VideoConversationMaterial {
    VideoConversationMaterial(
        videos: [.init(info: video, transcript: transcript)],
        turns: [
            VideoConversationTurn(id: 0, role: .user, text: "What does it say about pricing?", at: Date(timeIntervalSince1970: 0)),
            VideoConversationTurn(id: 1, role: .tool, text: "web_search {\"query\":\"pricing\"}\n1. Prices — https://example.com/prices", at: Date(timeIntervalSince1970: 1)),
            VideoConversationTurn(id: 2, role: .model, text: "It costs ten a month.", at: Date(timeIntervalSince1970: 2)),
            VideoConversationTurn(id: 3, role: .model, text: "", at: Date(timeIntervalSince1970: 3))
        ],
        sources: [.init(url: "https://example.com/prices", title: "Prices", content: "Ten a month.")],
        started: Date(timeIntervalSince1970: 1_795_000_000)
    )
}

@Test func theWriterIsGivenTheConversationTheTranscriptAndThePagesRead() {
    let request = VideoConversationDocumentWriter.request(material(), focus: "only the pricing", title: "Pricing notes")
    #expect(request.hasPrefix("FOCUS: only the pricing\n\nTITLE ASKED FOR: Pricing notes"))
    #expect(request.contains("USER: What does it say about pricing?"))
    #expect(request.contains("TOOL: web_search"))
    #expect(request.contains("ASSISTANT: It costs ten a month."))
    #expect(!request.contains("ASSISTANT: \n"))
    #expect(request.contains("VIDEO 1: A <made-up> talk — Alpha Talks, 10:00\nTRANSCRIPT ([time] words):\n[0:00] first words"))
    #expect(request.contains("WEB PAGE https://example.com/prices\nTITLE: Prices\nTen a month."))
    // A transcript too long to give is said to be missing; nothing asked for: everything.
    let without = VideoConversationDocumentWriter.request(material(transcript: nil), focus: "", title: nil)
    #expect(without.hasPrefix("FOCUS: everything of substance that was discussed"))
    #expect(without.contains("Its transcript is too long to be given here"))
    #expect(VideoConversationDocumentWriter.prompt(language: "Greek").contains("Write in Greek"))
}

@Test func timesAndSourcesTheModelGivesAreCheckedAgainstTheMaterial() throws {
    let answer = """
    Here: {"title":" Pricing ","summary":"It costs ten a month.","sections":[
      {"title":"Price","points":[
        {"text":"Ten a month, said in the video.","video":1,"time":65,"source":"https://example.com/prices"},
        {"text":"A time after the video's end.","video":1,"time":6000},
        {"text":"A video that was not given.","video":2,"time":10},
        {"text":"From the page.","source":"https://example.com/prices"},
        {"text":"From a page nobody read.","source":"https://example.org/invented"},
        {"text":"   "}]},
      {"title":"Empty","points":[{"text":""}]}],
     "open_questions":["Is there a yearly price?",""]}
    """
    let document = try VideoConversationDocumentWriter.checked(VideoConversationDocumentWriter.parse(answer), against: material())
    #expect(document.title == "Pricing")
    #expect(document.sections.map(\.title) == ["Price"])
    let points = document.sections[0].points
    #expect(points.map(\.text) == ["Ten a month, said in the video.", "A time after the video's end.", "A video that was not given.", "From the page.", "From a page nobody read."])
    // A point on the video keeps its time and loses the page; a wrong time or page is taken off, the point stays.
    #expect(points.map(\.time) == [65, nil, nil, nil, nil])
    #expect(points.map(\.video) == [1, nil, nil, nil, nil])
    #expect(points.map(\.source) == [nil, nil, nil, "https://example.com/prices", nil])
    #expect(document.openQuestions == ["Is there a yearly price?"])

    // Without the transcript no time can be checked: none is kept.
    let unchecked = try VideoConversationDocumentWriter.checked(VideoConversationDocumentWriter.parse(answer), against: material(transcript: nil))
    #expect(unchecked.sections[0].points.allSatisfy { $0.time == nil })

    #expect(throws: VideoDigestError.self) { try VideoConversationDocumentWriter.parse("I cannot write that.") }
    #expect(throws: VideoDigestError.self) { try VideoConversationDocumentWriter.checked(VideoConversationDocumentWriter.parse(#"{"title":"t","sections":[]}"#), against: material()) }
    // No title given: the video's.
    #expect(try VideoConversationDocumentWriter.checked(VideoConversationDocumentWriter.parse(#"{"sections":[{"title":"s","points":[{"text":"p"}]}]}"#), against: material()).title == "A <made-up> talk")
}

@Test func theDocumentIsAPageAndAWordFileWithItsLinks() throws {
    let document = VideoConversationDocument(
        title: "Pricing & more",
        summary: "It costs ten a month.",
        sections: [.init(title: "Price", points: [.init(text: "Ten a month.", video: 1, time: 65, source: nil), .init(text: "The page agrees.", video: nil, time: nil, source: "https://example.com/prices")])],
        openQuestions: ["Is there a yearly price?"]
    )
    let page = VideoConversationDocumentPage(document: document, material: material(), voiceModel: "A voice model", textModel: "a text model")
    let html = page.html()
    #expect(html.contains("<h1>Pricing &amp; more</h1>"))
    #expect(html.contains(#"href="https://www.youtube.com/watch?v=aaaaaaaaaa1&amp;t=65s" target="_blank" rel="noopener">1:05</a>"#))
    #expect(html.contains(#"<a class="src" href="https://example.com/prices" target="_blank" rel="noopener">Prices</a>"#))
    #expect(html.contains("<h2>Open questions</h2>"))
    #expect(html.contains("A &lt;made-up&gt; talk"))
    #expect(html.contains("Written by a text model from a spoken conversation with A voice model"))
    #expect(html.contains("the 1 web page read in it."))
    #expect(try page.docx().count > 1_500)
    let noTranscript = VideoConversationDocumentPage(document: document, material: material(transcript: nil), voiceModel: "v", textModel: "t")
    #expect(noTranscript.basisNote.contains("too long to give to the writer"))
}

@Test func theVoiceModelIsToldOfTheToolOnlyWhenDocumentsCanBeWritten() {
    let with = VideoConversationContext.instruction(title: "t", transcript: "x", tools: WebSearchTool.tools + [VideoConversationDocuments.tool])
    #expect(with.contains("write_document"))
    #expect(!VideoConversationContext.instruction(title: "t", transcript: "x", tools: WebSearchTool.tools).contains("write_document"))
    #expect(VideoConversationDocuments.tool.required == ["focus", "language"])
}

@MainActor @Test func aWrittenDocumentIsShownByItsTitleAndSections() {
    #expect(VideoConversation.summary(of: #"{"done":"The document was written and saved.","title":"Pricing","sections":["Price","Open points"],"word_file":true}"#) == "“Pricing”: Price · Open points")
}
