# Plan 090 — A written conversation with the agent on the iPhone (FR-101)

**Asked** (user, 2026-12-02): besides the voice chat, the user can have a text chat with the iOS agent.

## Approach

The written conversation runs on the **same connection, model, tools and saved file** as the spoken one (`LiveVoiceSession`, `VideoConversation`): the realtime services take typed text as a user turn. Nothing new to configure, the same tools (videos, web search, contacts, calendar, documents), and a conversation begun by voice can be continued in writing and the other way round (FR-95).

Not chosen: the model of Refine with its own tool loop. It would be a second agent beside the first, with its own instruction and tool wiring, for the same result.

## What the services take (checked against their documentation, then live)

- **OpenAI, Azure:** `conversation.item.create` with a `message` of `input_text`, then `response.create`. With `output_modalities: ["text"]` the answer comes as `response.output_text.delta` and nothing is spoken.
- **Gemini Live:** `clientContent` with one user turn and `turnComplete: true`. Its live models only speak (“the native audio models only support AUDIO”): the answer's words are read from the transcript of its speech, which is not played. It is charged as speech.

## Changes

1. **Core, `LiveVoice.swift`:** `LiveVoiceWire.openAIText`, `geminiText`; `openAISetup(…, textOnly:)`; `response.output_text.delta` read as the model's words; `Configuration.textOnly`; `LiveVoiceSession.send(text:)`. A message that cannot be sent closes the connection, so that its loss is told.
2. **Core, `VideoConversation.swift`:**
   - `typed` (given at the start), `send(_:)`, `busy`. A typed message waits for the connection and for the answer in progress (the services take one answer at a time); it can be sent in a spoken conversation too.
   - `VideoConversationContext.typed`: added to the instruction of a written conversation (the user reads and is not heard; plain text, no markdown; another app or a call does not end it).
   - `LiveVoiceNoAudio`: no microphone, no loudspeaker.
   - **A lost connection.** A written conversation has no sound to keep the app running, so iOS suspends untype in another app and the connection is lost. It then goes on in a new connection whose instruction carries what was said so far (`VideoConversationContext.earlier`, as in FR-95), with every provider; the message no answer had begun to is sent again. At most 8 times, and only after a connection that was set up (a refused key ends the conversation as before).
   - `busy` belongs to the connection in use: it is cleared when a new connection is set up, when the service refuses a request, and when the tools of a replaced connection finish. Losses are counted in a row (an answer that came whole starts the count again), so leaving and returning many times does not end the conversation.
   - **Gemini's two minutes.** Gemini closes a connection the client sent nothing on for 120 s (“Session closed due to client inactivity”, measured). A written Gemini conversation sends 100 ms of silence every 30 s (`keepAlive`), so that reading an answer does not cost the connection and the transcript opened on it.
   - `checkConnection()` (`LiveVoiceSession.check`): a ping; with no pong in 5 s the connection is closed as lost. The iPhone calls it when untype is on the screen again, since a suspended app's connection can die without a word.
   - The time to a written answer is counted from its first word (a spoken one from its first sound, as before).
3. **Core, `untype video-agent`:** `--text <message>` (repeatable: a written conversation from the command line), `--aloud` (the messages are typed in a spoken conversation) and `--lose-connection [--busy]` (breaks the connection after the first answer, or during the first message's tool call: trials).
4. **iPhone, `VideoTalkView.swift`:** Speak / Write above the start button (kept in `talk.typed`); Write starts with `LiveVoiceNoAudio`, without the microphone's checks (a call in progress, dictation, a meeting), the interruption handler, the idle timer and the “microphone taken” flag; a message field with Send under the turns of every conversation, spoken or written; Mute, Speak-on-demand and the level meter are hidden in a written one. On leaving the screen a written conversation asks iOS for its background time (about half a minute), enough for a tool's result and the answer on their way. Build 24.

## What is kept and logged

As in a spoken conversation: the turns in the conversation's file. The log has the length of a typed message, never its text.

## Tests

- `aTypedMessageIsAUserTurnTheModelAnswers`, `openAIAnswersInTextOnlyWhenTheConversationIsWritten`, `aWrittenConversationTellsTheModelSoAndKeepsWhatWasSaid`; 686/686.
- Live, from the Mac (`untype video-agent --text …`, 2026-12-02), each with OpenAI (`gpt-realtime-2.1`) and Gemini (`gemini-3.8-live`):
  - three messages answered in Greek, a web search made and used, the first message remembered;
  - `--lose-connection`: the message sent into the lost connection was answered on the new one, from what was said before;
  - `--lose-connection --busy`: after a loss during the web search the next messages were taken and answered (the search's own question was not: see Limits);
  - `--aloud`: typed messages in a spoken conversation were answered;
  - Gemini, idle for three minutes with the silence: the connection stayed (without it: closed at 120 s).

## Not checked

On the iPhone: the screen itself, the keyboard over the turns, leaving for another app and coming back (the loss of the connection there, not a made one). Azure, anywhere.

## Limits

- The services charge a written conversation at their realtime models' rates (text in and out with OpenAI and Azure; speech out with Gemini).
- After a lost connection the model has what was said, not what the tools returned: lists' numbers and opened transcripts are asked for again (as in FR-95).
- A typed message is not sent while an answer is being given: Send is off until it ends.
- A question whose tool was still running when the connection was lost is not asked again by untype (a tool may have opened another app or changed the followed channels; running it twice is worse): the user asks again.
