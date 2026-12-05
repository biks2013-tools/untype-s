import Foundation
import Testing
@testable import UntypeCore

private final class FakePhone: PhoneHost, @unchecked Sendable {
    var all: [PhoneContact]
    var outcome: PhoneScreenOutcome = .shown
    var shown: [String] = []
    var opened: [URL] = []
    var refuses = false

    init(_ all: [PhoneContact]) {
        self.all = all
    }

    func contacts() async throws -> [PhoneContact] {
        if refuses {
            throw VideoDigestError.source("untype may not see the contacts.")
        }
        return all
    }

    func show(contact: PhoneContact) async throws -> PhoneScreenOutcome {
        shown.append(contact.id)
        return outcome
    }

    var calendar: [PhoneEvent] = []
    var asked: [(Date, Date)] = []
    var shownEvents: [String] = []

    func events(from: Date, to: Date) async throws -> [PhoneEvent] {
        asked.append((from, to))
        return calendar.filter { $0.start < to && $0.end > from }
    }

    func show(event: PhoneEvent) async throws -> PhoneScreenOutcome {
        shownEvents.append(event.id)
        return outcome
    }

    var followedShown = 0

    func showFollowed() async throws -> PhoneScreenOutcome {
        followedShown += 1
        return outcome
    }

    func open(_ url: URL, title: String) async throws -> PhoneScreenOutcome {
        opened.append(url)
        return outcome
    }
}

private func phone(_ value: String, _ label: String = "mobile") -> PhoneContact.Address {
    .init(label: label, value: value, isPhone: true)
}

private let people = [
    PhoneContact(id: "a", name: "Ελένη Παπαδοπούλου", addresses: [phone("691 000 0001")]),
    PhoneContact(id: "b", name: "Christos Andreou", organisation: "Example Works", addresses: [phone("+30 691 000 0002"), phone("0030 210 000 0003", "work"), .init(label: "work", value: "c.andreou@example.com", isPhone: false)]),
    PhoneContact(id: "c", name: "Άννα Γεωργίου", nickname: "Annoula", addresses: [.init(label: "home", value: "anna@example.com", isPhone: false)]),
    PhoneContact(id: "d", name: "", organisation: "Example Plumbing", addresses: [phone("020 7946 0000", "work")])
]

private func object(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

@Test func contactsAreFoundAcrossGreekAndLatinSpelling() {
    func ids(_ query: String) -> [String] { PhoneContacts.find(query, in: people).map(\.id) }
    #expect(ids("Eleni Papadopoulou") == ["a"])
    #expect(ids("ελενη") == ["a"])
    #expect(ids("Χρήστος Ανδρέου") == ["b"])
    #expect(ids("Costas") == [])
    #expect(ids("anna") == ["c"])
    #expect(ids("Annoula") == ["c"])
    #expect(ids("Γεωργιου Αννα") == ["c"])
    #expect(ids("example") == ["d", "b"] || ids("example") == ["b", "d"])
    #expect(ids("papad") == ["a"])
    #expect(ids("  ") == [])
}

@Test func whatsAppNeedsTheCountryCodeOfANumber() throws {
    #expect(try PhoneContacts.whatsApp(phone("+30 691 000 0002"), countryCode: nil, text: nil).absoluteString == "https://wa.me/306910000002")
    #expect(try PhoneContacts.whatsApp(phone("0030 210 000 0003"), countryCode: nil, text: nil).absoluteString == "https://wa.me/302100000003")
    #expect(try PhoneContacts.whatsApp(phone("691 000 0001"), countryCode: 30, text: "Έρχομαι σε 5'").absoluteString == "https://wa.me/306910000001?text=%CE%88%CF%81%CF%87%CE%BF%CE%BC%CE%B1%CE%B9%20%CF%83%CE%B5%205%27")
    #expect(try PhoneContacts.whatsApp(phone("020 7946 0000"), countryCode: 44, text: nil).absoluteString == "https://wa.me/442079460000")
    #expect(try PhoneContacts.whatsApp(phone("(+30) 691-000-0004"), countryCode: 30, text: nil).absoluteString == "https://wa.me/306910000004")
    // Never a guessed country.
    #expect(throws: VideoDigestError.self) { try PhoneContacts.whatsApp(phone("691 000 0001"), countryCode: nil, text: nil) }
    #expect(throws: VideoDigestError.self) { try PhoneContacts.whatsApp(.init(label: "", value: "anna@example.com", isPhone: false), countryCode: 30, text: nil) }
}

@Test func messagesOpenAtANumberOrAnAddress() throws {
    #expect(try PhoneContacts.messages(phone("+30 691 000 0002"), text: nil).absoluteString == "sms:+306910000002")
    #expect(try PhoneContacts.messages(phone("691 000 0001"), text: "On my way & more").absoluteString == "sms:6910000001&body=On%20my%20way%20%26%20more")
    #expect(try PhoneContacts.messages(.init(label: "", value: "anna@example.com", isPhone: false), text: nil).absoluteString == "sms:anna@example.com")
}

@Test func phoneToolsFindShowAndOpen() async {
    let host = FakePhone(people)
    let tools = PhoneTools(host: host)
    // Nothing listed yet.
    #expect(object(await tools.run(name: "show_contact", arguments: #"{"contact":1}"#))["error"] != nil)

    let found = object(await tools.run(name: "find_contacts", arguments: #"{"name":"Christos"}"#))
    let contacts = found["contacts"] as? [[String: Any]]
    #expect(contacts?.count == 1)
    #expect(contacts?.first?["name"] as? String == "Christos Andreou")
    #expect((contacts?.first?["addresses"] as? [[String: Any]])?.count == 3)

    #expect((object(await tools.run(name: "show_contact", arguments: #"{"contact":1}"#))["done"] as? String)?.hasSuffix("is on the screen now.") == true)
    #expect(host.shown == ["b"])

    // Two phone numbers: the model must ask which.
    #expect((object(await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"whatsapp"}"#))["error"] as? String)?.contains("more than one number") == true)
    // An e-mail address is no WhatsApp number.
    #expect(object(await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"whatsapp","address":3}"#))["error"] != nil)
    #expect(host.opened.isEmpty)

    host.outcome = .notified
    let waiting = object(await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"whatsapp","address":1,"text":"Hello"}"#))["done"] as? String
    #expect(waiting?.contains("notification") == true)
    #expect(waiting?.contains("on the screen now") == false)
    #expect(host.opened.map(\.absoluteString) == ["https://wa.me/306910000002?text=Hello"])

    host.outcome = .shown
    _ = await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"messages","address":3}"#)
    #expect(host.opened.last?.absoluteString == "sms:c.andreou@example.com")
}

@Test func phoneToolsChooseTheOnlyNumberAndSayWhatIsMissing() async {
    let host = FakePhone(people)
    let tools = PhoneTools(host: host)
    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Ελένη"}"#)
    // One number, stored without a country code.
    #expect((object(await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"whatsapp"}"#))["error"] as? String)?.contains("country_code") == true)
    _ = await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"whatsapp","country_code":30}"#)
    _ = await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"messages"}"#)
    #expect(host.opened.map(\.absoluteString) == ["https://wa.me/306910000001", "sms:6910000001"])

    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Anna"}"#)
    #expect((object(await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"whatsapp"}"#))["error"] as? String)?.contains("no phone number") == true)

    #expect((object(await tools.run(name: "find_contacts", arguments: #"{"name":"Nobody"}"#))["contacts"] as? [[String: Any]])?.isEmpty == true)
    host.refuses = true
    #expect(object(await tools.run(name: "find_contacts", arguments: #"{"name":"Anna"}"#))["error"] as? String == "untype may not see the contacts.")
}

@Test func theSavedTurnOfAContactSearchKeepsNamesOnly() async {
    let tools = PhoneTools(host: FakePhone(people))
    let output = await tools.run(name: "find_contacts", arguments: #"{"name":"Christos"}"#)
    let summary = await MainActor.run { VideoConversation.summary(of: output) }
    #expect(summary == "1. Christos Andreou")
}

@Test func twoToolboxesAnswerEachForItsOwnTools() async throws {
    let both = LiveVoiceToolboxes(WebSearchTool(apiKey: "k", settings: try .init(results: 1, contents: 1, characters: 500)), PhoneTools(host: FakePhone(people)))
    #expect(both.tools.map(\.name).contains("web_search"))
    #expect(both.tools.map(\.name).suffix(8) == ["show_contact", "open_conversation", "call_contact", "calendar_events", "show_event", "show_followed", "open_in_youtube", "open_teams_calendar"])
    #expect(object(await both.run(name: "find_contacts", arguments: #"{"name":"Anna"}"#))["contacts"] != nil)
}

private var athens: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Athens")!
    return calendar
}

private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    athens.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

@Test func teamsOpensAtAnEmailAddress() async throws {
    let mail = PhoneContact.Address(label: "work", value: "c.andreou@example.com", isPhone: false)
    #expect(try PhoneContacts.teams(mail, text: nil).absoluteString == "msteams://teams.microsoft.com/l/chat/0/0?users=c.andreou@example.com")
    #expect(try PhoneContacts.teams(mail, text: "Στις 5;").absoluteString == "msteams://teams.microsoft.com/l/chat/0/0?users=c.andreou@example.com&message=%CE%A3%CF%84%CE%B9%CF%82%205%3B")
    #expect(throws: VideoDigestError.self) { try PhoneContacts.teams(phone("691 000 0001"), text: nil) }

    let host = FakePhone(people)
    let tools = PhoneTools(host: host)
    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Christos"}"#)
    // Two numbers and one e-mail address: Teams needs no question.
    _ = await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"teams"}"#)
    #expect(host.opened.map(\.absoluteString) == ["msteams://teams.microsoft.com/l/chat/0/0?users=c.andreou@example.com"])
    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Eleni"}"#)
    #expect((object(await tools.run(name: "open_conversation", arguments: #"{"contact":1,"app":"teams"}"#))["error"] as? String)?.contains("no e-mail address") == true)
}

@Test func calendarEventsOfTheDaysAskedFor() async {
    let host = FakePhone([])
    host.calendar = [
        PhoneEvent(id: "2", title: "Budget review", start: at(2, 15), end: at(2, 16), calendar: "Work", location: "Room 4", organiser: "Christos Andreou", attendees: (1...10).map { "Person \($0)" }),
        PhoneEvent(id: "1", title: "Stand-up", start: at(2, 9, 30), end: at(2, 9, 45), calendar: "Work"),
        PhoneEvent(id: "3", title: "Name day", start: at(3, 0), end: at(4, 0), allDay: true, calendar: "Home"),
        PhoneEvent(id: "4", title: "Dentist", start: at(9, 18), end: at(9, 19))
    ]
    let tools = PhoneTools(host: host, calendar: athens, now: { at(1, 8, 5) })
    #expect(tools.instruction.contains("Tuesday 2026-12-01, 08:05"))
    #expect(tools.instruction.contains("Europe/Athens"))

    let day = object(await tools.run(name: "calendar_events", arguments: #"{"start":"2026-12-02","days":1}"#))
    let events = day["events"] as? [[String: Any]] ?? []
    #expect(host.asked.first?.0 == at(2, 0) && host.asked.first?.1 == at(3, 0))
    #expect(events.map { $0["title"] as? String } == ["Stand-up", "Budget review"])
    #expect(events.first?["start"] as? String == "Wednesday 2026-12-02 09:30")
    #expect(events.last?["place"] as? String == "Room 4")
    #expect((events.last?["attendees"] as? [String])?.count == 8)
    #expect(events.last?["more_attendees"] as? Int == 2)
    #expect(day["today"] as? String == "2026-12-01")

    #expect((object(await tools.run(name: "show_event", arguments: #"{"event":2}"#))["done"] as? String)?.contains("Budget review") == true)
    #expect(host.shownEvents == ["2"])
    #expect(object(await tools.run(name: "show_event", arguments: #"{"event":3}"#))["error"] != nil)

    let week = object(await tools.run(name: "calendar_events", arguments: #"{"start":"2026-12-01","days":7}"#))["events"] as? [[String: Any]] ?? []
    #expect(week.count == 3)
    #expect(week.last?["all_day"] as? String == "Thursday 2026-12-03")

    #expect((object(await tools.run(name: "calendar_events", arguments: #"{"start":"2026-12-12","days":1}"#))["events"] as? [[String: Any]])?.isEmpty == true)
    #expect(object(await tools.run(name: "calendar_events", arguments: #"{"start":"tomorrow","days":1}"#))["error"] != nil)
    #expect(object(await tools.run(name: "calendar_events", arguments: #"{"start":"2026-12-01","days":90}"#))["error"] != nil)

    _ = await tools.run(name: "open_teams_calendar", arguments: "{}")
    #expect(host.opened.last?.absoluteString == "msteams://teams.microsoft.com/l/entity/ef56c0de-36fc-4ef8-b417-3d82ba9d073c/calendar")

    // A video's address is opened in YouTube; anything else is refused (FR-108).
    _ = await tools.run(name: "open_in_youtube", arguments: #"{"url":"https://youtu.be/aaaaaaaaa01"}"#)
    #expect(host.opened.last?.absoluteString == "https://www.youtube.com/watch?v=aaaaaaaaa01")
    #expect(object(await tools.run(name: "open_in_youtube", arguments: #"{"url":"https://example.com/"}"#))["error"] != nil)

    // The saved turn keeps how many, not what.
    let output = await tools.run(name: "calendar_events", arguments: #"{"start":"2026-12-02","days":1}"#)
    let summary = await MainActor.run { VideoConversation.summary(of: output) }
    #expect(summary == "2 events, 1 days from 2026-12-02")
}

@Test func callingAContactNeedsOneNumber() async throws {
    #expect(try PhoneContacts.call(phone("+30 691 000 0002")).absoluteString == "tel:+306910000002")
    #expect(try PhoneContacts.call(phone("(210) 000-0003")).absoluteString == "tel:2100000003")
    #expect(throws: VideoDigestError.self) { try PhoneContacts.call(.init(label: "", value: "anna@example.com", isPhone: false)) }

    let host = FakePhone(people)
    let tools = PhoneTools(host: host)
    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Christos"}"#)
    // Two numbers: the model must ask which; an e-mail address is not one.
    #expect((object(await tools.run(name: "call_contact", arguments: #"{"contact":1}"#))["error"] as? String)?.contains("more than one number") == true)
    #expect(object(await tools.run(name: "call_contact", arguments: #"{"contact":1,"address":3}"#))["error"] != nil)
    #expect(host.opened.isEmpty)
    #expect((object(await tools.run(name: "call_contact", arguments: #"{"contact":1,"address":2}"#))["done"] as? String)?.contains("confirm the call to Christos Andreou") == true)
    #expect(host.opened.map(\.absoluteString) == ["tel:00302100000003"])

    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Eleni"}"#)
    host.outcome = .notified
    #expect((object(await tools.run(name: "call_contact", arguments: #"{"contact":1}"#))["done"] as? String)?.hasPrefix("No call yet") == true)
    _ = await tools.run(name: "find_contacts", arguments: #"{"name":"Anna"}"#)
    #expect((object(await tools.run(name: "call_contact", arguments: #"{"contact":1}"#))["error"] as? String)?.contains("no phone number") == true)
}
