import Foundation
import Testing
@testable import UntypeCore

// FR-91, plan-083: the video agent, followed and muted channels. Every
// channel, video and address here is made up.

private let alpha = VideoChannel(id: "UCaaaaaaaaaaaaaaaaaaaaaa", name: "Alpha Talks", since: Date(timeIntervalSince1970: 0))
private let beta = VideoChannel(id: "UCbbbbbbbbbbbbbbbbbbbbbb", name: "Beta Lab", since: Date(timeIntervalSince1970: 0))

private func object(_ json: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

private func library() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("untype-agent-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func followingMutingAndTopicsKeepEachChannelInOnePlace() throws {
    var channels = VideoChannels()
    channels.follow(alpha)
    channels.follow(alpha)
    channels.follow(beta)
    #expect(channels.following.map(\.name) == ["Alpha Talks", "Beta Lab"])
    // Muting takes it out of the followed ones; following it again unmutes it.
    channels.mute(alpha)
    #expect(channels.following == [beta])
    #expect(channels.isMuted(alpha.id))
    #expect(!channels.isMuted(nil))
    channels.follow(alpha)
    #expect(channels.muted.isEmpty)
    channels.remove(beta.id)
    #expect(channels.following == [alpha])
    channels.addTopic(" AI agents ")
    channels.addTopic("ai AGENTS")
    channels.addTopic("")
    #expect(channels.topics == ["AI agents"])
    channels.removeTopic("AI Agents")
    #expect(channels.topics.isEmpty)

    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(try VideoChannels.load(folder) == VideoChannels())
    try VideoChannels.update(folder) { $0.follow(alpha) }
    let written = try VideoChannels.update(folder) { $0.mute(beta) }
    #expect(try VideoChannels.load(folder) == written)
    #expect(written.following == [alpha])
    #expect(written.muted == [beta])
}

private let feed = """
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">
 <title>Alpha Talks</title>
 <entry>
  <id>yt:video:aaaaaaaaaa1</id><yt:videoId>aaaaaaaaaa1</yt:videoId><yt:channelId>UCaaaaaaaaaaaaaaaaaaaaaa</yt:channelId>
  <title>Older &amp; wiser</title>
  <author><name>Alpha Talks</name></author>
  <published>2026-11-01T10:00:00+00:00</published>
 </entry>
 <entry>
  <id>yt:video:aaaaaaaaaa2</id><yt:videoId>aaaaaaaaaa2</yt:videoId><yt:channelId>UCaaaaaaaaaaaaaaaaaaaaaa</yt:channelId>
  <title>The newest one</title>
  <author><name>Alpha Talks</name></author>
  <published>2026-11-28T10:00:00+00:00</published>
 </entry>
</feed>
"""

@Test func aChannelsFeedGivesItsVideosNewestFirst() {
    let videos = YouTubeChannels.parseFeed(Data(feed.utf8))
    #expect(videos.map(\.id) == ["aaaaaaaaaa2", "aaaaaaaaaa1"])
    #expect(videos[1].title == "Older & wiser")
    #expect(videos[0].channel == "Alpha Talks")
    #expect(videos[0].channelID == alpha.id)
    #expect(videos[0].published == ISO8601DateFormatter().date(from: "2026-11-28T10:00:00Z"))
    #expect(YouTubeChannels.parseFeed(Data("not a feed".utf8)).isEmpty)
}

@Test func aChannelIsFoundFromItsPageByTheCanonicalAddress() async throws {
    // Another channel's id comes first in the page: the canonical address is the page's own.
    let page = #"<html>{"channelId":"UCzzzzzzzzzzzzzzzzzzzzzz"}<link rel="canonical" href="https://www.youtube.com/channel/UCbbbbbbbbbbbbbbbbbbbbbb"><meta property="og:title" content="Beta &amp; Lab"></html>"#
    #expect(YouTubeChannels.channel(inPage: page) .map { [$0.id, $0.name] } == [beta.id, "Beta & Lab"])
    #expect(YouTubeChannels.channel(inPage: "<html></html>") == nil)

    let http: WebSearchTool.HTTP = { request in
        #expect(request.url?.absoluteString == "https://www.youtube.com/@betalab")
        return (Data(page.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    #expect(try await YouTubeChannels.resolve("https://www.youtube.com/@betalab", http: http).id == beta.id)
    #expect(try await YouTubeChannels.resolve("@betalab", http: http).id == beta.id)
    let fromVideo = try await YouTubeChannels.resolve("https://youtu.be/aaaaaaaaaa1", http: http) { id in
        VideoInfo(id: id, url: "", title: "", channel: "Alpha Talks", durationSeconds: 0, description: "", chapters: [], thumbnailURL: "", channelID: alpha.id)
    }
    #expect(fromVideo.name == "Alpha Talks")
    await #expect(throws: VideoDigestError.self) { try await YouTubeChannels.resolve("some words", http: http) }
}

/// A made-up YouTube and web search: the feed above for Alpha Talks, two
/// topic results (one of Beta Lab), and the videos' details.
private func utc() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func tools(_ folder: URL, feed: String = feed, calendar: Calendar = utc(), transcribed: @escaping @Sendable (String) -> Void = { _ in }) throws -> VideoAgentTools {
    let http: WebSearchTool.HTTP = { request in
        let address = request.url!.absoluteString
        let body: Data
        if address.contains("feeds/videos.xml") {
            body = Data(feed.utf8)
        } else if address.hasSuffix("/search") {
            body = try JSONSerialization.data(withJSONObject: ["results": [
                ["url": "https://www.youtube.com/watch?v=bbbbbbbbbb1", "title": "Agents at work - YouTube"],
                ["url": "https://www.youtube.com/watch?v=aaaaaaaaaa2", "title": "The newest one - YouTube"],
                ["url": "https://www.youtube.com/@betalab", "title": "A channel page"],
                ["url": "https://www.youtube.com/watch?v=cccccccccc1", "title": "Somebody else - YouTube"]
            ]])
        } else {
            body = Data("{}".utf8)
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    let web = WebSearchTool(apiKey: "k", settings: try WebSearchSettings(results: 5, contents: 0, characters: 1_000), http: http)
    return VideoAgentTools(
        library: folder,
        web: web,
        transcribe: { url in
            transcribed(url)
            // What the pipeline leaves: a folder with the video's state and its transcript.
            let made = try VideoDigestFolder.create(in: folder, title: "The newest one", start: Date(timeIntervalSince1970: 1_795_000_000))
            let video = VideoInfo(id: "aaaaaaaaaa2", url: url, title: "The newest one", channel: "Alpha Talks", durationSeconds: 600, description: "", chapters: [], thumbnailURL: "", channelID: alpha.id)
            let job = VideoDigestJob(request: VideoDigestRequest(url: url, language: nil, docx: false, output: .digest), video: video, source: .captions, stage: .transcribed, error: nil, device: "mac", started: Date(), updated: Date())
            try VideoDigestInbox.encoder.encode(job).write(to: made.job)
            let segment = MeetingSegment(startMs: 65_000, endMs: 69_000, side: .call, speaker: nil, language: "en", text: "the newest words")
            try (String(decoding: try JSONEncoder().encode(segment), as: UTF8.self) + "\n").write(to: made.segments, atomically: true, encoding: .utf8)
            return made.url
        },
        http: http,
        details: { id in
            let channel = id.hasPrefix("b") ? beta : id.hasPrefix("a") ? alpha : VideoChannel(id: "UCcccccccccccccccccccccc", name: "Gamma")
            return VideoInfo(id: id, url: "", title: "Title of \(id)", channel: channel.name, durationSeconds: 600, description: "", chapters: [], thumbnailURL: "", channelID: channel.id)
        },
        now: { ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z")! },
        calendar: calendar
    )
}

@Test func newVideosComeFromFollowedChannelsAndTopicsWithoutMutedOnes() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let agent = try tools(folder)

    // Nothing followed, no topic: said, with what to do.
    let empty = object(await agent.run(name: "new_videos", arguments: #"{"days":7}"#))
    #expect((empty["videos"] as? [Any])?.isEmpty == true)
    #expect((empty["note"] as? String)?.contains("follows no channel") == true)
    #expect(object(await agent.run(name: "new_videos", arguments: "{}"))["error"] != nil)

    try VideoChannels.update(folder) { $0.follow(alpha); $0.addTopic("agents") }
    let week = object(await agent.run(name: "new_videos", arguments: #"{"days":7}"#))["videos"] as? [[String: Any]] ?? []
    // The channel's video of the last week first; the same video found again by the topic is not repeated;
    // the older one of the feed is too old; the channel page among the search results is no video.
    #expect(week.map { $0["title"] as? String } == ["The newest one", "Title of bbbbbbbbbb1", "Title of cccccccccc1"])
    #expect(week.map { $0["channel"] as? String } == ["Alpha Talks", "Beta Lab", "Gamma"])
    #expect(week[0]["published"] as? String == "2026-11-28 (yesterday)")
    #expect(week[0]["url"] as? String == "https://www.youtube.com/watch?v=aaaaaaaaaa2")
    #expect(week[1]["found"] as? String == "2026-11-29 (today)")
    #expect(week[1]["found_by"] as? String == "the topic “agents”")

    // Muting by the number of a listed video: named back, gone from the next list.
    let muted = object(await agent.run(name: "mute_channel", arguments: #"{"number":2}"#))
    #expect(muted["done"] as? String == "Beta Lab is now muted and no longer followed.")
    // What was given is not given again (FR-108): of sixty days, only the older video is left, with the next number.
    let sixty = object(await agent.run(name: "new_videos", arguments: #"{"days":60}"#))
    let after = sixty["videos"] as? [[String: Any]] ?? []
    #expect(after.map { $0["title"] as? String } == ["Older & wiser"])
    #expect(after.first?["number"] as? Int == 4)
    #expect((sixty["left_out"] as? String)?.hasPrefix("1 of these days") == true)

    // By name, and by nothing at all when no video is open.
    #expect(object(await agent.run(name: "follow_channel", arguments: #"{"channel":"gamma"}"#))["done"] as? String == "Gamma is now followed.")
    #expect(object(await agent.run(name: "forget_channel", arguments: #"{"channel":"Beta"}"#))["done"] as? String == "Beta Lab is neither followed nor muted now.")
    #expect(object(await agent.run(name: "mute_channel", arguments: "{}"))["error"] != nil)
    #expect(object(await agent.run(name: "mute_channel", arguments: #"{"channel":"Nobody"}"#))["error"] != nil)
    let lists = object(await agent.run(name: "list_channels", arguments: "{}"))
    #expect(lists["following"] as? [String] == ["Alpha Talks", "Gamma"])
    #expect(lists["muted"] as? [String] == [])
    #expect(object(await agent.run(name: "remove_topic", arguments: #"{"topic":"AGENTS"}"#))["topics"] as? [String] == [])
    // One topic asked for: the followed channels are not listed with it.
    let topic = object(await agent.run(name: "new_videos", arguments: #"{"days":7,"topic":"robots"}"#))["videos"] as? [[String: Any]] ?? []
    #expect(topic.allSatisfy { ($0["found_by"] as? String) == "the topic “robots”" })
}

@Test func openingAVideoTranscribesItOnceAndBringsItsTranscript() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let asked = Asked()
    let agent = try tools(folder) { asked.add($0) }
    let opened = Asked()
    agent.onOpened = { opened.add($0.url.lastPathComponent) }
    try VideoChannels.update(folder) { $0.follow(alpha) }
    _ = await agent.run(name: "new_videos", arguments: #"{"days":7}"#)

    let first = object(await agent.run(name: "open_video", arguments: #"{"number":1}"#))
    #expect(first["title"] as? String == "The newest one")
    #expect(first["transcript"] as? String == "[1:05] the newest words")
    #expect(asked.all == ["https://www.youtube.com/watch?v=aaaaaaaaaa2"])
    #expect(opened.all.count == 1)

    // Its channel is the one meant when none is named.
    #expect(object(await agent.run(name: "mute_channel", arguments: "{}"))["done"] as? String == "Alpha Talks is now muted and no longer followed.")

    // It is in the library now: listed there, opened by address, not transcribed again.
    let have = object(await agent.run(name: "library_videos", arguments: "{}"))["videos"] as? [[String: Any]] ?? []
    #expect(have.map { $0["title"] as? String } == ["The newest one"])
    #expect(have[0]["ready_to_talk"] as? Bool == true)
    #expect(object(await agent.run(name: "open_video", arguments: #"{"url":"https://youtu.be/aaaaaaaaaa2"}"#))["transcript"] != nil)
    #expect(asked.all.count == 1)
    #expect(object(await agent.run(name: "open_video", arguments: #"{"number":7}"#))["error"] != nil)
    #expect(object(await agent.run(name: "open_video", arguments: "{}"))["error"] != nil)
    // The web search is among the agent's tools.
    #expect(agent.tools.map(\.name).contains("web_search"))
    #expect(Set(agent.tools.map(\.name)).count == agent.tools.count)
}

@Test func aVideoTheAgentOpenedHasAPageWithItsTranscriptAndConversations() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let agent = try tools(folder) { _ in }
    try VideoChannels.update(folder) { $0.follow(alpha) }
    _ = await agent.run(name: "new_videos", arguments: #"{"days":7}"#)
    _ = await agent.run(name: "open_video", arguments: #"{"number":1}"#)

    let entries = VideoDigestEntry.all(in: folder)
    #expect(entries.count == 1)
    let entry = try #require(entries.first)
    // Only transcribed: nothing to open until now, no failure to resume.
    #expect(entry.page == nil)
    #expect(entry.transcriptOnly)

    // A conversation about it, kept beside it.
    let video = try VideoDigestFolder(url: entry.folder)
    try FileManager.default.createDirectory(at: video.conversations, withIntermediateDirectories: true)
    let record = VideoConversationRecord(provider: .openai, model: "a-model", started: Date(timeIntervalSince1970: 1_000), turns: [
        VideoConversationTurn(id: 1, role: .user, text: "What is <new> here?", at: Date()),
        VideoConversationTurn(id: 2, role: .tool, text: "{\"secret\":\"tool answer\"}", at: Date()),
        VideoConversationTurn(id: 3, role: .model, text: "The newest words.", at: Date())
    ])
    try VideoDigestInbox.encoder.encode(record).write(to: video.conversations.appendingPathComponent("talk.json"))
    try Data("<html></html>".utf8).write(to: video.conversations.appendingPathComponent("A summary.html"))

    let file = try VideoTranscriptPage.write(for: entry.folder)
    #expect(file.lastPathComponent.hasSuffix(".transcript.html"))
    let page = try String(contentsOf: file, encoding: .utf8)
    #expect(page.contains("The newest one"))
    #expect(page.contains("the newest words"))
    #expect(page.contains("watch?v=aaaaaaaaaa2&amp;t=65s"))
    #expect(page.contains("What is &lt;new&gt; here?"))
    #expect(!page.contains("tool answer"))
    #expect(page.contains("href=\"\(video.conversations.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)/A%20summary.html\""))
    // On the iPhone the documents are only named.
    let named = try String(contentsOf: VideoTranscriptPage.write(for: entry.folder, linkDocuments: false), encoding: .utf8)
    #expect(named.contains("<li>A summary.html</li>"))
    // The new page is not taken for a digest or a full transcript.
    #expect(VideoDigestEntry.all(in: folder).first?.transcriptOnly == true)
}

@Test func transcriptLinesAreJoinedIntoParagraphsOfAboutAMinute() {
    let lines = [0, 20, 59, 61, 130].map { MeetingSegment(startMs: $0 * 1000, endMs: $0 * 1000 + 900, side: .call, speaker: nil, language: "en", text: "w\($0)") }
    let paragraphs = VideoTranscriptPage.paragraphs(lines)
    #expect(paragraphs.map(\.start) == [0, 61, 130])
    #expect(paragraphs[0].text == "w0 w20 w59")
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

@MainActor @Test func theAgentsAnswersAreShownShort() {
    #expect(VideoConversation.summary(of: #"{"videos":[{"number":1,"title":"The newest one","channel":"Alpha Talks"}],"note":"Nothing else."}"#) == "1. The newest one — Alpha Talks\nNothing else.")
    #expect(VideoConversation.summary(of: #"{"title":"The newest one","transcript":"[1:05] words"}"#) == "The newest one [transcript: 12 characters]")
    #expect(VideoConversation.summary(of: #"{"done":"Beta Lab is now muted and no longer followed.","following":1,"muted":1}"#) == "Beta Lab is now muted and no longer followed.")
    #expect(VideoConversation.summary(of: #"{"following":["Alpha Talks"],"muted":[],"topics":["agents"]}"#) == "following: Alpha Talks\nmuted: none\ntopics: agents")
}

@Test func aVideosChannelIdIsKeptAndOldFoldersReadWithoutIt() throws {
    let old = #"{"id":"aaaaaaaaaa1","url":"u","title":"t","channel":"Alpha Talks","durationSeconds":1,"description":"","chapters":[],"thumbnailURL":""}"#
    #expect(try JSONDecoder().decode(VideoInfo.self, from: Data(old.utf8)).channelID == nil)
    let player = #"{"playabilityStatus":{"status":"OK"},"videoDetails":{"title":"t","author":"Alpha Talks","channelId":"UCaaaaaaaaaaaaaaaaaaaaaa","lengthSeconds":"60"}}"#
    #expect(try YouTubeVideo.parsePlayer(Data(player.utf8), id: "aaaaaaaaaa1").0.channelID == alpha.id)
}

// FR-93: channels from a text with YouTube links.

private let newsletter = """
This week: https://www.youtube.com/watch?v=aaaaaaaaaa1&t=30s and the follow-up (https://youtu.be/aaaaaaaaaa2).
Also a short, https://www.youtube.com/shorts/bbbbbbbbbb1, the same one again https://youtu.be/aaaaaaaaaa1,
one that is gone https://www.youtube.com/watch?v=xxxxxxxxxx1, and two channels worth a look:
https://www.youtube.com/@betalab. and https://youtube.com/channel/UCcccccccccccccccccccccc
Write to someone@example.com or see https://example.com/watch?v=notyoutube1 for more.
"""

@Test func aTextsVideosAndChannelsAreFoundEachOnce() {
    let references = YouTubeChannels.references(in: newsletter)
    // Only YouTube's own addresses: another site's `v=` is not a video.
    #expect(references.videos == ["aaaaaaaaaa1", "aaaaaaaaaa2", "bbbbbbbbbb1", "xxxxxxxxxx1"])
    #expect(references.channels == ["@betalab", "channel/UCcccccccccccccccccccccc"])
    #expect(YouTubeChannels.references(in: "nothing here, not even @someone").isEmpty)
}

@Test func theChannelsOfATextComeMostMentionedFirstWithWhatCouldNotBeRead() async {
    let http: WebSearchTool.HTTP = { request in
        let path = request.url!.path
        let id = path.hasPrefix("/@") ? beta.id : "UCcccccccccccccccccccccc"
        let page = "<link rel=\"canonical\" href=\"https://www.youtube.com/channel/\(id)\"><meta property=\"og:title\" content=\"\(path.hasPrefix("/@") ? "Beta Lab" : "Gamma")\">"
        return (Data(page.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    let found = await YouTubeChannels.channels(mentionedIn: newsletter, http: http) { id in
        guard id.hasPrefix("a") || id.hasPrefix("b") else {
            throw VideoDigestError.source("gone")
        }
        let channel = id.hasPrefix("a") ? alpha : beta
        return VideoInfo(id: id, url: "", title: "", channel: channel.name, durationSeconds: 0, description: "", chapters: [], thumbnailURL: "", channelID: channel.id)
    }
    // Two videos of Alpha, a short and the page of Beta, the page of Gamma; the removed video unread.
    #expect(found.channels.map(\.channel.name) == ["Alpha Talks", "Beta Lab", "Gamma"])
    #expect(found.channels.map(\.mentions) == [2, 2, 1])
    #expect(found.unread == 1)
    #expect(found.skipped == 0)

    let many = (0..<45).map { "https://youtu.be/a\(String(format: "%010d", $0))" }.joined(separator: " ")
    let capped = await YouTubeChannels.channels(mentionedIn: many, http: http) { id in
        VideoInfo(id: id, url: "", title: "", channel: alpha.name, durationSeconds: 0, description: "", chapters: [], thumbnailURL: "", channelID: alpha.id)
    }
    #expect(capped.channels.map(\.mentions) == [40])
    #expect(capped.skipped == 5)
}

@MainActor @Test func foundChannelsAreChosenUnlessAlreadyFollowedOrMuted() throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    try VideoChannels.update(folder) { $0.follow(alpha); $0.mute(beta) }
    let model = VideoChannelsModel(library: folder)
    #expect(model.standing(alpha) == .following)
    #expect(model.standing(beta) == .muted)
    #expect(model.standing(VideoChannel(id: "UCcccccccccccccccccccccc", name: "Gamma")) == .new)
}

// The order of the followed channels is the user's priority (FR-104).
@Test func theFollowedChannelsKeepTheOrderTheUserGives() async throws {
    var channels = VideoChannels()
    let gamma = VideoChannel(id: "UCcccccccccccccccccccccc", name: "Gamma")
    [alpha, beta, gamma].forEach { channels.follow($0) }
    channels.move(gamma.id, to: 1)
    #expect(channels.following.map(\.name) == ["Gamma", "Alpha Talks", "Beta Lab"])
    channels.move(gamma.id, to: 99)
    #expect(channels.following.map(\.name) == ["Alpha Talks", "Beta Lab", "Gamma"])
    // As a list moves its rows: the first two after the third.
    channels.move(fromOffsets: IndexSet([0, 1]), toOffset: 3)
    #expect(channels.following.map(\.name) == ["Gamma", "Alpha Talks", "Beta Lab"])
    #expect(channels.rank(beta.id) == 2)
    #expect(channels.rank("UCnobody") == nil)

    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    let agent = try tools(folder)
    try VideoChannels.update(folder) { saved in [alpha, beta, gamma].forEach { saved.follow($0) } }
    let moved = object(await agent.run(name: "move_channel", arguments: #"{"channel":"Gamma","place":1}"#))
    #expect(moved["done"] as? String == "Gamma is now number 1 of 3.")
    #expect(object(await agent.run(name: "list_channels", arguments: "{}"))["following"] as? [String] == ["Gamma", "Alpha Talks", "Beta Lab"])
    #expect(object(await agent.run(name: "move_channel", arguments: #"{"channel":"Gamma"}"#))["error"] != nil)
    try VideoChannels.update(folder) { $0.mute(beta) }
    #expect((object(await agent.run(name: "move_channel", arguments: #"{"channel":"Beta Lab","place":1}"#))["error"] as? String)?.contains("not followed") == true)
}


// FR-108: the history of the videos the agent found.

private func entry(_ id: String, _ title: String, _ published: String) -> String {
    """
     <entry>
      <id>yt:video:\(id)</id><yt:videoId>\(id)</yt:videoId><yt:channelId>UCaaaaaaaaaaaaaaaaaaaaaa</yt:channelId>
      <title>\(title)</title>
      <author><name>Alpha Talks</name></author>
      <published>\(published)</published>
     </entry>
    """
}

@Test func eachCallGivesTheNextVideosAndNoneTwiceEvenInANewConversation() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    try VideoChannels.update(folder) { $0.follow(alpha) }
    let seven = "<feed>" + (1...7).map { entry("aaaaaaaaa0\($0)", "Talk \($0)", "2026-11-28T1\($0):00:00+00:00") }.joined() + "</feed>"
    let agent = try tools(folder, feed: seven)

    let first = object(await agent.run(name: "new_videos", arguments: #"{"days":3}"#))
    let firstVideos = first["videos"] as? [[String: Any]] ?? []
    #expect(firstVideos.map { $0["title"] as? String } == ["Talk 7", "Talk 6", "Talk 5", "Talk 4", "Talk 3"])
    #expect(firstVideos.map { $0["number"] as? Int } == [1, 2, 3, 4, 5])
    #expect(firstVideos[0]["url"] as? String == "https://www.youtube.com/watch?v=aaaaaaaaa07")
    #expect((first["more"] as? String)?.hasPrefix("2 more wait") == true)
    // Found and kept, but only the five that were given count as given.
    let kept = try VideoHistory.load(folder)
    #expect(kept.videos.count == 7)
    #expect(kept.videos.filter { $0.presented != nil }.count == 5)

    let second = object(await agent.run(name: "new_videos", arguments: #"{"days":3}"#))
    let secondVideos = second["videos"] as? [[String: Any]] ?? []
    #expect(secondVideos.map { $0["title"] as? String } == ["Talk 2", "Talk 1"])
    #expect(secondVideos.map { $0["number"] as? Int } == [6, 7])
    #expect(second["more"] == nil)
    // A number of the first list still means its video.
    #expect((object(await agent.run(name: "mute_channel", arguments: #"{"number":1}"#))["done"] as? String)?.hasPrefix("Alpha Talks") == true)
    try VideoChannels.update(folder) { $0.follow(alpha) }

    // Another conversation, later: nothing is given again.
    let later = object(await try tools(folder, feed: seven).run(name: "new_videos", arguments: #"{"days":3}"#))
    #expect((later["videos"] as? [Any])?.isEmpty == true)
    #expect((later["note"] as? String)?.contains("not been given already") == true)
}

@Test func theVideosOfADayFollowTheUsersCalendarAndIncludeTheOnesGivenBefore() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    try VideoChannels.update(folder) { $0.follow(alpha) }
    var athens = Calendar(identifier: .gregorian)
    athens.timeZone = TimeZone(identifier: "Europe/Athens")!
    // Half past midnight and half past eleven at night in Athens, an hour apart; now is 14:00 there on the 29th.
    let feed = "<feed>" + entry("aaaaaaaaa01", "After midnight", "2026-11-28T22:30:00+00:00") + entry("aaaaaaaaa02", "Before midnight", "2026-11-28T21:30:00+00:00") + "</feed>"
    let agent = try tools(folder, feed: feed, calendar: athens)

    let today = object(await agent.run(name: "videos_of_day", arguments: #"{"days_ago":0}"#))
    let todays = today["videos"] as? [[String: Any]] ?? []
    #expect(today["day"] as? String == "2026-11-29 (today)")
    #expect(todays.map { $0["title"] as? String } == ["After midnight"])
    #expect(todays.first?["published"] as? String == "2026-11-29 (today)")
    #expect(todays.first?["presented_before"] as? Bool == false)

    // new_videos gives only the one not given yet.
    let new = object(await agent.run(name: "new_videos", arguments: #"{"days":2}"#))["videos"] as? [[String: Any]] ?? []
    #expect(new.map { $0["title"] as? String } == ["Before midnight"])

    // Asked by day, both are there again, marked as given before.
    let again = object(await agent.run(name: "videos_of_day", arguments: #"{"days_ago":0}"#))["videos"] as? [[String: Any]] ?? []
    #expect(again.first?["presented_before"] as? Bool == true)
    let yesterday = object(await agent.run(name: "videos_of_day", arguments: #"{"days_ago":1}"#))
    #expect((yesterday["videos"] as? [[String: Any]] ?? []).map { $0["title"] as? String } == ["Before midnight"])
    #expect(yesterday["total_of_the_day"] as? Int == 1)
    let before = object(await agent.run(name: "videos_of_day", arguments: #"{"days_ago":2}"#))
    #expect((before["note"] as? String) == "No video of that day is known.")
    #expect(object(await agent.run(name: "videos_of_day", arguments: "{}"))["error"] != nil)
}

@Test func aHistoryThatICloudHasNotBroughtYetIsNotReadAsEmpty() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    try VideoChannels.update(folder) { $0.follow(alpha) }
    try Data().write(to: folder.appendingPathComponent(".VideoHistory.json.icloud"))
    let answer = object(await try tools(folder).run(name: "new_videos", arguments: #"{"days":7}"#))
    #expect((answer["error"] as? String)?.contains("not on this device yet") == true)
    #expect(!FileManager.default.fileExists(atPath: VideoHistory.file(in: folder).path))
}

@Test func aVideoThatWasOpenedIsKeptAsTalkedAbout() async throws {
    let folder = try library()
    defer { try? FileManager.default.removeItem(at: folder) }
    try VideoChannels.update(folder) { $0.follow(alpha) }
    let agent = try tools(folder)
    _ = await agent.run(name: "new_videos", arguments: #"{"days":7}"#)
    let opened = object(await agent.run(name: "open_video", arguments: #"{"number":1}"#))
    #expect(opened["url"] as? String == "https://www.youtube.com/watch?v=aaaaaaaaaa2")
    #expect(opened["talked_about_before"] == nil)
    #expect(try VideoHistory.load(folder)["aaaaaaaaaa2"]?.opened != nil)
    let day = object(await agent.run(name: "videos_of_day", arguments: #"{"days_ago":1}"#))["videos"] as? [[String: Any]] ?? []
    #expect(day.first?["talked_about"] as? String == "today")
    #expect((object(await agent.run(name: "open_video", arguments: #"{"number":1}"#))["talked_about_before"] as? String)?.hasPrefix("2026-11-29 (today)") == true)
}

@MainActor @Test func aListOfVideosIsShownWithEachVideosAddress() {
    #expect(VideoConversation.summary(of: #"{"videos":[{"number":1,"title":"Talk","channel":"Alpha Talks","url":"https://www.youtube.com/watch?v=aaaaaaaaa01"}],"more":"2 more wait."}"#) == "1. Talk — Alpha Talks\n   https://www.youtube.com/watch?v=aaaaaaaaa01\n2 more wait.")
}
