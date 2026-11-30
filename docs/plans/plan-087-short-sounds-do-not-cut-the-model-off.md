# Plan 087 — Short sounds do not cut the model off on the iPhone (FR-96)

**Asked** (user, 2026-11-30): "on the iPhone, when the agent speaks, it sometimes picks up a small noise that it takes for speech, so it stops to deal with it. Can we make a filter that cuts these out?"

## Why it happens

The service decides that the user started speaking (OpenAI: `semantic_vad`, which by default stops the answer, `interrupt_response`; Gemini: automatic activity detection, `interrupted`) and the app drops what it has queued (`VideoConversation.stopPlayback`). iOS's voice processing removes most of the model's voice from the microphone, but a click, a knock or a remainder of the voice can still start the detection. Nothing logged interruptions, so which of these it is was not known.

## Changes

1. `LiveVoiceBargeInGate` (core, pure): while guarding, 20 ms frames; silence of the same length is sent until 10 of the last 15 frames are at or above -40 dBFS RMS; then the frames held (up to 15) are sent and it stays open until guarding ends; not guarding, the input passes unchanged. A report per guarded stretch: short sounds held back, the loudest of them, after how long it opened.
2. `LiveVoicePhoneAudio`: guards while the model's voice plays and 300 ms after; voice processing's automatic gain off; `noiseReduction` from the route (built-in microphone: far field; otherwise near field); `onFilter` for the report.
3. OpenAI's noise filter: `LiveVoiceNoiseReduction`, `LiveVoiceAudio.noiseReduction` (default nil), `Configuration.noiseReduction`, `openAISetup(…, noiseReduction:)` writes `audio.input.noise_reduction = {type}` (OpenAI Realtime client-events reference, `session.update`). Sent only with provider `openai`: Azure is not known to accept it.
4. Log, numbers only: an interruption line, the filter's line, the count in the closing line.

Not done: Gemini's `startOfSpeechSensitivity` (whole session, would hurt quiet speech); the Mac (its own echo path, plan-082).

## Tests

`LiveVoiceBargeInGateTests` (5): unchanged when the model is silent (odd lengths too); short sounds held back and counted, report once; speech let through with its beginning, in uneven pieces; a quiet room; the noise filter in the session update only when asked. 672/672. iPhone Release build.

## To check on the iPhone

1. Talk with the loudspeaker; tap the table or click a pen while the model speaks: the answer goes on. Log: `video talk filter: N short sounds held back…`.
2. Interrupt it by speaking: it stops within about a quarter of a second and hears the first word.
3. If it still stops on noise, the log shows `interruption … cut off` with no sounds held back, or a loudest level well above -40 dBFS: raise the threshold or the 200 ms.
4. With OpenAI: the session starts (the noise filter is accepted). Speak quietly while it is silent: it still hears you (automatic gain off).
