# Plan 086 — Continue an earlier conversation; OpenAI's realtime models on Azure (FR-95)

**Asked** (user, 2026-11-30): "add, on the MacBook app and the iPhone app, the capability to resume a previous conversation; and the live models (GPT realtime) from Azure Foundry."

## 1. Continue an earlier conversation

Neither service keeps a conversation after its connection closes (Gemini's resume handle serves only reconnects within a live session; OpenAI has none), so the earlier conversation is given back to the model as text, the same way for all providers.

- `VideoConversation(…, continuing: VideoConversationRecord?, sameFile: Bool)`:
  - the instruction gets `VideoConversationContext.earlier(turns, started:, agent:, tokens:)` after it: "EARLIER IN THIS CONVERSATION", the date, "go on from there, do not greet again", then `User:` / `You:` / `(Tool)` lines (a tool line cut at 400 characters), the latest that fit in the room the instruction leaves under `tokenLimit` (100,000), saying when the oldest were left out;
  - for the video agent (its tools include `open_video`): the numbers of the old lists no longer hold and the transcripts are not there, so it lists again and opens a video before answering about it;
  - the turns are shown again, numbered anew (unique ids for the lists);
  - `sameFile`: `started` is the earlier one's, so the record is saved over the same `<start>.json`; documents go on from the highest `<start>-document-<n>` (`documentsWritten(in:stamp:)`), never written over.
- `VideoConversationRecord.videos`: for the agent, the videos it opened as paths from the library; `VideoAgent.conversation(…, continuing:)` keeps the continued conversation with them again (`alsoKeep`). Older records without it still read.
- A copy of an agent's conversation read in a video's window (a record with `videos`) goes on in a **new** file of that video, so the agent's copies are not made to differ.
- UI: Mac conversation window, reading a conversation: **Continue** (default) and **New conversation**; iPhone talk sheet: **Continue** and **New**. `untype video-talk --continue <file>`.

## 2. Azure (Microsoft Foundry) realtime

Source: Microsoft Learn, "Use the GPT Realtime API via WebSockets" and the preview→GA migration guide (read 2026-11-30, pages updated 2026-11-24):

- URL `wss://<resource>.openai.azure.com/openai/v1/realtime?model=<deployment name>`, no `api-version`;
- header `api-key: <key>` (Entra: `Authorization: Bearer`, not used here);
- the GA session and event shape is OpenAI's (`session.type = realtime`, `audio.input.transcription.model`, `response.output_audio.delta`, …), so `LiveVoiceWire.openAISetup` / `openAIEvents` serve both.

Changes:

- `LiveVoiceProvider.azure` ("Azure OpenAI Realtime", short "Azure"), `speaksOpenAI` for every place that chose the OpenAI wire with `== .openai` (truncation of an interrupted answer included).
- `LiveVoiceWire.azureURL(endpoint:deployment:)`: https or wss, host (and port) kept, any path dropped; anything else is a configuration error.
- `LiveVoiceSession.Configuration.endpoint`; a wrong address ends the session at once with the reason; a refused handshake says why (`refused`: 401/403 key, 404 no such deployment).
- Settings, none with a default and none borrowed from Refine's `AZURE_OPENAI_*` (realtime models often live in another region/resource): `UNTYPE_VIDEO_TALK_AZURE_ENDPOINT`, `…_DEPLOYMENT`, `…_TRANSCRIPTION_DEPLOYMENT`, `…_API_KEY`. iPhone: the same four in Settings → Talking about a video (the key in the Keychain).

## Also

`LLMSetup` and `LLMConnectionCheck` (`LLMFailureNotice.swift`, PR #1) read the Mac's `UntypeUISettings`; they are now inside `#if os(macOS)`, which makes the iPhone app build again.

## Tests

`VideoConversationContinueTests` (8): same file and history in the instruction, renumbered turns, new file on request; the room of the history; document numbering; old records; Azure URL; Azure settings (no fallback to the chat key); refusal messages; a wrong address ends the session. 667/667.

## To check

1. Mac: a video's earlier conversation → Continue; ask "what did we say about …?"; the record file is the same, the new turns appended.
2. Agent: continue a conversation that opened a video; the copy in the video's folder has the new turns.
3. iPhone: the same from the talk sheet.
4. Azure: set the four settings, choose "Azure OpenAI Realtime", Talk. If the session update is refused, try `server_vad` (the docs show only that in the GA shape).
