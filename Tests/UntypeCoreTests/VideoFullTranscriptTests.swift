import Foundation
import Testing
@testable import UntypeCore

// FR-88, plan-081: the full transcript keeps every transcribed word.

private func segment(_ second: Int, _ text: String, speaker: String? = nil) -> MeetingSegment {
    MeetingSegment(startMs: second * 1000, endMs: second * 1000 + 4000, side: .call, speaker: speaker, language: "en", text: text)
}

private let segments = [
    segment(0, "so today we talk about"),
    segment(5, "the new release um the new release"),
    segment(40, "it has three parts"),
    segment(75, "first the editor"),
    segment(80, "then the εεε σύνοψη", speaker: "2"),
]

private var part: [VideoTranscriptLine] { VideoTranscriptEditing.lines(segments) }

@Test func transcriptLinesAreCutAtThirtySecondsAndAtSpeakers() {
    let lines = part
    #expect(lines.map(\.text) == ["so today we talk about the new release um the new release", "it has three parts", "first the editor", "then the εεε σύνοψη"])
    #expect(lines.map(\.id) == [0, 1, 2, 3])
    #expect(lines.map(\.start) == [0, 40, 75, 80])
    #expect(lines[3].speaker == "2")
}

@Test func wordsIgnoreCaseAccentsAndPunctuation() {
    #expect(VideoTranscriptEditing.words("Ήταν, λοιπόν… «ναι»!") == VideoTranscriptEditing.words("ήταν λοιπόν ναι"))
    #expect(VideoTranscriptEditing.words("ήταν") != VideoTranscriptEditing.words("ηταν"))
    #expect(VideoTranscriptEditing.words("C++ costs $20, 50%") != VideoTranscriptEditing.words("C costs 20, 50"))
    #expect(VideoTranscriptEditing.words(">> Yes.") != VideoTranscriptEditing.words("Yes."))
    #expect(VideoTranscriptEditing.words("Twenty-five") == ["twenty", "five"])
    #expect(VideoTranscriptEditing.words("25") != VideoTranscriptEditing.words("twenty five"))
}

@Test func aFaithfulAnswerIsKeptWithItsParagraphsAndSections() {
    let answer = """
    Here it is: {"lines":[{"id":0,"text":"So today we talk about the new release — um, the new release."},{"id":1,"text":"It has three parts:"},{"id":2,"text":"first, the editor;"},{"id":3,"text":"then the... εεε, σύνοψη."}],
     "paragraphs":[0,2],"sections":[{"line":0,"title":"The release","note":"What is new."},{"line":2,"title":"The editor","note":""}]}
    """
    let checked = VideoTranscriptEditing.checked(answer, part: part)
    #expect(checked.lines.allSatisfy { $0.edited })
    #expect(checked.paragraphs == [0, 2])
    #expect(checked.sections.map(\.title) == ["The release", "The editor"])
    #expect(checked.sections[1].note == nil)
}

@Test func changedDroppedRepeatedAndReorderedLinesStayAsTranscribed() {
    // Line 0 drops the repeated words, line 1 turns a number into a digit,
    // line 2 is missing, line 3 comes twice.
    let answer = """
    {"lines":[{"id":0,"text":"So today we talk about the new release."},{"id":1,"text":"It has 3 parts."},{"id":3,"text":"Then the σύνοψη."},{"id":3,"text":"Then the εεε σύνοψη."},{"id":99,"text":"invented"}],"paragraphs":[],"sections":[]}
    """
    let checked = VideoTranscriptEditing.checked(answer, part: part)
    #expect(checked.lines.map(\.edited) == [false, false, false, false])
    #expect(checked.lines.map(\.text) == part.map(\.text))
    #expect(checked.paragraphs == [0])

    let reordered = #"{"lines":[{"id":1,"text":"It has three parts."},{"id":0,"text":"So today we talk about the new release um the new release."}]}"#
    // Line 0 comes after line 1: refused; line 1 is in place and keeps its words.
    #expect(VideoTranscriptEditing.checked(reordered, part: part).lines.map(\.edited) == [false, true, false, false])
}

@Test func anUnreadableOrCutAnswerKeepsThePartAsTranscribed() {
    for answer in [nil, "", "Sorry, I cannot help.", #"{"lines":[{"id":0,"text":"So today we"#] as [String?] {
        let checked = VideoTranscriptEditing.checked(answer, part: part)
        #expect(checked.lines.map(\.text) == part.map(\.text))
        #expect(checked.lines.allSatisfy { !$0.edited })
        #expect(checked.sections.isEmpty)
    }
}

@Test func theAssembledTranscriptHoldsEveryWordInSections() throws {
    let lines = part
    let first = VideoTranscriptEditing.checked(#"{"lines":[{"id":0,"text":"So today we talk about the new release, um, the new release."},{"id":1,"text":"It has three parts."}],"paragraphs":[0],"sections":[]}"#, part: Array(lines[0...1]))
    let second = VideoTranscriptEditing.checked(#"{"lines":[{"id":2,"text":"First, the editor."},{"id":3,"text":"Then the εεε σύνοψη."}],"paragraphs":[2],"sections":[{"line":2,"title":"The editor","note":"How it works."}]}"#, part: Array(lines[2...3]))
    let full = try VideoTranscriptEditing.assemble([first, second], lines: lines, language: "English")
    // Lines before the first titled section are in an untitled one; a new speaker starts a paragraph.
    #expect(full.sections.map(\.title) == ["", "The editor"])
    #expect(full.sections[0].paragraphs.map(\.text) == ["So today we talk about the new release, um, the new release. It has three parts."])
    #expect(full.sections[1].paragraphs.map(\.speaker) == [nil, "2"])
    #expect(full.editedLines == 4)
    #expect(full.sections.flatMap(\.paragraphs).flatMap { VideoTranscriptEditing.words($0.text) } == lines.flatMap { VideoTranscriptEditing.words($0.text) })

    let document = VideoTranscriptDocument(video: VideoInfo(id: "abcdefghijk", url: "https://www.youtube.com/watch?v=abcdefghijk", title: "A <made-up> talk", channel: "Example", durationSeconds: 120, description: "", chapters: [], thumbnailURL: ""), transcript: full, source: .automaticCaptions, thumbnail: nil)
    let html = document.html()
    #expect(html.contains("A &lt;made-up&gt; talk"))
    #expect(html.contains("Opening"))
    #expect(html.contains("How it works."))
    #expect(html.contains("Speaker 2"))
    #expect(try document.docx().count > 1_000)
}

@Test func assemblingRefusesATranscriptThatLostWords() {
    let lines = part
    // A part that claims to cover the transcript but lost a line's words.
    let broken = VideoTranscriptPart(lines: [.init(id: 0, text: "So today.", edited: true)] + lines.dropFirst().map { .init(id: $0.id, text: $0.text, edited: false) }, paragraphs: [0], sections: [])
    #expect(throws: VideoDigestError.self) {
        try VideoTranscriptEditing.assemble([broken], lines: lines, language: "English")
    }
}

@Test func partsStayUnderTheirSize() {
    let lines = (0..<40).map { VideoTranscriptLine(id: $0, start: $0 * 30, speaker: nil, text: String(repeating: "word ", count: 100)) }
    let parts = VideoTranscriptEditing.parts(lines, maxCharacters: 2_000)
    #expect(parts.flatMap { $0 }.map(\.id) == Array(0..<40))
    #expect(parts.allSatisfy { $0.reduce(0) { $0 + $1.text.count + 24 } <= 2_000 })
}

@Test func requestsWrittenBeforeTheFullTranscriptAskForTheDigest() throws {
    let job = #"{"request":{"url":"https://www.youtube.com/watch?v=abcdefghijk","docx":false},"stage":"done","device":"mac","started":"2026-11-27T10:00:00Z","updated":"2026-11-27T10:05:00Z"}"#
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    #expect(try decoder.decode(VideoDigestJob.self, from: Data(job.utf8)).request.output == .digest)
    let inbox = #"{"id":"x","url":"https://youtu.be/abcdefghijk","docx":true,"requestedAt":"2026-11-27T10:00:00Z","from":"iphone"}"#
    let request = try decoder.decode(VideoDigestInboxRequest.self, from: Data(inbox.utf8))
    #expect(request.output == .digest)
    #expect(request.request.docx)

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let new = VideoDigestInboxRequest(url: "https://youtu.be/abcdefghijk", language: "Greek", docx: false, output: .transcript, from: "iphone")
    #expect(try decoder.decode(VideoDigestInboxRequest.self, from: encoder.encode(new)).output == .transcript)
    #expect(VideoDigestOutput.digest.adding(.transcript) == .both)
    #expect(VideoDigestOutput.transcript.adding(.transcript) == .transcript)
}

@Test func captionSpeakerMarksBecomeTurnsWithoutLosingWords() {
    let text = ">> Τι δεν είπες; >> Ή αν υπάρχει. Λέω: «Εντάξει»."
    let turns = VideoTranscriptDocument.turns(text)
    #expect(turns == ["Τι δεν είπες;", "Ή αν υπάρχει. Λέω: «Εντάξει»."])
    // The marks become line starts; every word stays.
    #expect(turns.flatMap(VideoTranscriptEditing.words) == VideoTranscriptEditing.words(text).filter { $0 != ">>" })
    #expect(VideoTranscriptDocument.turns("No marks here.") == ["No marks here."])
}

@Test func aVideoFolderSizeCountsEveryFileInIt() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("untype-size-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("screenshots"), withIntermediateDirectories: true)
    try Data(count: 10_000).write(to: folder.appendingPathComponent("a.m4a"))
    try Data(count: 5_000).write(to: folder.appendingPathComponent("screenshots/01.jpg"))
    #expect(VideoDigestEntry.size(of: folder) >= 15_000)
}
