import Foundation
import Testing
@testable import UntypeCore

// The work mail and calendar tools (FR-111), against a made-up mailbox.

private func object(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

private func printed(_ value: Any) -> WorkMailOutput {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    return WorkMailOutput(exitCode: 0, stdout: String(decoding: data, as: UTF8.self), stderr: "")
}

private func failed(_ message: String, kind: String = "failed") -> WorkMailOutput {
    let data = try! JSONSerialization.data(withJSONObject: ["error": ["message": message, "kind": kind]])
    return WorkMailOutput(exitCode: 1, stdout: "", stderr: String(decoding: data, as: UTF8.self))
}

/// A mailbox that answers each command with what a test gives, and keeps what was run.
private final class Mailbox: WorkMailHost, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [[String]] = []
    private let answer: @Sendable ([String]) -> WorkMailOutput

    init(_ answer: @escaping @Sendable ([String]) -> WorkMailOutput) {
        self.answer = answer
    }

    var ran: [[String]] { lock.withLock { kept } }

    func run(_ words: [String]) async -> WorkMailOutput {
        lock.withLock { kept.append(words) }
        return answer(words)
    }
}

private func email(_ id: String, subject: String, read: Bool = true) -> [String: Any] {
    [
        "id": id, "subject": subject, "isRead": read, "received": "2026-12-10T08:30:00Z",
        "from": ["name": "Anna Example", "address": "anna@example.com"], "preview": "Hello, about the plan"
    ]
}

private func athens() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Athens")!
    return calendar
}

@Test func mailListsAreNumberedAndANumberStaysWithItsEmail() async {
    let box = Mailbox { words in
        words.contains("search")
            ? printed(["messages": [email("id-b", subject: "Budget"), email("id-c", subject: "Other")], "more": true])
            : printed(["messages": [email("id-a", subject: "Plan", read: false), email("id-b", subject: "Budget")], "folder": ["name": "Inbox"]])
    }
    let tools = WorkMailTools(host: box, calendar: athens())
    let list = object(await tools.run(name: "mail_list", arguments: #"{"folder":"inbox","unread":"yes","count":5}"#))
    #expect(box.ran[0] == ["messages", "list", "--folder", "inbox", "--top", "5", "--unread"])
    let emails = list["emails"] as? [[String: Any]] ?? []
    #expect(emails.map { $0["number"] as? Int } == [1, 2])
    #expect(emails[0]["from"] as? String == "Anna Example")
    #expect(emails[0]["unread"] as? Bool == true && emails[1]["unread"] == nil)
    // 08:30 UTC is 10:30 in Athens in winter.
    #expect(emails[0]["received"] as? String == "Thursday 2026-12-10 10:30")
    #expect(emails[0]["id"] == nil)
    #expect(list["folder"] as? String == "Inbox")

    let found = object(await tools.run(name: "mail_search", arguments: #"{"query":"--from anna"}"#))
    // The query goes after "--": it is never read as an option.
    #expect(box.ran[1] == ["messages", "search", "--top", "10", "--", "--from anna"])
    #expect((found["emails"] as? [[String: Any]])?.map { $0["number"] as? Int } == [2, 3])
    #expect(found["note"] != nil)

    _ = await tools.run(name: "mail_read", arguments: #"{"message":3}"#)
    #expect(box.ran[2] == ["messages", "get", "id-c", "--format", "text"])
    let unknown = object(await tools.run(name: "mail_read", arguments: #"{"message":9}"#))
    #expect(unknown["error"] != nil && box.ran.count == 3)
    #expect(object(await tools.run(name: "mail_list", arguments: #"{"folder":"inbox","count":500}"#))["error"] != nil)
}

@Test func aLongEmailComesInParts() async {
    let text = String(repeating: "a", count: WorkMailTools.bodyLimit) + "\r\n\r\n\r\n\r\n" + String(repeating: "b", count: 100)
    let box = Mailbox { words in
        if words.contains("list") {
            return printed(["messages": [email("id-a", subject: "Plan")]])
        }
        var whole = email("id-a", subject: "Plan")
        whole["body"] = text
        whole["to"] = [["name": "Nikos Example", "address": "nikos@example.com"]]
        whole["attachments"] = [["name": "plan.pdf", "size": 10]]
        return printed(whole)
    }
    let tools = WorkMailTools(host: box)
    _ = await tools.run(name: "mail_list", arguments: #"{"folder":"inbox"}"#)
    let first = object(await tools.run(name: "mail_read", arguments: #"{"message":1}"#))
    #expect((first["text"] as? String)?.count == WorkMailTools.bodyLimit)
    #expect(first["part"] as? String == "1 of 2" && first["more"] != nil)
    #expect(first["from"] as? String == "Anna Example <anna@example.com>")
    #expect(first["to"] as? [String] == ["Nikos Example <nikos@example.com>"])
    #expect(first["attachments"] as? [String] == ["plan.pdf"])
    let second = object(await tools.run(name: "mail_read", arguments: #"{"message":1,"part":2}"#))
    // The run of empty lines became one.
    #expect(second["text"] as? String == "\n\n" + String(repeating: "b", count: 100) || (second["text"] as? String)?.hasSuffix(String(repeating: "b", count: 100)) == true)
    #expect(second["more"] == nil)
    #expect(object(await tools.run(name: "mail_read", arguments: #"{"message":1,"part":3}"#))["error"] != nil)
}

@Test func draftsAreMadeAndOnlyThoseOfTheConversationAreChanged() async {
    let box = Mailbox { words in
        switch Array(words.prefix(2)) {
        case ["messages", "list"]: return printed(["messages": [email("id-a", subject: "Plan")]])
        case ["drafts", "discard"]: return printed(["discarded": words[2]])
        case ["drafts", "new"] where !words.contains("--to"): return failed("No recipients", kind: "usage")
        default:
            return printed([
                "id": "draft-1", "subject": "RE: Plan", "isDraft": true, "to": [["name": "Anna Example", "address": "anna@example.com"]],
                "authored": "Thanks, agreed.", "hasQuotedOriginal": true, "warnings": []
            ])
        }
    }
    let tools = WorkMailTools(host: box)
    _ = await tools.run(name: "mail_list", arguments: #"{"folder":"inbox"}"#)

    let reply = object(await tools.run(name: "draft_email", arguments: #"{"kind":"reply_all","message":1,"text":"Thanks, agreed.","cc":"nikos@example.com"}"#))
    #expect(box.ran[1] == ["drafts", "reply-all", "id-a", "--body", "Thanks, agreed.", "--cc", "nikos@example.com"])
    #expect(reply["draft"] as? Int == 1)
    #expect(reply["to"] as? [String] == ["Anna Example <anna@example.com>"])
    #expect((reply["done"] as? String)?.contains("Nothing was sent") == true)
    #expect(reply["quotes_original"] as? Bool == true)

    // A new message needs its recipients and subject before anything is run.
    #expect(object(await tools.run(name: "draft_email", arguments: #"{"kind":"new","text":"Hello"}"#))["error"] != nil)
    #expect(object(await tools.run(name: "draft_email", arguments: #"{"kind":"forward","message":1,"text":"See below"}"#))["error"] != nil)
    #expect(object(await tools.run(name: "draft_email", arguments: #"{"kind":"send","text":"x"}"#))["error"] != nil)
    #expect(box.ran.count == 2)
    _ = await tools.run(name: "draft_email", arguments: #"{"kind":"new","text":"Hello","to":"Anna Example <anna@example.com>","subject":"Hi"}"#)
    #expect(box.ran[2] == ["drafts", "new", "--body", "Hello", "--to", "Anna Example <anna@example.com>", "--subject", "Hi"])

    _ = await tools.run(name: "draft_change", arguments: #"{"draft":1,"text":"Thanks.","add_cc":"maria@example.com"}"#)
    #expect(box.ran[3] == ["drafts", "update", "draft-1", "--body", "Thanks.", "--add-cc", "maria@example.com"])
    // An email's number is not a draft's: nothing outside the conversation's drafts is touched.
    #expect(object(await tools.run(name: "draft_change", arguments: #"{"draft":7,"text":"x"}"#))["error"] != nil)
    #expect(object(await tools.run(name: "draft_discard", arguments: #"{"draft":7}"#))["error"] != nil)
    #expect(object(await tools.run(name: "draft_change", arguments: #"{"draft":1}"#))["error"] != nil)
    #expect(box.ran.count == 4)
    _ = await tools.run(name: "draft_discard", arguments: #"{"draft":1}"#)
    #expect(box.ran[4] == ["drafts", "discard", "draft-1"])
}

@Test func theToolsRunOnlyReadingAndDraftCommands() async {
    let box = Mailbox { words in
        switch Array(words.prefix(2)) {
        case ["calendar", "list"]: return printed([["id": "ev-1", "subject": "Planning", "start": "2026-12-10T08:00:00Z", "end": "2026-12-10T09:00:00Z"]])
        case ["folders", "list"]: return printed([["id": "f-1", "name": "Projects", "path": "Inbox/Projects"]])
        default: return printed(["messages": [email("id-a", subject: "Plan")], "id": "draft-1"])
        }
    }
    let tools = WorkMailTools(host: box)
    // Every tool, and a draft of every kind, with everything a model could give.
    for kind in ["new", "reply", "reply_all", "forward"] {
        for tool in WorkMailTools.own {
            _ = await tools.run(name: tool.name, arguments: #"{"folder":"inbox","query":"x","message":1,"draft":1,"event":1,"kind":"\#(kind)","text":"x","to":"a@example.com","subject":"s","start":"2026-12-10","days":1,"name":"proj","messages":"1","folder":1,"title":"t","all_day":"yes"}"#)
        }
    }
    _ = await tools.run(name: "messages_delete", arguments: #"{"message":1}"#)
    let allowed: Set<[String]> = [
        ["messages", "list"], ["messages", "search"], ["messages", "get"], ["messages", "thread"],
        ["drafts", "new"], ["drafts", "reply"], ["drafts", "reply-all"], ["drafts", "forward"],
        ["drafts", "update"], ["drafts", "discard"], ["calendar", "list"], ["calendar", "get"],
        ["folders", "list"], ["messages", "move"], ["calendar", "create"]
    ]
    #expect(Set(box.ran.map { Array($0.prefix(2)) }) == allowed)
    for words in box.ran {
        #expect(allowed.contains(Array(words.prefix(2))))
    }
}

@Test func theWorkCalendarIsSaidInLocalTime() async {
    let box = Mailbox { words in
        if words[1] == "get" {
            return printed([
                "id": "ev-1", "subject": "Planning", "start": "2026-12-10T08:00:00Z", "end": "2026-12-10T09:00:00Z",
                "attendees": [["name": "Anna Example", "address": "anna@example.com", "response": "accepted", "type": "required"]],
                "description": "Agenda\n\n\n\nBudget"
            ])
        }
        return printed([
            ["id": "ev-1", "subject": "Planning", "start": "2026-12-10T08:00:00Z", "end": "2026-12-10T09:00:00Z", "location": "Room 2",
             "organizer": ["name": "Anna Example", "address": "anna@example.com"], "response": "accepted", "teams": true, "showAs": "busy"],
            ["id": "ev-2", "subject": "Holiday", "allDay": true, "start": "2026-12-11T00:00:00Z", "end": "2026-12-13T00:00:00Z", "isOrganizer": true],
            ["id": "ev-3", "subject": "Dropped", "cancelled": true, "start": "2026-12-10T10:00:00Z", "end": "2026-12-10T11:00:00Z"]
        ])
    }
    let tools = WorkMailTools(host: box, calendar: athens())
    let week = object(await tools.run(name: "work_calendar", arguments: #"{"start":"2026-12-10","days":3}"#))
    #expect(box.ran[0] == ["calendar", "list", "--from", "2026-12-10", "--to", "2026-12-12"])
    let events = week["events"] as? [[String: Any]] ?? []
    #expect(events.count == 2)
    #expect(events[0]["start"] as? String == "Thursday 2026-12-10 10:00" && events[0]["end"] as? String == "Thursday 2026-12-10 11:00")
    #expect(events[0]["organiser"] as? String == "Anna Example" && events[0]["your_answer"] as? String == "accepted")
    #expect(events[0]["teams_meeting"] as? Bool == true && events[0]["shows_as"] == nil)
    // An all-day item keeps its days in any time zone.
    #expect(events[1]["all_day"] as? String == "Friday 2026-12-11 to Saturday 2026-12-12")
    #expect(events[1]["organiser"] as? String == "the user")

    let one = object(await tools.run(name: "work_event", arguments: #"{"event":1}"#))
    #expect(box.ran[1] == ["calendar", "get", "ev-1"])
    #expect((one["attendees"] as? [[String: Any]])?.first?["answer"] as? String == "accepted")
    #expect(one["description"] as? String == "Agenda\n\nBudget")
    #expect(object(await tools.run(name: "work_calendar", arguments: #"{"start":"tomorrow","days":1}"#))["error"] != nil)
    #expect(object(await tools.run(name: "work_calendar", arguments: #"{"start":"2026-12-10","days":60}"#))["error"] != nil)
}

@Test func aFailureIsSaidInTheCommandsOwnWords() async {
    let box = Mailbox { _ in failed("M365Mail is not signed in. Open M365Mail and sign in.", kind: "notSignedIn") }
    let answer = object(await WorkMailTools(host: box).run(name: "mail_list", arguments: #"{"folder":"inbox"}"#))
    #expect(answer["error"] as? String == "M365Mail is not signed in. Open M365Mail and sign in.")
}

@Test func thePhoneNoLongerSaysTheWorkCalendarIsOutOfReach() {
    final class NoPhone: PhoneHost {
        func contacts() async throws -> [PhoneContact] { [] }
        func show(contact: PhoneContact) async throws -> PhoneScreenOutcome { .shown }
        func events(from: Date, to: Date) async throws -> [PhoneEvent] { [] }
        func show(event: PhoneEvent) async throws -> PhoneScreenOutcome { .shown }
        func open(_ url: URL, title: String) async throws -> PhoneScreenOutcome { .shown }
        func showFollowed() async throws -> PhoneScreenOutcome { .shown }
    }
    let phone = PhoneTools(host: NoPhone())
    #expect(phone.instruction.contains("you cannot read it"))
    #expect(phone.instruction(workCalendar: true).contains("work_calendar"))
    #expect(!phone.instruction(workCalendar: true).contains("you cannot read it"))
    // No tool of the work mail has the name of another tool of the agent.
    let others = Set(PhoneTools.own.map(\.name))
    #expect(WorkMailTools.own.allSatisfy { !others.contains($0.name) })
}

/// GPT-Live's voice model takes a limited instruction and the rest is cut
/// from the end: the agent's whole instruction, with the mail's, must fit.
@Test func theAgentsWholeInstructionFitsTheVoiceModel() {
    final class NoPhone: PhoneHost {
        func contacts() async throws -> [PhoneContact] { [] }
        func show(contact: PhoneContact) async throws -> PhoneScreenOutcome { .shown }
        func events(from: Date, to: Date) async throws -> [PhoneEvent] { [] }
        func show(event: PhoneEvent) async throws -> PhoneScreenOutcome { .shown }
        func open(_ url: URL, title: String) async throws -> PhoneScreenOutcome { .shown }
        func showFollowed() async throws -> PhoneScreenOutcome { .shown }
    }
    let whole = [VideoAgentTools.instruction, SiteTools.instruction, VideoConversationDocuments.instruction, PhoneTools(host: NoPhone()).instruction(workCalendar: true), WorkMailTools.instruction].joined(separator: "\n")
    #expect(whole.utf8.count < LiveVoiceWire.liveInstructionBytes)
}

@Test func emailsAreMovedAndDeletedOnlyToAFolderAndKeepTheirNumbers() async {
    let box = Mailbox { words in
        switch Array(words.prefix(2)) {
        case ["messages", "list"]: return printed(["messages": [email("id-a", subject: "Plan"), email("id-b", subject: "Budget"), email("id-c", subject: "Other")]])
        case ["folders", "list"]: return printed([["id": "f-1", "name": "Projects", "path": "Inbox/Projects"], ["id": "f-2", "name": "Old projects", "path": "Archive/Old projects"]])
        case ["messages", "move"]:
            let ids = words.dropFirst(2).prefix { $0 != "--to" }
            let deleted = words.last == "deleted"
            return printed(["succeeded": Array(ids), "failed": [], "newIds": Dictionary(uniqueKeysWithValues: ids.map { ($0, $0 + "-moved") }), "folder": ["name": deleted ? "Deleted Items" : "Projects"]])
        default: return printed(["id": "x"])
        }
    }
    let tools = WorkMailTools(host: box)
    _ = await tools.run(name: "mail_list", arguments: #"{"folder":"inbox"}"#)
    // No folder is known before mail_folders gave it.
    #expect(object(await tools.run(name: "mail_move", arguments: #"{"messages":"1","folder":1}"#))["error"] != nil)
    let folders = object(await tools.run(name: "mail_folders", arguments: #"{"name":"proj"}"#))["folders"] as? [[String: Any]] ?? []
    #expect(folders.map { $0["path"] as? String } == ["Inbox/Projects", "Archive/Old projects"])
    #expect(box.ran[1] == ["folders", "list", "--filter", "proj"])

    let moved = object(await tools.run(name: "mail_move", arguments: #"{"messages":"1, 2, 1","folder":1}"#))
    #expect(box.ran[2] == ["messages", "move", "id-a", "id-b", "--to", "f-1"])
    #expect(moved["done"] as? String == "2 emails are now in Projects.")

    // Number 1 is the same email under its new id; deleting is a move to Deleted Items.
    let deleted = object(await tools.run(name: "mail_delete", arguments: #"{"messages":"1"}"#))
    #expect(box.ran[3] == ["messages", "move", "id-a-moved", "--to", "deleted"])
    #expect(deleted["done"] as? String == "1 email is now in Deleted Items.")
    #expect(object(await tools.run(name: "mail_delete", arguments: #"{"messages":"9"}"#))["error"] != nil)
    #expect(object(await tools.run(name: "mail_delete", arguments: #"{"messages":"all"}"#))["error"] != nil)
    #expect(!box.ran.contains { $0.prefix(2) == ["messages", "delete"] } && box.ran.count == 4)
}

@Test func anItemIsAddedToTheWorkCalendarWithoutAttendees() async {
    let box = Mailbox { _ in printed(["id": "ev-9", "subject": "Dentist", "start": "2026-12-14T08:00:00Z", "end": "2026-12-14T08:30:00Z", "isOrganizer": true]) }
    let tools = WorkMailTools(host: box, calendar: athens())
    let made = object(await tools.run(name: "event_create", arguments: #"{"title":"Dentist","start":"2026-12-14 10:00","minutes":30,"place":"Main Street 1","notes":"Bring the papers"}"#))
    #expect(box.ran[0] == ["calendar", "create", "--subject", "Dentist", "--start", "2026-12-14 10:00", "--duration", "30", "--location", "Main Street 1", "--body", "Bring the papers"])
    #expect(made["start"] as? String == "Monday 2026-12-14 10:00" && (made["done"] as? String)?.contains("Nobody was invited") == true)
    #expect(made["number"] as? Int == 1)

    _ = await tools.run(name: "event_create", arguments: #"{"title":"Leave","start":"2026-12-24","all_day":"yes","last_day":"2026-12-26"}"#)
    #expect(box.ran[1] == ["calendar", "create", "--subject", "Leave", "--all-day", "--start", "2026-12-24", "--end", "2026-12-26"])
    for wrong in [#"{"title":"x","start":"tomorrow at ten","minutes":30}"#, #"{"title":"x","start":"2026-12-14 10:00"}"#, #"{"start":"2026-12-14 10:00","minutes":30}"#,
                  #"{"title":"x","start":"2026-12-24","all_day":"yes","last_day":"2026-12-20"}"#] {
        #expect(object(await tools.run(name: "event_create", arguments: wrong))["error"] != nil)
    }
    #expect(box.ran.count == 2)
    // Nothing a model gives reaches the command as an attendee or a Teams meeting.
    #expect(!box.ran.joined().contains { $0.contains("attendee") || $0 == "--teams" })
}

