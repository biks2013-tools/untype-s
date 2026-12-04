# Plan 088 — The agent on the iPhone goes on in the background, finds contacts and opens conversations (FR-97)

**Asked** (user, 2026-12-01): (1) the sound of a spoken conversation on the iPhone works in the background too; (2) the agent looks in the contacts and brings a contact on the screen; (3) the agent brings the conversation with a contact on the screen, in Messages and in WhatsApp; (4) a notification for what is asked while untype is not on the screen.

## What iOS allows

- **Reading messages: no.** No app can read the Messages app's or WhatsApp's conversations, on the phone or from iCloud (end-to-end encrypted, no interface). The agent says so and offers to open the conversation.
- **Sending: no.** An app can open Messages (`sms:`) or WhatsApp (`https://wa.me/<international digits>`) at a conversation, with a text in the box; the user sends.
- **A conversation is opened by a number** (or, in Messages, an e-mail address): one held under another address, or a group, is not reached; Messages then shows a new, empty conversation.
- **Only the app in front may show something or open another app.** What the agent is asked for while untype is in the background waits: a notification says so, and it is done when the user taps it or returns to untype.
- **Audio in the background** needs `UIBackgroundModes: audio` (there since the meetings) and an active audio session: the conversation's voice-chat session is one.

## Changes

1. **Background.** `VideoTalkView` no longer ends the conversation when the scene goes to the background (both the agent and a video's conversation). It still ends on End, when the sheet closes, and when a call or another app takes the microphone (the audio session's interruption).
2. **Core, `PhoneTools.swift`** (pure, tested):
   - `PhoneContact` (id, name, nickname, organisation, addresses: phone numbers then e-mail addresses), `PhoneHost` (the contacts, show a card, open an address), `PhoneScreenOutcome` (shown / notified / waiting).
   - `PhoneContacts.find`: every word of the name asked for must begin a word of the contact's name, nickname or organisation, compared by sound: accents and case dropped, Greek letters and Latin spellings brought to one key (ου/ou → u, η/ι/υ/ει/οι/y → i, χ/ch → h, φ/ph → f, γγ/γκ/ng → g, c → k, double letters once). Whole-word matches first; at most 8 in an answer.
   - `PhoneContacts.messages` / `whatsApp`: the addresses. WhatsApp needs the country's code: a number stored with `+` or `00` has it; for another the tool refuses and tells the model to ask the user and give `country_code`. No country is ever assumed.
   - `PhoneTools` (`find_contacts`, `show_contact`, `open_conversation` with `app`, `address`, `country_code`, `text`): a contact is named by its number in the latest list, an address by its position, so no phone number is in a tool call. More than one number: the model must ask which. The answer says whether the thing is on the screen or waits.
   - `LiveVoiceToolboxes` joins two toolboxes; `VideoAgent.conversation(…, phone:)` adds the tools and their instruction (nil on the Mac: nothing changes there).
   - `VideoConversation.summary`: a contact search is kept in the saved conversation as names only.
3. **iPhone, `PhoneScreen.swift`:** reads the contacts (names, nickname, organisation, numbers, e-mail addresses; nothing else is asked of iOS); `act` does it at once when the app is active, otherwise keeps it and posts a notification (or only keeps it when notifications are not allowed); `resume` when the scene is active again; `ContactCardView` (the system's card, with its call and message buttons). Both permissions are asked when the agent starts, with untype in front; a tool never asks (iOS shows no question for an app in the background).
4. `ios/project.yml`: `NSContactsUsageDescription`; build 19.

Only the agent has these tools, not a conversation about one video.

## What reaches the model and what is kept

The contacts found for a name (name, organisation, numbers, e-mail addresses) go to the voice model as the tool's answer. The saved conversation keeps the names found and what was opened, not numbers or addresses; a message the user dictated for the box is kept as the tool call's argument. The log has no names: only what happened (shown at once, behind a notification, after the return).

## Tests

`PhoneToolsTests` (7): names across Greek and Latin spelling; WhatsApp addresses and the refusal without a country code; Messages addresses; find, show and open, with the outcome said; the only number chosen, what is missing said; names only in the saved turn; two toolboxes. 679/679. iPhone Release build 19, installed.

## To check on the iPhone

1. Videos → Agent → Talk: iOS asks for the contacts and for notifications (once).
2. "Find <a name>": it says who it found; "show me the card": the card is on the screen.
3. "Open my conversation with <name> in Messages" (then WhatsApp): the app opens there; the agent goes on hearing and answering.
4. From the other app: "show me <another name>'s card": it says a notification waits; tapping it opens untype with the card.
5. A name stored in Greek asked for in Latin letters, and the reverse.
6. Lock the screen while it speaks: the answer goes on.

Not checked off the device: all of the above.
