# Plan 091: followed sites, the followed list on the screen, a video's description (FR-102)

**Date:** 2026-12-04. **Status:** implemented; iPhone build 25 installed; not checked on the device.

## Request

The agent manages the list of channels, shows it, changes it, adds a channel (also from a video); follows web sites (for example Anthropic's) for new articles and talks about them; when it opens a YouTube video it also reads the whole description with all its links and references.

## What already existed

`follow_channel`, `mute_channel`, `forget_channel`, `list_channels`, `add_topic`, `remove_topic`; `follow_channel` already took a video's number in a list, a video's address or the open video. The iPhone had a Channels sheet in Videos.

## Steps (done)

1. `Sources/UntypeCore/SiteWatch.swift`: `SiteArticle`, `WatchedSite`, `WatchedSites` (`<library>/Sites.json`, separate from `Channels.json` because Mac build 106 writes that whole), `SiteReader` (feed discovery, RSS/Atom parsing, the page's article links, an article's title and date), `SiteTools` (the five tools).
2. `WebSearchTool.read(_:)`: Tavily extract for one chosen page.
3. `VideoAgent.conversation`: `LiveVoiceToolboxes(tools, sites)`, `SiteTools.instruction`; the agent's instruction and `earlier(...)` mention articles.
4. `VideoConversationContext.description` in `open_video` and `instruction(for:)`.
5. `PhoneTools` `show_followed` → `PhoneHost.showFollowed` → `PhoneScreen.followedShown` → `ChannelsView` sheet in `VideoTalkView`; Sites section in `ChannelsView`; `VideoChannelsModel` loads and changes the sites; reload on `.untypeFollowedChanged`.
6. Tests: `SiteWatchTests` (page without feed, feed, Atom, JavaScript page, the agent's tools, merge, description); two expectations updated.

## Trials (2026-12-04, from the Mac, `untype video-agent --text`)

- OpenAI: follow anthropic.com/news (no feed: read by its page, 11 articles with dates of 16 links), openai.com/news and a personal blog with an Atom feed (feeds); new articles of 7 days listed across the three; the first read and summed up.
- Gemini: a video opened by address, the description's links and references named (Colab, GitHub, nanoGPT, papers); a channel followed by another video's address; channels and sites listed.

## Not checked

The iPhone: `show_followed` bringing the sheet over the conversation, following and removing sites by hand, the agent's change shown in the open sheet. Azure.

## Limits

- Checked on demand only; no background monitoring or notification.
- A site drawn by JavaScript with no feed cannot be followed (the error asks for the feed).
- A page-read site has dates only where its articles give them; up to 8 new article pages read per check.
- Reading an article uses the Tavily key of the web search.
- The Mac's Channels sheet shows no sites; the Mac app is not rebuilt.
