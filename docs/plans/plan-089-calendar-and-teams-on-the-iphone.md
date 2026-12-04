# Plan 089 — The agent on the iPhone reads the calendar and opens a Teams chat (FR-98)

**Asked** (user, 2026-12-01): can the agent look at the calendar and the conversations in Teams? Chosen: step 1 of three, what does not depend on the organisation: the calendar through iOS, and opening a Teams chat. Steps 2 and 3 (signing in to Microsoft; reading Teams chats and mail through Microsoft Graph) are not part of this plan.

## What iOS allows

- **The calendar: yes**, through EventKit, for every account set up in the phone's Calendar (Exchange / Microsoft 365, iCloud, Google). An account used only inside the Outlook app is not seen: it has to be added in Settings → Apps → Calendar → Calendar Accounts. iOS 17 asks for "full access" to read.
- **Teams chats: not readable** by another app. Teams opens at the chat with a person from an address: `msteams://teams.microsoft.com/l/chat/0/0?users=<e-mail>[&message=<text>]` (Microsoft's deep link to a chat, with the app's own scheme, so that a phone without Teams fails plainly instead of opening a web page).

## Changes

1. **Core, `PhoneTools.swift`:**
   - `PhoneEvent` (title, start, end, all day, calendar, place, organiser, attendees); `PhoneHost.events(from:to:)`, `show(event:)`.
   - `calendar_events(start: YYYY-MM-DD, days: 1…31)`: the events in order, numbered, times in the phone's time zone with the weekday; at most 40, at most 8 attendees named (the rest counted); `today` in every answer. `show_event(event)`: by its number in the latest list.
   - The instruction is now made per conversation (`PhoneTools.instruction`, an instance's): it says the day, the time and the time zone, so that the model turns "tomorrow" into a date, and forbids naming an event the tool did not give.
   - `open_conversation` takes `app: "teams"`: by the contact's e-mail address (one address: no question; more: the model asks which; none: said). `PhoneContacts.teams`.
   - `VideoConversation.summary`: a calendar answer is kept as "N events, D days from <date>", not its content.
2. **iPhone, `PhoneScreen.swift`:** `events` (EventKit, full access; title, times, calendar, place, organiser and attendees by name, without the user; never the notes), the occurrences last read are kept so that one of a repeating event can be shown; `EventCardView` (the system's event page, with its link to join); the calendar permission is asked with the others when the agent starts.
3. `ios/project.yml`: `NSCalendarsFullAccessUsageDescription`; build 20.

## What reaches the model and what is kept

The events of the days asked for go to the voice model: titles, times, places, organiser and attendee names. Notes (a meeting's body, dial-in numbers) are not read. The saved conversation keeps only how many events of which days were read; the log keeps the call's duration and size.

## Tests

`PhoneToolsTests`, 2 more (9): Teams addresses and the choice of the e-mail address; the calendar (the days asked of the host, order, times with weekday, attendee limit, all-day, empty days, a bad date, too many days, show by number, the saved summary). 681/681. iPhone Release build 20, installed.

## To check on the iPhone

1. Start the agent: iOS asks for the calendar (full access).
2. "What do I have tomorrow?", "and on Friday?", "this week": the events and times are those of the Calendar app.
3. "Show me the second one": the event's page is on the screen.
4. "Open my chat with <name> in Teams": Teams opens at that chat (the contact needs the work e-mail address).

Not checked off the device: all of the above; in particular that Teams accepts the `msteams://` address on this phone.

## Added the same day: the calendar of Teams (build 21)

**Reported** (user, build 20): the work calendar is in Teams and is not synchronised with the phone's Calendar, so `calendar_events` does not see it; "I want to open the calendar in Teams". **Done:** `open_teams_calendar` opens `msteams://teams.microsoft.com/l/entity/ef56c0de-36fc-4ef8-b417-3d82ba9d073c/calendar` (the id of Teams' built-in Calendar app), and the instruction tells the model that a calendar kept only in Teams or Outlook cannot be read and to open it instead. **Not known to work:** Microsoft documents `https://teams.microsoft.com/l/…` links and says of calendar links on mobile that they may not open the app's calendar (Tech Community thread "Cannot open Teams calendar with deeplink on mobile app", 2023: "by design"); whether the app's own scheme reaches the calendar on this iPhone is only known after a try. **Reading** the Teams calendar needs a Microsoft sign-in (Microsoft Graph): step 2, not built.

The device run of build 20 left no log: the recorder had stopped receiving after the app was reinstalled (it was filtering by process); it now runs without that filter.
