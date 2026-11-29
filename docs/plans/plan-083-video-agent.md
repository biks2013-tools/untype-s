# plan-083 — The video agent, followed and muted channels (FR-91)

Status: **built, not released** (2026-11-29): core, `untype video-agent`, Mac window and sheet, iPhone screens (build 12). Checked with recorded requests through the Swift code with both models; nobody has talked to it yet.

## Request (user, 2026-11-29)

The agent should start on its own, not from one video: by voice, the user asks it to look at new videos published on YouTube, chooses one, has it transcribed and talks about it. A list of YouTube channels that are followed and of topics (mainly new publications about AI) is where the material comes from. The user can ask the agent to keep the channel of a video in the favourites, or to mute a channel so that no video of it comes any more, and can see the muted and the followed channels. Also: conversations stay in the video's folder, as part of the work done with the video (already so since FR-90; a way to read them in the app was missing).

Decisions (user, 2026-11-29): topics through the web search limited to youtube.com for now (a YouTube Data API key may come later if the results do not serve); on the iPhone the agent transcribes from the captions, and the full digest is asked of the Mac separately.

## What was tried first

- **A transcript as a tool's answer.** The instruction is fixed when a session starts, so a video chosen during it can only come in as a tool's answer. A transcript of 1 h 50 (131,511 characters; 31,395 tokens as Gemini counted it, 28,987 as OpenAI) went in that way with both models, and each answered a question about its last minute.
- **A slow tool.** Both sessions were still there after a tool that answered 75 s later, and both went on.
- **New videos of a channel:** `https://www.youtube.com/feeds/videos.xml?channel_id=UC…` gives the 15 latest, with dates, to anyone.
- **Topics:** the YouTube Data API refuses the existing Google key; Tavily with `include_domains: ["youtube.com"]` and `time_range` gives watch addresses and titles, without dates or channels.
- **A channel's id:** in the player response (`videoDetails.channelId`); for a handle, the canonical address of `youtube.com/@name` (other channels' ids appear in that page too).

## Shape

```
<library>/Channels.json          VideoChannels: following [{id, name, since}], muted [...], topics [String]
                                 read, changed and written whole on every change (two devices)
<library>/Conversations/         the agent's conversations; one that opens a video is also kept in that video's .conversations

VideoAgentTools (LiveVoiceToolbox; UntypeCore, both platforms)
   new_videos(days, topic?)      followed channels' feeds within the days + web search per topic (details of at most 6
                                 results per topic for the channel: never captions); muted channels left out; numbered, at most 30
   library_videos()              the library, numbered
   open_video(number | url)      a library video's transcript, or first VideoDigestPipeline.transcribe (captions only,
                                 no audio, no analysis; the folder is left to be resumed for its digest); the transcript
                                 is the tool's answer; refused when the conversation's transcripts would pass ~100 000 tokens
   follow_channel / mute_channel / forget_channel (number | channel | nothing = the open video's)
   list_channels, add_topic, remove_topic
   web_search, web_page          as in FR-90
VideoConversation                now takes any instruction and toolbox (the per-video one is a convenience over it)
```

- A channel is named by the number of one of its videos, by a name already known here (followed, muted, listed, open), or by a handle or address; a spoken name that matches nothing known is refused rather than guessed. The tool's answer says the exact name acted on.
- Muting removes the channel from the followed ones; following a muted one unmutes it.
- The host transcribes (`VideoDigestModel.transcribe`, `VideoDigestPhone.transcribe`): through the same model as the list, so the video shows as being made and nothing else starts meanwhile; refused while another video is being made. A video already in the library is not made twice.
- Mac: Video digest window → **Agent** (the conversation window on the agent) and **Channels…** (sheet: following, muted, topics; add by address, handle or a video's address). iPhone: Videos tab → Agent and Channels in the toolbar.
- Both: **Earlier conversations** in the conversation window or sheet, read-only.

## Not done

- Finishing a transcribed video's digest by voice (it is resumed from the list).
- A video without captions through the agent (its audio is transcribed from the list, on the Mac).
- Publication dates for topic results; a YouTube Data API key would give them and exact newest-first order.
- `toolCallCancellation` (Gemini) is ignored: a cancelled call's answer is still sent.

## Addition, 2026-11-29: channels from a text (FR-93)

Request (user): send untype texts that hold references to YouTube videos, so that channels are picked from them and join the followed ones. Built: design, "Channels from a text". Checked with a real note through `untype video-channels` on a scratch library: two videos and two channel addresses gave their two channels (2 references each), a removed video was counted as unread, another site's `v=` address was ignored, `--follow` wrote both and a second run showed them as followed. The Mac sheet's and the iPhone screen's text sections and the share path were compiled, not run.
