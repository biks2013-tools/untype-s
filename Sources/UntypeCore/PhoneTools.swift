import Foundation

/// A contact of the phone, as far as a conversation needs it (plan-088):
/// its names and the numbers and addresses it can be written to.
public struct PhoneContact: Sendable, Equatable {
    public struct Address: Sendable, Equatable {
        /// "mobile", "home", "work"…, as the phone names it; may be empty.
        public var label: String
        public var value: String
        public var isPhone: Bool

        public init(label: String, value: String, isPhone: Bool) {
            self.label = label
            self.value = value
            self.isPhone = isPhone
        }
    }

    /// The phone's own identifier of the contact.
    public var id: String
    public var name: String
    public var nickname: String
    public var organisation: String
    /// The phone numbers first, then the e-mail addresses.
    public var addresses: [Address]

    public init(id: String, name: String, nickname: String = "", organisation: String = "", addresses: [Address] = []) {
        self.id = id
        self.name = name
        self.nickname = nickname
        self.organisation = organisation
        self.addresses = addresses
    }

    /// What the user knows the contact by.
    public var title: String {
        [name, nickname, organisation].first { !$0.isEmpty } ?? "A contact without a name"
    }
}

/// An event of the phone's calendars, as far as a conversation needs it (plan-089).
public struct PhoneEvent: Sendable, Equatable {
    /// The host's own name for this occurrence.
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    /// The calendar it is in ("Work", "Home"…).
    public var calendar: String
    public var location: String
    public var organiser: String
    public var attendees: [String]

    public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, calendar: String = "", location: String = "", organiser: String = "", attendees: [String] = []) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendar = calendar
        self.location = location
        self.organiser = organiser
        self.attendees = attendees
    }
}

/// What became of something the model asked to bring on the screen.
public enum PhoneScreenOutcome: Sendable, Equatable {
    /// It is on the screen now.
    case shown
    /// untype is not on the screen: a notification waits for the user's tap.
    case notified
    /// untype is not on the screen and may not notify: it shows when the user returns.
    case waiting
}

/// The phone, as the tools need it. The app gives it (Contacts, the screen).
public protocol PhoneHost: Sendable {
    /// Every contact the user lets untype see. Throws, in plain words, without that permission.
    func contacts() async throws -> [PhoneContact]
    func show(contact: PhoneContact) async throws -> PhoneScreenOutcome
    /// The events of every calendar the phone shows, between two moments. Throws, in plain words, without that permission.
    func events(from: Date, to: Date) async throws -> [PhoneEvent]
    func show(event: PhoneEvent) async throws -> PhoneScreenOutcome
    /// Opens another app at `url`; `title` says what, for the notification.
    func open(_ url: URL, title: String) async throws -> PhoneScreenOutcome
    /// Brings the followed channels, topics and sites on the screen, where the user can change them (FR-102).
    func showFollowed() async throws -> PhoneScreenOutcome
}

/// Finding a contact by a name as it was heard (plan-088).
public enum PhoneContacts {
    /// The most contacts in one answer (a voice cannot use more).
    public static let listLimit = 8

    /// A name's words as they sound, so that a name stored in Greek is
    /// found by its Latin spelling and the reverse, with or without accents.
    static func keys(_ text: String) -> [String] {
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return plain.split { !($0.isLetter || $0.isNumber) }.map { key(String($0)) }.filter { !$0.isEmpty }
    }

    private static let greekPairs: [(String, String)] = [
        ("ου", "u"), ("αι", "e"), ("ει", "i"), ("οι", "i"), ("υι", "i"), ("αυ", "av"), ("ευ", "ev"),
        ("μπ", "b"), ("ντ", "d"), ("γκ", "g"), ("γγ", "g"), ("τσ", "ts"), ("τζ", "tz")
    ]
    private static let greekLetters: [Character: String] = [
        "α": "a", "β": "v", "γ": "g", "δ": "d", "ε": "e", "ζ": "z", "η": "i", "θ": "th", "ι": "i", "κ": "k", "λ": "l", "μ": "m",
        "ν": "n", "ξ": "x", "ο": "o", "π": "p", "ρ": "r", "σ": "s", "ς": "s", "τ": "t", "υ": "i", "φ": "f", "χ": "h", "ψ": "ps", "ω": "o"
    ]
    private static let latinPairs: [(String, String)] = [
        ("ou", "u"), ("ch", "h"), ("ph", "f"), ("ng", "g"), ("y", "i"), ("c", "k"), ("w", "o")
    ]

    private static func key(_ word: String) -> String {
        var text = word
        for (from, to) in greekPairs {
            text = text.replacingOccurrences(of: from, with: to)
        }
        text = text.map { greekLetters[$0] ?? String($0) }.joined()
        for (from, to) in latinPairs {
            text = text.replacingOccurrences(of: from, with: to)
        }
        // "Anna" and "Άννα" are one name.
        var out = ""
        for character in text where out.last != character {
            out.append(character)
        }
        return out
    }

    /// The contacts whose names have every word of `query` (or its
    /// beginning), those with whole words first.
    public static func find(_ query: String, in contacts: [PhoneContact]) -> [PhoneContact] {
        let wanted = keys(query)
        guard !wanted.isEmpty else {
            return []
        }
        var found: [(contact: PhoneContact, whole: Int)] = []
        for contact in contacts {
            let words = keys(contact.name) + keys(contact.nickname) + keys(contact.organisation)
            guard wanted.allSatisfy({ word in words.contains { $0.hasPrefix(word) } }) else {
                continue
            }
            found.append((contact, wanted.filter(words.contains).count))
        }
        return found.sorted { ($0.whole, $1.contact.title) > ($1.whole, $0.contact.title) }.map(\.contact)
    }

    /// The address that opens the Messages app at the conversation with `address`.
    static func messages(_ address: PhoneContact.Address, text: String?) throws -> URL {
        let to = address.isPhone ? address.value.filter { $0.isNumber || $0 == "+" } : address.value
        guard !to.isEmpty, let encoded = to.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "+@._-"))) else {
            throw VideoDigestError.source("This number cannot be written to.")
        }
        return try url("sms:\(encoded)" + (query(text).map { "&body=\($0)" } ?? ""))
    }

    /// The address that opens WhatsApp at the conversation with a number.
    /// WhatsApp needs the country's code: the number's own, or `countryCode`.
    static func whatsApp(_ address: PhoneContact.Address, countryCode: Int?, text: String?) throws -> URL {
        guard address.isPhone else {
            throw VideoDigestError.source("WhatsApp needs a phone number, not an e-mail address.")
        }
        // "(+30) 691…" is international too.
        let value = address.value.filter { $0.isNumber || $0 == "+" }
        var digits = value.filter(\.isNumber)
        if value.hasPrefix("+") {
            // International already.
        } else if digits.hasPrefix("00") {
            digits.removeFirst(2)
        } else {
            guard let countryCode, (1...999).contains(countryCode) else {
                throw VideoDigestError.source("This number is stored without a country code, which WhatsApp needs. Ask the user which country the number is in, unless they said, and call again with country_code (for example 30 for Greece).")
            }
            // The 0 many countries put before a national number is not dialled from abroad.
            if digits.hasPrefix("0") {
                digits.removeFirst()
            }
            digits = "\(countryCode)\(digits)"
        }
        guard digits.count >= 7 else {
            throw VideoDigestError.source("This number is too short for WhatsApp.")
        }
        return try url("https://wa.me/\(digits)" + (query(text).map { "?text=\($0)" } ?? ""))
    }

    /// The address that opens Microsoft Teams at the chat with an e-mail address.
    static func teams(_ address: PhoneContact.Address, text: String?) throws -> URL {
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "@._-"))
        guard !address.isPhone, address.value.contains("@"), let to = address.value.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw VideoDigestError.source("Teams needs the person's work e-mail address, not a phone number.")
        }
        return try url("msteams://teams.microsoft.com/l/chat/0/0?users=\(to)" + (query(text).map { "&message=\($0)" } ?? ""))
    }

    /// The address that makes the phone call a number (iOS asks the user first).
    static func call(_ address: PhoneContact.Address) throws -> URL {
        let number = address.value.filter { $0.isNumber || $0 == "+" || $0 == "*" || $0 == "#" }
        guard address.isPhone, number.contains(where: \.isNumber), let encoded = number.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "+*"))) else {
            throw VideoDigestError.source("This is not a phone number that can be called.")
        }
        return try url("tel:\(encoded)")
    }

    /// The address that opens Microsoft Teams at its own calendar (the
    /// built-in Calendar app of Teams, by its id).
    static let teamsCalendar = URL(string: "msteams://teams.microsoft.com/l/entity/ef56c0de-36fc-4ef8-b417-3d82ba9d073c/calendar")!

    private static func query(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    }

    private static func url(_ text: String) throws -> URL {
        guard let url = URL(string: text) else {
            throw VideoDigestError.source("This number cannot be written to.")
        }
        return url
    }
}

/// The tools that reach the phone in a spoken conversation (plan-088,
/// plan-089): finding a contact, showing its card, opening the conversation
/// with it in Messages, WhatsApp or Teams, and reading the calendar.
/// Reading messages is not possible on a phone.
public final class PhoneTools: LiveVoiceToolbox, @unchecked Sendable {
    /// The most days of the calendar in one answer, and the most events.
    static let dayLimit = 31
    static let eventLimit = 40
    /// The most attendees named for an event.
    static let attendeeLimit = 8

    private let host: PhoneHost
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var listed: [PhoneContact] = []
    private var listedEvents: [PhoneEvent] = []

    public init(host: PhoneHost, calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() }) {
        self.host = host
        self.calendar = calendar
        self.now = now
    }

    private func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    private static let whichContact = LiveVoiceTool.Parameter(name: "contact", type: "integer", description: "The contact's number in the latest list find_contacts gave you.")

    public static let own = [
        LiveVoiceTool(
            name: "find_contacts",
            description: "Looks in the user's contacts for a person or a company by name. Returns a numbered list with each contact's phone numbers and e-mail addresses, each with its own number.",
            parameters: [.init(name: "name", type: "string", description: "The name as the user said it: a first name, a surname, both, or a company.")],
            required: ["name"]
        ),
        LiveVoiceTool(name: "show_contact", description: "Brings a contact's card on the phone's screen.", parameters: [whichContact], required: ["contact"]),
        LiveVoiceTool(
            name: "open_conversation",
            description: "Brings the user's conversation with a contact on the phone's screen, in the Messages app, in WhatsApp or in Microsoft Teams, where the user reads it and writes. With `text`, the message is put in the box ready to send; the user sends it. You cannot read the messages and you cannot send one.",
            parameters: [
                whichContact,
                .init(name: "app", type: "string", description: "\"messages\" (SMS and iMessage), \"whatsapp\" or \"teams\" (Microsoft Teams, by the contact's work e-mail address)."),
                .init(name: "address", type: "integer", description: "Which of the contact's numbers or addresses, by its number in the list. Needed when the contact has more than one."),
                .init(name: "country_code", type: "integer", description: "WhatsApp only, for a number stored without a country code: the country's calling code, for example 30 for Greece."),
                .init(name: "text", type: "string", description: "A message to put in the box, when the user dictated one.")
            ],
            required: ["contact", "app"]
        ),
        LiveVoiceTool(
            name: "call_contact",
            description: "Starts a phone call to a contact's number. The phone asks the user to confirm before it dials. Use it only when the user asked to call someone.",
            parameters: [
                whichContact,
                .init(name: "address", type: "integer", description: "Which of the contact's phone numbers, by its number in the list. Needed when the contact has more than one.")
            ],
            required: ["contact"]
        ),
        LiveVoiceTool(
            name: "calendar_events",
            description: "Reads the user's calendar (every calendar the phone shows, work and personal): the events of one day or of some days in a row, numbered, with their times, place, organiser and attendees. Times are the phone's local time.",
            parameters: [
                .init(name: "start", type: "string", description: "The first day, as YYYY-MM-DD."),
                .init(name: "days", type: "integer", description: "How many days from it: 1 for one day, 7 for a week. At most 31.")
            ],
            required: ["start", "days"]
        ),
        LiveVoiceTool(
            name: "show_event",
            description: "Brings an event of the calendar on the phone's screen, with its details and its link to join.",
            parameters: [.init(name: "event", type: "integer", description: "The event's number in the latest list calendar_events gave you.")],
            required: ["event"]
        ),
        LiveVoiceTool(
            name: "show_followed",
            description: "Brings on the phone's screen the list of what the user follows: the channels, the muted channels, the topics and the sites. There they can also change it themselves. Call it when the user asks to see the list.",
            parameters: [],
            required: []
        ),
        LiveVoiceTool(
            name: "open_in_youtube",
            description: "Opens a video on the phone, in YouTube. Give the video's address exactly as a list or open_video gave it.",
            parameters: [.init(name: "url", type: "string", description: "The video's YouTube address (url).")],
            required: ["url"]
        ),
        LiveVoiceTool(
            name: "open_teams_calendar",
            description: "Brings the calendar of Microsoft Teams on the phone's screen, for the user to look at. You cannot read it.",
            parameters: [],
            required: []
        )
    ]

    public var tools: [LiveVoiceTool] { Self.own }

    /// The instruction for the conversation that starts now.
    public var instruction: String { instruction(workCalendar: false) }

    /// `workCalendar`: the conversation also has the tools of the user's work
    /// calendar (`WorkMailTools`, FR-111), so it is not out of reach.
    public func instruction(workCalendar: Bool) -> String {
        let today = formatter("EEEE yyyy-MM-dd, HH:mm").string(from: now())
        let work = workCalendar
            ? "calendar_events sees the calendars set up in the phone's own Calendar; the user's work calendar (Microsoft 365, Teams meetings) is read with work_calendar. When the user asks what they have on a day without saying which calendar, read both, and say an event once when both have it. show_event shows only an event of calendar_events."
            : "calendar_events sees only the calendars set up in the phone's own Calendar. A work calendar kept only in Microsoft Teams or Outlook is not among them and you cannot read it: when the user asks for the Teams calendar, or when their work meetings are missing, say so and open it for them with open_teams_calendar."
        return Self.instruction + "\n" + [
            "You can also read the user's calendar (calendar_events) and bring an event on the screen (show_event). Now it is \(today) on the phone (time zone \(calendar.timeZone.identifier)): work out the day the user means from that and give it as YYYY-MM-DD.",
            work,
            "When you say the events of a day, say the time and the title of each, in order, and the rest (place, people) only when asked or when it matters. Never name an event, a time or a person the tool did not give you; an empty list means nothing is in the calendar those days."
        ].joined(separator: "\n")
    }

    static let instruction = [
        "On this phone you can also look in the user's contacts (find_contacts), bring a contact's card on the screen (show_contact) and bring the user's conversation with a contact on the screen in Messages, WhatsApp or Microsoft Teams (open_conversation). Teams finds a person by the work e-mail address in the contact.",
        "You cannot read messages or search in them, and you cannot send one: say so when asked, and offer to open the conversation, with the user's message ready in the box if they dictate one.",
        "Call find_contacts with the name as the user said it. When nothing is found, try once the other spelling of the name (Greek letters or Latin ones) before you say so. When more than one contact fits, say their names and ask which; when the contact has more than one number, ask which, unless the user said (for example \"the mobile\").",
        "You can call a contact's number (call_contact), only when the user asks to call. Say whom you are calling, and which number when there are several, before you call it. The phone asks the user to confirm; once the call starts the microphone belongs to it and this conversation ends, so say goodbye in that same sentence.",
        "When the user asks to see the channels or the sites they follow, bring the list on the screen with show_followed, and say in a few words what is in it (list_channels and list_sites give it to you). They may change it there themselves or ask you to.",
        "Say a phone number or an address aloud only when the user asks for it.",
        "When the user asks to see or to open a video on YouTube, open it with open_in_youtube. In a spoken answer do not read a video's address out letter by letter: say that you can open it, or that it is written in the conversation on the screen.",
        "A tool's answer says whether the thing is on the screen now or waits for the user to tap a notification or to return to untype: tell the user exactly that."
    ].joined(separator: "\n")

    public func run(name: String, arguments: String) async -> String {
        do {
            let given = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            let answer: [String: Any]
            switch name {
            case "find_contacts": answer = try await find(given)
            case "show_contact":
                let contact = try contact(given)
                answer = ["done": Self.say(try await host.show(contact: contact), what: "The card of \(contact.title)")]
            case "open_conversation": answer = try await open(given)
            case "call_contact": answer = try await call(given)
            case "show_followed":
                answer = ["done": Self.say(try await host.showFollowed(), what: "The list of channels, topics and sites")]
            case "open_in_youtube":
                guard let id = (given["url"] as? String).flatMap(YouTubeVideo.videoID(from:)), let url = URL(string: YouTubeVideo.watchURL(id)) else {
                    throw VideoDigestError.source("open_in_youtube needs a video's YouTube address, as a list gave it.")
                }
                answer = ["done": Self.say(try await host.open(url, title: "the video in YouTube"), what: "The video in YouTube")]
            case "open_teams_calendar":
                answer = ["done": Self.say(try await host.open(PhoneContacts.teamsCalendar, title: "the calendar in Teams"), what: "Teams, asked for its calendar,")]
            case "calendar_events": answer = try await events(given)
            case "show_event":
                let listed = lock.withLock { listedEvents }
                guard let number = given["event"] as? Int, listed.indices.contains(number - 1) else {
                    throw VideoDigestError.source("Give the event's number in the latest list of calendar_events (call it first).")
                }
                answer = ["done": Self.say(try await host.show(event: listed[number - 1]), what: "The event “\(listed[number - 1].title)”")]
            default: throw VideoDigestError.source("Unknown tool: \(name)")
            }
            return LiveVoiceWire.json(answer)
        } catch {
            return LiveVoiceWire.json(["error": error.localizedDescription])
        }
    }

    private func find(_ given: [String: Any]) async throws -> [String: Any] {
        guard let name = (given["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw VideoDigestError.source("find_contacts needs a name.")
        }
        let found = PhoneContacts.find(name, in: try await host.contacts())
        let shown = Array(found.prefix(PhoneContacts.listLimit))
        lock.withLock { listed = shown }
        var answer: [String: Any] = ["contacts": shown.enumerated().map { index, contact -> [String: Any] in
            var entry: [String: Any] = ["number": index + 1, "name": contact.title]
            if !contact.organisation.isEmpty, contact.organisation != contact.title {
                entry["organisation"] = contact.organisation
            }
            entry["addresses"] = contact.addresses.enumerated().map { position, address -> [String: Any] in
                ["number": position + 1, "kind": address.isPhone ? "phone" : "email", "label": address.label, "value": address.value]
            }
            return entry
        }]
        if found.isEmpty {
            answer["note"] = "No contact has this name as it is written here."
        } else if found.count > shown.count {
            answer["note"] = "\(found.count - shown.count) more contacts fit: ask the user for more of the name."
        }
        return answer
    }

    private func events(_ given: [String: Any]) async throws -> [String: Any] {
        let day = formatter("yyyy-MM-dd")
        guard let text = given["start"] as? String, let start = day.date(from: text.trimmingCharacters(in: .whitespaces)) else {
            throw VideoDigestError.source("calendar_events needs start as YYYY-MM-DD.")
        }
        guard let days = given["days"] as? Int, (1...Self.dayLimit).contains(days), let end = calendar.date(byAdding: .day, value: days, to: start) else {
            throw VideoDigestError.source("calendar_events needs days, from 1 to \(Self.dayLimit).")
        }
        let found = try await host.events(from: start, to: end).sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        let shown = Array(found.prefix(Self.eventLimit))
        lock.withLock { listedEvents = shown }
        let moment = formatter("EEEE yyyy-MM-dd HH:mm")
        let whole = formatter("EEEE yyyy-MM-dd")
        var answer: [String: Any] = [
            "from": day.string(from: start),
            "days": days,
            "today": day.string(from: now()),
            "events": shown.enumerated().map { index, event -> [String: Any] in
                var entry: [String: Any] = ["number": index + 1, "title": event.title.isEmpty ? "(no title)" : event.title]
                if event.allDay {
                    entry["all_day"] = whole.string(from: event.start)
                } else {
                    entry["start"] = moment.string(from: event.start)
                    entry["end"] = moment.string(from: event.end)
                }
                for (key, value) in [("calendar", event.calendar), ("place", event.location), ("organiser", event.organiser)] where !value.isEmpty {
                    entry[key] = value
                }
                if !event.attendees.isEmpty {
                    entry["attendees"] = Array(event.attendees.prefix(Self.attendeeLimit))
                    if event.attendees.count > Self.attendeeLimit {
                        entry["more_attendees"] = event.attendees.count - Self.attendeeLimit
                    }
                }
                return entry
            }
        ]
        if found.count > shown.count {
            answer["note"] = "\(found.count - shown.count) more events are not listed: ask for fewer days."
        }
        return answer
    }

    private func contact(_ given: [String: Any]) throws -> PhoneContact {
        let listed = lock.withLock { self.listed }
        guard let number = given["contact"] as? Int, listed.indices.contains(number - 1) else {
            throw VideoDigestError.source("Give the contact's number in the latest list of find_contacts (call it first).")
        }
        return listed[number - 1]
    }

    private func call(_ given: [String: Any]) async throws -> [String: Any] {
        let contact = try contact(given)
        let phones = contact.addresses.enumerated().filter { $0.element.isPhone }
        guard !phones.isEmpty else {
            throw VideoDigestError.source("\(contact.title) has no phone number in the contacts.")
        }
        let address: PhoneContact.Address
        if let position = given["address"] as? Int {
            guard let chosen = phones.first(where: { $0.offset == position - 1 }) else {
                throw VideoDigestError.source("address \(position) of \(contact.title) is not a phone number: give one of \(phones.map { String($0.offset + 1) }.joined(separator: ", ")).")
            }
            address = chosen.element
        } else if phones.count == 1 {
            address = phones[0].element
        } else {
            throw VideoDigestError.source("\(contact.title) has more than one number: ask the user which, and call again with address.")
        }
        switch try await host.open(try PhoneContacts.call(address), title: "call \(contact.title)") {
        case .shown: return ["done": "The phone is asking the user to confirm the call to \(contact.title). When the call starts, this conversation ends."]
        case .notified: return ["done": "No call yet: untype is not in front, so the phone showed a notification. The phone asks to confirm the call to \(contact.title) when the user taps the notification or returns to untype."]
        case .waiting: return ["done": "No call yet: untype is not in front and may not show notifications. The phone asks to confirm the call to \(contact.title) when the user returns to untype."]
        }
    }

    private func open(_ given: [String: Any]) async throws -> [String: Any] {
        let contact = try contact(given)
        let app = (given["app"] as? String ?? "").lowercased()
        guard ["messages", "whatsapp", "teams"].contains(app) else {
            throw VideoDigestError.source("app must be \"messages\", \"whatsapp\" or \"teams\".")
        }
        // WhatsApp knows people by phone number only, Teams by e-mail address only.
        let usable = contact.addresses.enumerated().filter { app == "messages" || $0.element.isPhone == (app == "whatsapp") }
        guard !usable.isEmpty else {
            throw VideoDigestError.source("\(contact.title) has no \(app == "whatsapp" ? "phone number" : app == "teams" ? "e-mail address" : "number or address") in the contacts.")
        }
        let address: PhoneContact.Address
        if let position = given["address"] as? Int {
            guard let chosen = usable.first(where: { $0.offset == position - 1 }) else {
                throw VideoDigestError.source("address \(position) of \(contact.title) cannot be used here: give one of \(usable.map { String($0.offset + 1) }.joined(separator: ", ")).")
            }
            address = chosen.element
        } else if usable.count == 1 {
            address = usable[0].element
        } else if app == "messages", usable.filter({ $0.element.isPhone }).count == 1 {
            // One number: no question. E-mail addresses beside it are the second choice.
            address = usable.first { $0.element.isPhone }!.element
        } else {
            throw VideoDigestError.source("\(contact.title) has more than one \(app == "teams" ? "e-mail address" : "number"): ask the user which, and call again with address.")
        }
        let text = given["text"] as? String
        let url: URL
        switch app {
        case "whatsapp": url = try PhoneContacts.whatsApp(address, countryCode: given["country_code"] as? Int, text: text)
        case "teams": url = try PhoneContacts.teams(address, text: text)
        default: url = try PhoneContacts.messages(address, text: text)
        }
        let name = app == "whatsapp" ? "WhatsApp" : app == "teams" ? "Teams" : "Messages"
        let outcome = try await host.open(url, title: "\(contact.title) in \(name)")
        let what = "The conversation with \(contact.title) in \(name)" + ((text ?? "").isEmpty ? "" : ", with the message ready to send,")
        return ["done": Self.say(outcome, what: what)]
    }

    static func say(_ outcome: PhoneScreenOutcome, what: String) -> String {
        switch outcome {
        case .shown: return "\(what) is on the screen now."
        case .notified: return "\(what) is not on the screen yet: untype is not in front, so the phone showed a notification. It opens when the user taps the notification or returns to untype."
        case .waiting: return "\(what) is not on the screen yet: untype is not in front and may not show notifications. It opens when the user returns to untype."
        }
    }
}

/// Two toolboxes as one: the conversation's own tools and the phone's.
public final class LiveVoiceToolboxes: LiveVoiceToolbox, @unchecked Sendable {
    private let first: LiveVoiceToolbox
    private let second: LiveVoiceToolbox

    public init(_ first: LiveVoiceToolbox, _ second: LiveVoiceToolbox) {
        self.first = first
        self.second = second
    }

    public var tools: [LiveVoiceTool] { first.tools + second.tools }

    public func run(name: String, arguments: String) async -> String {
        if second.tools.contains(where: { $0.name == name }) {
            return await second.run(name: name, arguments: arguments)
        }
        return await first.run(name: name, arguments: arguments)
    }
}
