# plan-085 — When a language model step does not run (FR-94)

Status: **built, not released** (2026-11-30). `swift build`, 657/657 tests (37 new). Run by the user from a debug build (`.build/debug/untype ui`) with the Azure key still broken: the overlay notice and the spaces fix work, `focused_input.ok=true`. Not run yet: the notification (a debug build is not an app bundle), the Settings rows, the warm-session restart after a key change.

## Request (user, 2026-11-29/30)

Report: with Translate on, the dictation came back in the same language. Diagnosis: Azure OpenAI answered `HTTP 401` ("Access denied due to invalid subscription key") on every refine and translate since 2026-11-24 (5 turns); untype delivered the text as spoken and told nobody. The only trace was a History row with the provider's raw JSON, in a window that was closed.

The user's choices: **P1** tell it where the user looks, **P3** a wrong language model setting must not stop dictation, with the message "*openai is not set up correctly*", and **P2** a Check button in Settings. Done before the key is fixed, so the broken key is the live test.

## What was wrong

1. **Silent fail-open.** `VoiceAgentProtocolController` logs `<step> operator failed: …` and goes on with the text as it stood. The UI surfaced it only as a raw History row (`shouldSurfaceDiagnosticInTimeline`); no overlay notice, no notification. The latency log records the turn as `delivered_to_focused_input` (`translate_ms: 0` is the only sign).
2. **The provider picker could stop push-to-talk.** Settings listed `LLMProvider.allCases`, five of which have no client (`openai`, `ollama`, `litellm`, `openai-compat`, `azure-ai-inference`). With the language model on, choosing one made `LLMRefinerFactory.make` throw, so `UntypeRuntimeFactory.makeForUI` threw and no session started; the alert said "untype can't transcribe — Setup needed in Settings". A missing key for the chosen provider did the same (the resolver throws).
3. **A new key reached the next turn late.** Saving keys did not restart the warm session, so the first turn after fixing a key still used the old one.
4. **The model in Settings is not always what runs.** For `azure-openai` the primary model's deployment is `AZURE_OPENAI_DEPLOYMENT` when it is set (`ConfigResolver.swift`), not the Model field; nothing showed it.

## Shape

```
LLMRefinementError.http(status:body:)      the HTTP status is kept (401 and 404 need different advice)
        │
VoiceAgentProtocolController.processSection
   each step that fails, or is on with no model ──▶ LLMOperatorFailure(steps, llm: LLMIdentity, cause)
   merged per model and cause (refine + translate failing alike = one), sent once after the steps
   via ProtocolControllerDiagnostics.llmFailure; the warning line is still written
        │
TranscriptionSessionEvent.llmFailure / runSelectionHotkey(llmFailure:)
        │
UntypeUIModel.handleLLMFailure ── ProviderAccountAlert.make(for:setupProblem:)
   History row (plain words) now · notification now when the user must fix something (throttled)
   overlay notice at the END of the turn (finishTurnOverlay): shown during processing,
   the stop completion's hideAfterDelay() would cut it after 1.2 s
```

| Cause | Overlay (second line) | Notification |
|---|---|---|
| 401 / 403 | `Azure OpenAI key rejected (HTTP 401)` | yes |
| 404 | `Azure OpenAI deployment gpt-4.1 not found` / `<P> model <m> not found` | yes |
| 429 | `<P> rate limit or quota reached` | no |
| other 4xx / 5xx | `<P> refused the request (HTTP n)` / `<P> error (HTTP n)` | no |
| timeout / network / unreadable answer | `<P> did not answer in time` / `No connection to <P>` / `Unexpected answer from <P>` | no |
| step on, model left out (P3) | `openai is not set up correctly` | yes (same key as the start alert) |
| step on, language model off | `Language model is off` | no |

First line: `Not translated`, `Not refined`, `Not refined or translated`, `No answer`. The History row says what happened, that the text was delivered as spoken, and what to fix (which key, where). The provider's raw answer stays in the event log only.

**P3.** `LLMSetup.sessionConfig(settings:resolve:)` resolves the session and makes the LLM clients (no request). On failure it tries each slot alone (primary, alternative, second alternative) with the others left out; each slot that still fails is left out (`--no-refine`, empty `--alt-llm-*` / `--alt2-llm-*`; the last value of a flag wins) and becomes an `LLMSetupProblem`. Nothing left out, or still failing: the original error is thrown (not a language model problem). Used by the hotkey session start and Push-to-Act. `UntypeUIModel.llmSetupChanged` alerts once per new problem ("openai is not set up correctly · Refine, translate and Ask are off"), not at every warm restart; each turn that needs the model says it again. The picker offers only `LLMProvider.isImplemented` providers, plus the current value marked "(not available)" when it is set to another.

**P2.** Settings → Language Models, each slot: **Connection — Check** (`LLMConnectionCheck.run`: the slot alone, the primary even while "Use a language model" is off, one request with the text "OK"), the result in a line (`Works · azure-openai/gpt-4.1 · 0.6 s`, `Azure OpenAI key rejected (HTTP 401)`, `openai is not set up correctly: …`) and what to do under it. Primary on `azure-openai`: **Deployment in use** when it differs from the Model field (`gpt-4.1 (from AZURE_OPENAI_DEPLOYMENT)`), worked out without a request. Saving keys clears the results and restarts an idle warm session (not during a turn; one follows it anyway).

## Found while testing it (2026-11-30)

- **The overlay showed only "Not translated".** The plain notice drew only its headline; `noticeDetail` was drawn only on the "meeting saved" card. The pill now has a second, smaller line for the detail (headline one line, detail one line, the room the headline alone had).
- **The "missing spaces" of the same turn.** iTerm2 reports the cells nothing was written to as U+0000, and Claude Code's renderer moves the cursor over the spaces between words instead of writing them: an Accessibility read of the user's screen showed `Το␀overlay␀είναι␀έτοιμο` (236 NULs, against 2 501 spaces). untype read the prompt with NULs for spaces: as many characters as it had typed (35/35) but other "words" (`sameWords` splits on whitespace; NUL is not whitespace), so the turn was taken for one the user had edited (plan-071) and the prompt was erased and retyped; with the translation failing, the retyped text was the read one, and the terminal dropped the NULs: glued words. With a translation that works, the model's text has real spaces, which hid it. `TerminalPromptParser.spacesForEmptyCells` turns NULs into spaces before the prompt box is parsed (every terminal prompt read goes through `box(in:)`: the turn's anchor, the read back at release, the rewrite, Push-to-Act), and `WindowTextCollector.ownText` does the same for the Window text operator. 5 tests; all fail with the fix removed.

## Push-to-talk and focused-input delivery

Unchanged: hotkey listening, the gate (`HotkeySessionControl.open/close`), the recording and finalizing overlay, the release flow and delivery. Changed: the stop completion ends with `finishTurnOverlay()` (the notice, or `hideAfterDelay()` as before); the press clears a notice left from an earlier turn; the session start resolves through `LLMSetup` (the same arguments when nothing is wrong), so a broken language model no longer keeps the session from starting.

## Checked

- 32 tests in `LLMFailureNoticeTests`: classification by status and kind; the reported case word for word; the provider's raw answer never in the overlay or History; headlines; the 404 wording on Azure and elsewhere; passing problems without a notification; P3 left out with the user's wording, the same throttle key at the start and per turn; the controller reports once per model and cause, names the alternative when it was used, reports a step with no model, reports nothing when the steps ran; the picker; `isImplemented` against the factory and the resolver for all ten providers; P3 with an unsupported provider, a missing key, a broken alternative only, and a non-LLM error thrown as it is; Check works / key rejected / LLM switched off / unsupported provider / empty slot / another slot's mistake; the deployment in use.
- Mutation: P3 giving up at the first failure fails 3 tests; the controller never reporting fails 4.
- The 620 earlier tests pass. One of them (`protocolControllerWarningsAreFailOpenWhenRefinerIsMissing`) caught a regression on the way: the missing-model closure captured `[weak self]` and also mutated a local array, and `self` was nil inside it (the plain `[weak self]` closure it replaced worked). The closures run only within the method, so they now hold `self` strongly.
- Live, by hand (2026-11-29): `curl` to the endpoint with the stored key answers 401 for both deployment names, so the cause is the key, not the model.
- Debug build, by the user (2026-11-30), Translate on, push-to-talk into a Claude Code prompt in iTerm2, key still broken. 22:32, before the two fixes above: translate failed (401), `language model step not run: key_rejected (azure-openai/gpt-4.1)`, the overlay said only "Not translated", the turn was wrongly "edited in the field", retyped (`field-text-retyped`) and glued. 22:42, after them: the same failure reported, the overlay in two lines, no "edited" turn, delivered `live-typed` with its spaces, `focused_input.ok=true`.

## To check in the app (with the Azure key still broken)

1. Translate on, push-to-talk into a text field: the text arrives as spoken, then the overlay shows "Not translated / Azure OpenAI key rejected (HTTP 401)" for 6 s; History has the plain row; one macOS notification; `focused_input.ok=true` in the latency log.
2. A second turn within 30 s: overlay and History again, no second notification.
3. Settings → Language Models → Check: "Azure OpenAI key rejected (HTTP 401)" and the advice; "Deployment in use: gpt-4.1 (from AZURE_OPENAI_DEPLOYMENT)" (the Model field says gpt-5.4).
4. Provider list: no `openai`, `ollama`, `litellm`, `openai-compat`, `azure-ai-inference`.
5. P3: choose `anthropic` as the provider while untype has no `ANTHROPIC_API_KEY`: dictation still works, the overlay says "anthropic is not set up correctly / Refine, translate and Ask are off", and a Translate turn says "Not translated / anthropic is not set up correctly". Switch back to `azure-openai` afterwards.
6. Fix the key in Edit Keys: Check says Works, and the next turn is translated (the warm session was restarted).

## Not done

- `openai` (direct) still has no client; the transport exists (`ProviderConfig.openAICompatible`, used by `deepseek`), so it would be a resolver change. Not asked for.
- The latency log still records a turn whose translation failed as delivered; an `operator_failures` field was proposed (P4) and not asked for.
