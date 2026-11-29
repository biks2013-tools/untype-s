# plan-082 — Talking about a video (FR-90)

Status: **step 1 released** in Mac build 100 (2026-11-29; the user talked to it and found it working). **Step 2 built** (2026-11-29, iPhone build 9): compiled and installed, not yet talked to on the iPhone. Step 3 open.

## Request (user, 2026-11-29)

After a video's digest or transcript is made, the user can start a spoken, real-time conversation about it, on the Mac and on the iPhone, with the speech-to-speech model they chose (Gemini Live or OpenAI Realtime), which has a web search tool. Next: a tool that gathers what the conversation found and writes a document from it.

Order agreed: (1) shared code and the Mac, (2) the iPhone, (3) the document tool.

## What was tried first (scratch pages, not in the repository)

- Anthropic has no speech-to-speech API (its documentation index has no voice entry). Gemini 3.8 Live and OpenAI gpt-realtime-2.1 both understood a spoken Greek question about an English transcript and answered in Greek.
- Both call tools during a voice session. A web search tool with a list of results, the content of the first ones and the content of another on request was tried with both: each called it on its own (OpenAI: two searches and a page request in one answer).
- Gemini accepts the API key in the `x-goog-api-key` header of the WebSocket request, so the app needs no token service. Its frames arrive as binary. It says `turnComplete` before the tool result is sent.
- Gemini session resumption: a second connection with the first one's handle remembered what was said (checked).
- OpenAI over a WebSocket leaves the playback to the client: on `input_audio_buffer.speech_started` the client stops it and sends `conversation.item.truncate` with the milliseconds heard.

## Shape

```
VideoConversation (@MainActor, UntypeCore, both platforms)
   instruction = how to talk + the whole transcript in lines of ~30 s ("[12:05] words"), from the segments
       refused above ~100 000 tokens (bytes / 3), said to the user; never cut
   LiveVoiceSession — one WebSocket; LiveVoiceWire encodes and decodes each service's messages (pure, tested)
       Gemini: BidiGenerateContent, setup with tools and sessionResumption; reconnects with the handle on goAway or a drop
       OpenAI: /v1/realtime?model=…, session.update (PCM 24 kHz both ways, semantic VAD, input transcription)
   WebSearchTool (Tavily: search, extract) — web_search(query), web_page(number | url)
       results / results with content / characters a page: settings, changeable while talking
       web_page only for addresses a search of this conversation listed
   LiveVoiceAudio (protocol): microphone → PCM16 24 kHz; play; interrupt → what was heard
       Mac: LiveVoiceMacAudio — own AVAudioEngine capture at 48 kHz (no Apple voice processing: it silences
            the dictation's capture, plan-065), MeetingEchoCanceller (plan-072) with what is played as the
            reference (LiveVoiceReferenceTimeline: exactly what plays and when), AVAudioPlayerNode at 24 kHz
       file: LiveVoiceFileAudio — a recorded question in place of the microphone, for checks
   turns (user / model / tool) → <stem>.conversations/<start>.json after every turn
```

- The user's dictation (hotkey down) mutes the conversation's microphone; the window's Mute does the same.
- Closing the window ends the conversation (no open microphone to a paid service).
- Nothing said or searched goes to the app's log: counts and times only.

## Steps

1. **Done.** Core, tests (8), `untype video-talk <folder> [--provider] [--audio-file --seconds]`, Mac window (button on each video with a transcript; model picker, Mute, the search's three numbers, the turns). Checked with a recorded Greek question through the Swift code, both models: heard, searched, answered, saved. The Mac's audio starts without error; **echo removal and interruption with a real voice are not checked** (the user's test, from the terminal first).
2. **Built.** iPhone: `LiveVoicePhoneAudio` (`AVAudioSession` play-and-record in voice-chat mode, loudspeaker by default, the engine's voice processing on: iOS removes the model's voice from the microphone; there is no second capture to protect as on the Mac). Settings → "Talking about a video": the voice model, its key (Google or OpenAI) and model names, the Tavily key, the search's three numbers; keys in the Keychain, nothing assumed. Videos tab: swipe a video with a transcript to the right → **Talk** opens the conversation sheet (model picker, Talk / End, Mute, the search's numbers, the turns). The conversation ends when the sheet is closed, when untype goes to the background, or when a call takes the microphone; it is refused during a call, a dictation or a meeting recording. Not checked: everything that needs a voice (echo, interruption, the loudspeaker's level).
3. A tool that writes a document from the conversation (the text model of the digest over the saved turns and the transcript; HTML and Word in the video's folder).

## Limits

- A transcript above about 100 000 tokens is refused (the 13 videos of the library on 2026-11-29 are estimated at 3 000 to 44 000 tokens, the longest being 1 h 50). A search-in-transcript tool would lift this.
- Gemini: reconnection is in the code and its mechanism was checked by hand; a real 15-minute session was not run. OpenAI: no reconnection; a closed session ends the conversation (it is saved).
- Each minute is charged by the provider; OpenAI's audio prices are several times Gemini's (design, "Talking about a video").
