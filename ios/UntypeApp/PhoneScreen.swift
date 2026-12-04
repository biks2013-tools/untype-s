import Contacts
import ContactsUI
import EventKit
import EventKitUI
import SwiftUI
import UIKit
import UntypeCore
import UserNotifications

/// The phone's contacts and screen for the agent's tools (plan-088): reads
/// the contacts, shows a contact's card, opens Messages or WhatsApp. What
/// is asked for while untype is not on the screen waits behind a
/// notification: iOS lets only the app in front show something or open
/// another app.
@MainActor
final class PhoneScreen: ObservableObject {
    struct Card: Identifiable {
        let contact: CNContact
        var id: String { contact.identifier }
    }

    struct EventCard: Identifiable {
        let event: EKEvent
        let id: String
    }

    enum Action {
        case card(String)
        case event(String)
        case url(URL)
        case followed
    }

    /// The followed channels, topics and sites are on the screen (FR-102).
    @Published var followedShown = false

    /// The event on the screen.
    @Published var eventCard: EventCard?
    private let calendars = EKEventStore()
    /// The occurrences last read, by the name the tools know them by.
    private var read: [String: EKEvent] = [:]

    /// The card on the screen.
    @Published var card: Card?
    private var pending: Action?
    private static let notification = "untype.phone-screen"
    private var active: NSObjectProtocol?

    init() {
        // untype is in front again (a tap on the notification, or the user's return).
        active = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resume() }
        }
    }

    deinit {
        if let active {
            NotificationCenter.default.removeObserver(active)
        }
    }

    /// Asks for what the tools need. Call it with untype on the screen:
    /// iOS shows no permission question for an app in the background.
    func prepare() async {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = try? await calendars.requestFullAccessToEvents()
        }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }

    /// The events of every calendar the phone shows. Never their notes.
    func events(from: Date, to: Date) throws -> [PhoneEvent] {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            break
        case .notDetermined:
            throw AppError("untype has not asked to see the calendar yet. The user must start the agent with untype on the screen and allow it.")
        default:
            throw AppError("untype may not read the calendar. The user can allow full access in the phone's Settings → Privacy & Security → Calendars → untype.")
        }
        read = [:]
        return calendars.events(matching: calendars.predicateForEvents(withStart: from, end: to, calendars: nil)).map { event in
            // An occurrence of a repeating event shares its identifier with the others.
            let id = "\(event.eventIdentifier ?? "")|\(event.startDate.timeIntervalSince1970)"
            read[id] = event
            let people = (event.attendees ?? []).filter { !$0.isCurrentUser }.compactMap(\.name)
            return PhoneEvent(
                id: id,
                title: event.title ?? "",
                start: event.startDate,
                end: event.endDate,
                allDay: event.isAllDay,
                calendar: event.calendar?.title ?? "",
                location: event.location ?? "",
                organiser: event.organizer.flatMap { $0.isCurrentUser ? nil : $0.name } ?? "",
                attendees: people
            )
        }
    }

    /// Every contact untype may see: names, numbers and e-mail addresses only.
    nonisolated func contacts() async throws -> [PhoneContact] {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined:
            throw AppError("untype has not asked to see the contacts yet. The user must start the agent with untype on the screen and allow it.")
        case .denied, .restricted:
            throw AppError("untype may not see the contacts. The user can allow it in the phone's Settings → Privacy & Security → Contacts → untype.")
        default:
            break
        }
        return try await Task.detached {
            let keys: [CNKeyDescriptor] = [
                CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                CNContactNicknameKey as CNKeyDescriptor, CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor
            ]
            var all: [PhoneContact] = []
            try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
                func label(_ raw: String?) -> String {
                    raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
                }
                let phones = contact.phoneNumbers.map { PhoneContact.Address(label: label($0.label), value: $0.value.stringValue, isPhone: true) }
                let mails = contact.emailAddresses.map { PhoneContact.Address(label: label($0.label), value: $0.value as String, isPhone: false) }
                all.append(PhoneContact(
                    id: contact.identifier,
                    name: CNContactFormatter.string(from: contact, style: .fullName) ?? "",
                    nickname: contact.nickname,
                    organisation: contact.organizationName,
                    addresses: phones + mails
                ))
            }
            return all
        }.value
    }

    /// Does it now when untype is on the screen; otherwise keeps it for the
    /// user's return and says so with a notification.
    func act(_ action: Action, title: String) async throws -> PhoneScreenOutcome {
        if UIApplication.shared.applicationState == .active {
            try await perform(action)
            DictationEngine.log.notice("phone screen: shown at once")
            return .shown
        }
        pending = action
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else {
            DictationEngine.log.notice("phone screen: kept for the return to untype (no notifications allowed)")
            return .waiting
        }
        let content = UNMutableNotificationContent()
        content.title = "untype"
        content.body = "Tap to open: \(title)"
        do {
            try await center.add(UNNotificationRequest(identifier: Self.notification, content: content, trigger: nil))
        } catch {
            DictationEngine.log.notice("phone screen: kept for the return to untype (the notification failed)")
            return .waiting
        }
        DictationEngine.log.notice("phone screen: kept behind a notification")
        return .notified
    }

    /// untype is on the screen again: what waited is done now.
    func resume() {
        guard let action = pending else { return }
        clear()
        Task {
            do {
                try await perform(action)
                DictationEngine.log.notice("phone screen: shown after the return to untype")
            } catch {
                DictationEngine.log.notice("phone screen: what waited could not be shown")
            }
        }
    }

    /// Nothing waits any more (the conversation ended).
    func clear() {
        pending = nil
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notification])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notification])
    }

    private func perform(_ action: Action) async throws {
        switch action {
        case .card(let id):
            do {
                card = Card(contact: try CNContactStore().unifiedContact(withIdentifier: id, keysToFetch: [CNContactViewController.descriptorForRequiredKeys()]))
            } catch {
                throw AppError("The contact's card could not be read.")
            }
        case .event(let id):
            guard let event = read[id] else {
                throw AppError("The event could not be read again: ask for the calendar once more.")
            }
            eventCard = EventCard(event: event, id: id)
        case .followed:
            followedShown = true
        case .url(let url):
            guard await UIApplication.shared.open(url) else {
                throw AppError(url.scheme == "msteams" ? "The phone could not open Microsoft Teams: it does not seem to be installed." : "The phone could not open it.")
            }
        }
    }
}

/// `PhoneScreen` as the core's tools see it.
struct PhoneScreenHost: PhoneHost {
    let screen: PhoneScreen

    func contacts() async throws -> [PhoneContact] {
        try await screen.contacts()
    }

    func show(contact: PhoneContact) async throws -> PhoneScreenOutcome {
        try await screen.act(.card(contact.id), title: "the card of \(contact.title)")
    }

    func open(_ url: URL, title: String) async throws -> PhoneScreenOutcome {
        try await screen.act(.url(url), title: title)
    }

    func events(from: Date, to: Date) async throws -> [PhoneEvent] {
        try await screen.events(from: from, to: to)
    }

    func show(event: PhoneEvent) async throws -> PhoneScreenOutcome {
        try await screen.act(.event(event.id), title: "the event “\(event.title)”")
    }

    func showFollowed() async throws -> PhoneScreenOutcome {
        try await screen.act(.followed, title: "the channels and sites you follow")
    }
}

/// An event as the Calendar app shows it, with its link to join.
struct EventCardView: UIViewControllerRepresentable {
    let event: EKEvent
    let done: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(done: done)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let card = EKEventViewController()
        card.event = event
        card.allowsEditing = false
        card.allowsCalendarPreview = false
        card.delegate = context.coordinator
        return UINavigationController(rootViewController: card)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, EKEventViewDelegate {
        let done: () -> Void

        init(done: @escaping () -> Void) {
            self.done = done
        }

        func eventViewController(_ controller: EKEventViewController, didCompleteWith action: EKEventViewAction) {
            done()
        }
    }
}

/// A contact's card as the Contacts app shows it, with its call and message buttons.
struct ContactCardView: UIViewControllerRepresentable {
    let contact: CNContact
    let done: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(done: done)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let card = CNContactViewController(for: contact)
        card.allowsEditing = false
        card.contactStore = CNContactStore()
        card.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: context.coordinator, action: #selector(Coordinator.finish))
        return UINavigationController(rootViewController: card)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject {
        let done: () -> Void

        init(done: @escaping () -> Void) {
            self.done = done
        }

        @objc func finish() {
            done()
        }
    }
}
