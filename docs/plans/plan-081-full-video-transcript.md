# plan-081 — Full video transcript (FR-88)

Status: **built, not released** (2026-11-29): core, Mac window and command, iPhone Videos tab and share extension; 596 tests pass; tried on three real videos (design, "Full transcript"). Not yet in a Mac build or on the iPhone.

## Request (user, 2026-11-29)

In the macOS and iOS apps, a video can be turned into its **full transcript** as well as, or instead of, the digest (plan-080). Sometimes the full transcript is more useful. It may carry comments and be organized in sections so it reads more easily, but **nothing of the transcribed content may be missing**.

Decisions (user, 2026-11-29):

- **Punctuation with a check.** The model adds only punctuation, capitals, paragraphs and sections; the app compares every line's words with the transcript and keeps a line verbatim wherever a word is missing or changed.
- **Digest / Full transcript / Both** per request. An existing digest can be given its full transcript afterwards.

## Shape

```
segments (the transcript, as today)
   │  lines of about 30 s, numbered: L17 [12:05] (Speaker 2) words …
   ▼
VideoTranscriptEditor (UntypeCore)
   parts of at most ~12 000 characters (the answer is as long as the question; the call's output cap is 16 000 tokens)
   per part, the model answers JSON: {"lines":[{"id":17,"text":"Punctuated words."}, …],
                                      "paragraphs":[17, 21, …],            // lines that start a paragraph
                                      "sections":[{"line":17,"title":"…","note":"…"}]}
   checked in code, never trusted:
     - every line id of the part exactly once, in order; a missing, extra, duplicated or reordered id → that line verbatim
     - a line's words (letters and digits, case, accents and punctuation ignored) equal to the transcript's → else verbatim
     - an unreadable or truncated answer → the whole part verbatim (no error)
   each checked part saved to <stem>.full-transcript.parts/NN.json, so a stopped run resumes
   ▼
VideoFullTranscript (<stem>.full-transcript.json)
   sections [{title, note, start}] · paragraphs [{start, speaker, text, lines}] · counts of edited / verbatim lines
   invariant (asserted before writing): the document's words == the transcript's words
   ▼
VideoTranscriptDocument → <stem>.full-transcript.html (and .docx when "Also a Word document" is on)
```

- The transcript stays **in the language spoken**; only section titles and notes follow the request's language (translation would break the completeness check).
- Notes are the editor's: shown apart from the spoken text (a boxed "Note"), never mixed into it.
- `VideoDigestRequest.output` (`digest` / `transcript` / `both`); decoded as `digest` when absent, so existing `.video.json` files and queued iCloud requests keep working. Also in `VideoDigestInboxRequest`, the share extension's queue (`SharedVideoQueue`), the Mac window, the iPhone Videos tab and `untype video-digest --output digest|transcript|both`.
- Pipeline: digest analysis and screenshots only when the output includes the digest; the full transcript after them; the documents stage writes what was asked. `VideoDigestPipeline.add(.transcript, to:)` turns an existing folder into `both` and continues it (Mac and iPhone: an entry's "Make the full transcript").
- `VideoDigestEntry` gains the full transcript's page; an entry opens when it has either page.

## Steps

1. Core: models, `VideoTranscriptEditor` (prompt, parts, checks as pure static functions), document (HTML, DOCX), pipeline changes, request field. Tests: the checks with dropped, merged, reworded, duplicated and truncated answers; the invariant; decoding an old `.video.json` and an old inbox request.
2. Try it on real transcripts in the library (English automatic captions, Greek): share of lines kept as edited.
3. Mac: window picker, entries, CLI. iPhone: Videos tab picker, entries' action, share extension.
4. Docs: FR-88, project-design, register; untype studio lists the new page (separate repo, recorded as an open item).

## Not done here

- Translating the full transcript.
- An older Mac reading a newer iPhone's request ignores `output` and makes a digest.
