import Foundation
import Testing
@testable import UntypeCore

// Titles and the order of saved conversations (FR-112).

private func turn(_ id: Int, _ role: VideoConversationTurn.Role, _ text: String, at seconds: TimeInterval) -> VideoConversationTurn {
    VideoConversationTurn(id: id, role: role, text: text, at: Date(timeIntervalSince1970: seconds))
}

@Test func savedConversationsAreListedByTheirLastTurnAndKeepATitle() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("untype-titles-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    // Started first, but continued after the other one ended.
    let old = VideoConversationRecord(provider: .gemini, model: "m", started: Date(timeIntervalSince1970: 1_000), turns: [turn(0, .user, "Hello", at: 1_010), turn(1, .model, "Hi", at: 9_000)])
    let new = VideoConversationRecord(provider: .gemini, model: "m", started: Date(timeIntervalSince1970: 5_000), turns: [turn(0, .user, "Later", at: 5_010)])
    try VideoDigestInbox.encoder.encode(old).write(to: folder.appendingPathComponent("a.json"))
    try VideoDigestInbox.encoder.encode(new).write(to: folder.appendingPathComponent("b.json"))
    // A file of before the titles: it has no such key and still reads.
    #expect(!String(decoding: try Data(contentsOf: folder.appendingPathComponent("a.json")), as: UTF8.self).contains("title"))

    var listed = VideoConversationRecord.all(in: folder)
    #expect(listed.map(\.file.lastPathComponent) == ["a.json", "b.json"])
    #expect(listed[0].record.title == nil)

    _ = try VideoConversationRecord.setTitle("Plans for the week", of: listed[1])
    listed = VideoConversationRecord.all(in: folder)
    #expect(listed[1].record.title == "Plans for the week")
    #expect(listed[1].record.turns == new.turns)
}

@Test func aTitleIsAskedFromWhatWasSaidAndCleaned() {
    let turns = [turn(0, .user, "What is new on the channels?", at: 1), turn(1, .tool, "new_videos {}\n3 videos", at: 2), turn(2, .model, "Three new videos.", at: 3)]
    let request = VideoConversationTitler.request(turns)
    #expect(request == "USER: What is new on the channels?\nASSISTANT: Three new videos.")
    #expect(VideoConversationTitler.canTitle(turns))
    #expect(!VideoConversationTitler.canTitle([turn(0, .tool, "x", at: 1), turn(1, .user, "  ", at: 2)]))

    let long = [turn(0, .user, String(repeating: "a", count: 20_000), at: 1), turn(1, .model, "the end", at: 2)]
    let cut = VideoConversationTitler.request(long)
    #expect(cut.count < VideoConversationTitler.characters + 20)
    #expect(cut.hasPrefix("USER: aaa") && cut.hasSuffix("ASSISTANT: the end") && cut.contains("[…]"))

    #expect(VideoConversationTitler.cleaned("\n “Τα νέα βίντεο της εβδομάδας.” \nMore") == "Τα νέα βίντεο της εβδομάδας")
    #expect(VideoConversationTitler.cleaned("**Title**") == "Title")
    #expect(VideoConversationTitler.cleaned("  \n ") == nil)
    #expect(VideoConversationTitler.cleaned(String(repeating: "x", count: 200))?.count == VideoConversationTitler.titleCharacters)
}
