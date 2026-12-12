import Foundation
import Testing
@testable import UntypeCore

// The agent's tools for its saved conversations (FR-113).

private func object(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

private final class Switch: ConversationSwitch, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String?] = []
    var asked: [String?] { lock.withLock { kept } }

    func switchTo(_ saved: VideoConversationRecord.Saved?) async {
        lock.withLock { kept.append(saved?.file.lastPathComponent) }
    }
}

private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("untype-history-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func keep(_ name: String, title: String?, at seconds: TimeInterval, _ said: [(VideoConversationTurn.Role, String)]) throws {
        let turns = said.enumerated().map { VideoConversationTurn(id: $0.offset, role: $0.element.0, text: $0.element.1, at: Date(timeIntervalSince1970: seconds + Double($0.offset))) }
        let record = VideoConversationRecord(provider: .gemini, model: "m", started: Date(timeIntervalSince1970: seconds), turns: turns, title: title)
        try VideoDigestInbox.encoder.encode(record).write(to: folder.appendingPathComponent(name))
    }
    try keep("old.json", title: "Το ταξίδι στη Θεσσαλονίκη", at: 1_000, [(.user, "Πότε φεύγει το τρένο;"), (.tool, "web_search {}\n3 results"), (.model, "Στις οκτώ το πρωί.")])
    try keep("mid.json", title: nil, at: 2_000, [(.user, "What is new on the channels?"), (.model, "Three new videos.")])
    try keep("now.json", title: "Today", at: 3_000, [(.user, "Hello")])
    return folder
}

@Test func theAgentListsReadsAndFindsItsEarlierConversations() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let tools = ConversationTools(folder: folder, library: nil, switcher: nil)
    tools.currentFile = folder.appendingPathComponent("now.json")
    // Without a way to switch, the model is not offered it.
    #expect(tools.tools.map(\.name) == ["list_conversations", "read_conversation", "delete_conversation"])
    #expect(!tools.instruction.contains("new_conversation"))

    let all = object(await tools.run(name: "list_conversations", arguments: "{}"))["conversations"] as? [[String: Any]] ?? []
    #expect(all.map { $0["number"] as? Int } == [1, 2, 3])
    #expect(all[0]["title"] as? String == "Today" && all[0]["this_one"] as? Bool == true)
    #expect(all[1]["title"] == nil && (all[1]["begins"] as? String)?.hasPrefix("User: What is new") == true)
    #expect(all[2]["turns"] as? Int == 2)

    // Found by what was said, whatever the accents and the case; the numbers stay.
    let found = object(await tools.run(name: "list_conversations", arguments: #"{"about":"ΤΡΕΝΟ θεσσαλονικη"}"#))["conversations"] as? [[String: Any]] ?? []
    #expect(found.map { $0["number"] as? Int } == [3])
    #expect(object(await tools.run(name: "list_conversations", arguments: #"{"about":"nothing-like-this"}"#))["note"] != nil)

    let read = object(await tools.run(name: "read_conversation", arguments: #"{"conversation":3}"#))
    #expect(read["said"] as? String == "User: Πότε φεύγει το τρένο;\nYou: Στις οκτώ το πρωί.")
    #expect(read["conversation"] as? String == "Το ταξίδι στη Θεσσαλονίκη")
    #expect(object(await tools.run(name: "read_conversation", arguments: #"{"conversation":8}"#))["error"] != nil)
    #expect(object(await tools.run(name: "new_conversation", arguments: "{}"))["error"] != nil)
}

@Test func theAgentDeletesAndSwitchesButNeverTheConversationGoingOn() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let switcher = Switch()
    let tools = ConversationTools(folder: folder, library: nil, switcher: switcher)
    tools.currentFile = folder.appendingPathComponent("now.json")
    #expect(tools.tools.count == 5 && tools.instruction.contains("continue_conversation"))
    // Nothing is deleted by a number no list gave.
    #expect(object(await tools.run(name: "delete_conversation", arguments: #"{"conversation":2}"#))["error"] != nil)
    _ = await tools.run(name: "list_conversations", arguments: "{}")

    #expect(object(await tools.run(name: "delete_conversation", arguments: #"{"conversation":1}"#))["error"] != nil)
    #expect(object(await tools.run(name: "continue_conversation", arguments: #"{"conversation":1}"#))["error"] != nil)
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("now.json").path) && switcher.asked.isEmpty)

    let deleted = object(await tools.run(name: "delete_conversation", arguments: #"{"conversation":2}"#))
    #expect((deleted["done"] as? String)?.hasPrefix("Deleted") == true)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("mid.json").path))
    #expect(object(await tools.run(name: "read_conversation", arguments: #"{"conversation":2}"#))["error"] as? String == "This conversation is no longer kept.")

    #expect(object(await tools.run(name: "continue_conversation", arguments: #"{"conversation":3}"#))["done"] != nil)
    #expect(object(await tools.run(name: "new_conversation", arguments: "{}"))["done"] != nil)
    #expect(switcher.asked == ["old.json", nil])
    // What the saved conversation keeps of these answers has no title or text of another conversation.
    let listed = await tools.run(name: "list_conversations", arguments: "{}")
    #expect(await MainActor.run { VideoConversation.summary(of: listed) } == "2 conversations")
}
