# plan-084 — A document from a conversation (FR-92)

Status: **built, not released** (2026-11-29): core, Mac window, iPhone sheet (build 13), both command lines. Written twice from recorded conversations (the agent with OpenAI, one video with Gemini); nobody has asked for one by voice in the apps yet. This is step 3 of plan-082.

## Request (user, 2026-11-29)

A further tool for the voice model: it gathers the information of the conversation the user has with the model and makes a document from it.

## Shape

```
voice model ── write_document(focus, language, title?) ──▶ VideoConversation.writeDocument
   material: the turns so far (user, model, tool lines)
             the web pages read in the conversation (kept from the web tools' answers: address, title, content)
             the transcripts of the video(s) it is kept with (the one it is about; those the agent opened),
               up to 150 000 characters in all; a longer one is left out and the document says so
   VideoConversationDocumentWriter — the text model of the digests (Refine's), one call, JSON:
       {title, summary, sections:[{title, points:[{text, video?, time?, source?}]}], open_questions}
   checked in code, never trusted:
       a time stays only with a video that was given with its transcript and within its length
       a source stays only when it is the address of a page read in the conversation
       a point with a wrong time or source stays, unmarked; empty points and sections go; no content → refused
   VideoConversationDocumentPage → <start>-document-<n>.html (and .docx when "Also a Word document" is on)
       beside the conversation's record, in every folder that keeps it (the video's .conversations; the agent's Conversations)
   answer to the voice model: title and section titles, which it tells the user
```

- The voice model writes nothing itself: it says what the document should cover and in which language. It is told so in the tool's description and in a line of the instruction, present only when a text model is set.
- The page marks each point with the minute of the video (a link to that second) or the web page it rests on, lists the sources, and ends with who wrote it from what, and that the wording is the model's.
- Mac: the written document opens in the browser; the conversation window lists the folder's documents ("Documents"). iPhone: it opens in a sheet with Share; the same menu.
- `untype video-talk … --llm-provider … --llm-model …` and `untype video-agent` offer the tool too.

## Checked

- Agent, OpenAI Realtime, recorded English requests (library, open a video, a web search, "write a document … in Greek"): 5 sections from 14 turns, 1 video, 5 pages; 14 time links, 4 source links; HTML and Word in the library's `Conversations` and in the video's folder; 35 s.
- One video, Gemini Live, one recorded request: 7 sections, 21 time links; 36 s.
- The first document's text was read and one of its times compared with the transcript (it fell on the right line); the second was not read. No person has reviewed a document.

## Not done

- A document from an earlier, saved conversation (only from the one in progress).
- Images in the document (the digest's screenshots).
- Parts for material beyond the writer's size: a transcript over the limit is left out instead.
