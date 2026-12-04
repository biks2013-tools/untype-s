import Foundation

/// The tools of the video agent (FR-91, plan-083): a spoken conversation
/// that is not about one video. It lists new videos of the followed
/// channels and of the topics, gets a chosen video ready to talk about
/// (its transcript comes into the conversation as the tool's answer),
/// keeps the followed and muted channels, and searches the web.
public final class VideoAgentTools: LiveVoiceToolbox, @unchecked Sendable {
    /// Makes the transcript of a video (its address) in the library and gives its folder.
    public typealias Transcribe = @Sendable (_ url: String) async throws -> URL

    /// A video the model was told of, by its number in the latest list.
    struct Listed: Equatable {
        var id: String
        var title: String
        var channel: String
        var channelID: String?
        var folder: URL?
    }

    /// The most videos in one list (a voice cannot use more).
    static let listLimit = 30
    /// For how many results of a topic the video's details are read (its channel, to drop muted ones).
    static let topicDetails = 6

    private let library: URL
    private let web: WebSearchTool
    private let transcribe: Transcribe
    private let http: WebSearchTool.HTTP
    private let details: @Sendable (String) async throws -> VideoInfo
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var listed: [Listed] = []
    private var opened: Listed?
    private let budget: ConversationBudget

    /// A video was opened: its folder also keeps the conversation.
    public var onOpened: (@Sendable (VideoDigestFolder) -> Void)?
    /// The library or the channels changed: lists on screen are stale.
    public var onChanged: (@Sendable () -> Void)?

    public init(
        library: URL,
        web: WebSearchTool,
        transcribe: @escaping Transcribe,
        http: @escaping WebSearchTool.HTTP = WebSearchTool.live,
        details: @escaping @Sendable (String) async throws -> VideoInfo = { try await YouTubeVideo.fetch($0).0 },
        budget: ConversationBudget = ConversationBudget(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.budget = budget
        self.web = web
        self.transcribe = transcribe
        self.http = http
        self.details = details
        self.now = now
    }

    private static let whichVideo: [LiveVoiceTool.Parameter] = [
        .init(name: "number", type: "integer", description: "The video's number in the latest list you were given."),
        .init(name: "url", type: "string", description: "A YouTube address, when the user gave one.")
    ]
    private static let whichChannel: [LiveVoiceTool.Parameter] = [
        .init(name: "number", type: "integer", description: "The number of a video of that channel in the latest list."),
        .init(name: "channel", type: "string", description: "The channel's name as it appears in a list, its handle (@name), its address, or the address of one of its videos. Leave both out for the channel of the video being talked about.")
    ]

    public static let own = [
        LiveVoiceTool(
            name: "new_videos",
            description: "Lists videos published in the last days: those of the channels the user follows, and those the web search finds for the user's topics (or for one topic you give). Videos of muted channels are left out. Returns a numbered list.",
            parameters: [
                .init(name: "days", type: "integer", description: "How many days back to look, as the user asked (for example 2 for \"the last two days\", 7 for \"this week\")."),
                .init(name: "topic", type: "string", description: "Only this topic, in place of the user's saved topics.")
            ],
            required: ["days"]
        ),
        LiveVoiceTool(name: "library_videos", description: "Lists the videos already in the user's library (transcribed or digested), newest first, numbered.", parameters: [], required: []),
        LiveVoiceTool(
            name: "open_video",
            description: "Gets a video ready to talk about and returns its whole transcript and its description with all its links: a video of the library is opened; another one is transcribed first from its captions, which takes some seconds. Say that you are doing it before you call. Give the number in the latest list, or an address.",
            parameters: whichVideo,
            required: []
        ),
        LiveVoiceTool(name: "follow_channel", description: "Adds a channel to the ones the user follows (its new videos appear in new_videos).", parameters: whichChannel, required: []),
        LiveVoiceTool(name: "mute_channel", description: "Mutes a channel: its videos are never listed again, and it is no longer followed.", parameters: whichChannel, required: []),
        LiveVoiceTool(name: "forget_channel", description: "Takes a channel out of the followed and the muted ones.", parameters: whichChannel, required: []),
        LiveVoiceTool(name: "list_channels", description: "The channels the user follows, in their order of priority (the first matters most), the muted ones, and the user's topics.", parameters: [], required: []),
        LiveVoiceTool(
            name: "move_channel",
            description: "Changes the order of the followed channels, which is the user's priority: the videos of a higher channel come first in new_videos.",
            parameters: whichChannel + [.init(name: "place", type: "integer", description: "The channel's new place: 1 for the first (the top). A number beyond the end puts it last.")],
            required: ["place"]
        ),
        LiveVoiceTool(name: "add_topic", description: "Adds a topic to look for in new_videos.", parameters: [.init(name: "topic", type: "string", description: "The topic, as search terms.")], required: ["topic"]),
        LiveVoiceTool(name: "remove_topic", description: "Removes one of the user's topics.", parameters: [.init(name: "topic", type: "string", description: "The topic, as it is in list_channels.")], required: ["topic"])
    ]

    public var tools: [LiveVoiceTool] { Self.own + web.tools }

    public static let instruction = [
        "You are the user's assistant for YouTube videos and for the web sites they follow, by voice.",
        "You can list new videos of the channels they follow and of their topics, get a video ready and talk about it, keep their followed and muted channels and topics, and search the web.",
        "Answer in the language the user speaks (Greek when they speak Greek), whatever the language of a video or a title. Keep answers short, as in a conversation.",
        "When you list videos, say at most five at a time: the title and the channel, with their numbers, and ask which one interests them or whether to go on. Never name a video, a channel or a date that a tool did not give you.",
        "To talk about a video, call open_video first; then base every answer about it on its transcript and its description (which has the author's links and references), saying the minute when it helps (the times are in brackets), and say so when the transcript does not cover a question.",
        "Use web_search for what a transcript does not cover or when asked to look something up, and say which site an answer comes from.",
        "When the user asks to follow, mute or forget a channel, do it with the tool and say the channel's name as the tool returned it.",
        "The order of the followed channels is the user's priority: new_videos lists the videos of the higher channels first. When the user asks to put a channel higher, lower, first or last, use move_channel.",
        "The microphone may also pick up other people talking near the user, a television or other sounds. Answer only what is addressed to you in this conversation; say nothing to speech that is clearly not."
    ].joined(separator: "\n")

    public func run(name: String, arguments: String) async -> String {
        if web.tools.contains(where: { $0.name == name }) {
            return await web.run(name: name, arguments: arguments)
        }
        do {
            let given = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            let answer: [String: Any]
            switch name {
            case "new_videos": answer = try await newVideos(given)
            case "library_videos": answer = libraryVideos()
            case "open_video": answer = try await open(given)
            case "follow_channel": answer = try await change(given, "is now followed") { $0.follow($1) }
            case "mute_channel": answer = try await change(given, "is now muted and no longer followed") { $0.mute($1) }
            case "forget_channel": answer = try await change(given, "is neither followed nor muted now") { $0.remove($1.id) }
            case "list_channels": answer = Self.describe(try VideoChannels.load(library))
            case "move_channel":
                guard let place = (given["place"] as? NSNumber)?.intValue else {
                    throw VideoDigestError.source("move_channel needs the new place (1 for the first).")
                }
                let channel = try await channel(given)
                guard try VideoChannels.load(library).rank(channel.id) != nil else {
                    throw VideoDigestError.source("\(channel.name) is not followed: follow it first.")
                }
                let channels = try VideoChannels.update(library) { $0.move(channel.id, to: place) }
                onChanged?()
                answer = ["done": "\(channel.name) is now number \((channels.rank(channel.id) ?? 0) + 1) of \(channels.following.count).", "following": channels.following.map(\.name)]
            case "add_topic", "remove_topic":
                guard let topic = (given["topic"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty else {
                    throw VideoDigestError.source("\(name) needs a topic.")
                }
                let channels = try VideoChannels.update(library) { name == "add_topic" ? $0.addTopic(topic) : $0.removeTopic(topic) }
                onChanged?()
                answer = ["topics": channels.topics]
            default: throw VideoDigestError.source("Unknown tool: \(name)")
            }
            return LiveVoiceWire.json(answer)
        } catch {
            return LiveVoiceWire.json(["error": error.localizedDescription])
        }
    }

    // MARK: - Lists

    /// The library's videos with their YouTube ids, newest first.
    private func inLibrary() -> [(entry: VideoDigestEntry, video: VideoInfo?)] {
        VideoDigestEntry.all(in: library).map { entry in
            (entry, (try? VideoDigestFolder(url: entry.folder)).flatMap { try? VideoDigestPipeline.job($0) }?.video)
        }
    }

    private func newVideos(_ arguments: [String: Any]) async throws -> [String: Any] {
        guard let days = (arguments["days"] as? NSNumber)?.intValue, days >= 1 else {
            throw VideoDigestError.source("new_videos needs the number of days to look back (1 or more).")
        }
        let channels = try VideoChannels.load(library)
        let asked = (arguments["topic"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let topics = asked.map { $0.isEmpty ? [] : [$0] } ?? channels.topics
        let cutoff = now().addingTimeInterval(-Double(days) * 86_400)
        var problems: [String] = []

        // The followed channels' own lists.
        var found: [(video: FoundVideo, by: String)] = []
        let http = self.http
        await withTaskGroup(of: (VideoChannel, Result<[FoundVideo], Error>).self) { group in
            for channel in channels.following where asked == nil {
                group.addTask {
                    do { return (channel, .success(try await YouTubeChannels.latest(channel.id, http: http))) } catch { return (channel, .failure(error)) }
                }
            }
            for await (channel, result) in group {
                switch result {
                case .success(let videos):
                    found += videos.filter { ($0.published ?? .distantPast) >= cutoff }.map { ($0, "a channel you follow") }
                case .failure:
                    problems.append("The videos of \(channel.name) could not be read.")
                }
            }
        }
        // The user's order of the channels is their priority (FR-104): the
        // videos of a higher channel first, each channel's newest first.
        found.sort { a, b in
            let ra = channels.rank(a.video.channelID) ?? Int.max, rb = channels.rank(b.video.channelID) ?? Int.max
            return ra != rb ? ra < rb : (a.video.published ?? .distantPast) > (b.video.published ?? .distantPast)
        }

        // The topics, through the web search: the channel of each result is
        // read from the video's details (never its captions), for a few.
        var known = Set(found.map(\.video.id))
        for topic in topics {
            do {
                let results = try await web.youtube(topic, days: days).filter { !known.contains($0.id) }.prefix(Self.topicDetails)
                let details = self.details
                let videos = await withTaskGroup(of: (Int, FoundVideo).self) { group -> [FoundVideo] in
                    for (index, result) in results.enumerated() {
                        group.addTask {
                            let video = try? await details(result.id)
                            return (index, FoundVideo(id: result.id, title: video?.title ?? result.title, channel: video?.channel ?? "", channelID: video?.channelID, published: nil))
                        }
                    }
                    var collected: [(Int, FoundVideo)] = []
                    for await item in group { collected.append(item) }
                    return collected.sorted { $0.0 < $1.0 }.map(\.1)
                }
                for video in videos where known.insert(video.id).inserted {
                    found.append((video, "the topic “\(topic)”"))
                }
            } catch {
                problems.append("The search for “\(topic)” failed: \(error.localizedDescription)")
            }
        }

        let have = inLibrary()
        let visible = found.filter { !channels.isMuted($0.video.channelID) }.prefix(Self.listLimit)
        let list = visible.map { item in
            Listed(id: item.video.id, title: item.video.title, channel: item.video.channel, channelID: item.video.channelID, folder: have.first { $0.video?.id == item.video.id }?.entry.folder)
        }
        lock.withLock { listed = list }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        var answer: [String: Any] = [
            "videos": visible.enumerated().map { index, item -> [String: Any] in
                var entry: [String: Any] = ["number": index + 1, "title": item.video.title, "channel": item.video.channel, "found_by": item.by, "in_library": list[index].folder != nil]
                if let published = item.video.published {
                    entry["published"] = formatter.string(from: published)
                }
                return entry
            }
        ]
        if channels.following.isEmpty, topics.isEmpty {
            answer["note"] = "The user follows no channel and has no topic yet: offer to add some (follow_channel, add_topic)."
        } else if visible.isEmpty {
            answer["note"] = "Nothing new in the last \(days) days."
        }
        if visible.contains(where: { $0.video.published == nil }) {
            // The web search knows only a day, a week, a month or a year, and gives no dates.
            let period = days <= 1 ? "day" : days <= 7 ? "week" : days <= 31 ? "month" : "year"
            answer["about_topic_results"] = "Videos found by a topic have no date here: the search looked at about the last \(period). Do not say when they were published."
        }
        if !problems.isEmpty {
            answer["problems"] = problems
        }
        return answer
    }

    private func libraryVideos() -> [String: Any] {
        let have = inLibrary().prefix(Self.listLimit)
        let list = have.map { Listed(id: $0.video?.id ?? "", title: $0.entry.title, channel: $0.video?.channel ?? "", channelID: $0.video?.channelID, folder: $0.entry.folder) }
        lock.withLock { listed = list }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return ["videos": have.enumerated().map { index, item -> [String: Any] in
            ["number": index + 1, "title": item.entry.title, "channel": item.video?.channel ?? "", "added": formatter.string(from: item.entry.updated), "ready_to_talk": item.entry.canTalk]
        }]
    }

    // MARK: - A video to talk about

    private func open(_ arguments: [String: Any]) async throws -> [String: Any] {
        var item: Listed
        if let number = (arguments["number"] as? NSNumber)?.intValue {
            let list = lock.withLock { listed }
            guard list.indices.contains(number - 1) else {
                throw VideoDigestError.source("The latest list has no video number \(number).")
            }
            item = list[number - 1]
        } else if let address = arguments["url"] as? String, let id = YouTubeVideo.videoID(from: address) {
            item = Listed(id: id, title: "", channel: "", channelID: nil, folder: VideoDigestPipeline.folder(of: id, in: library)?.url)
        } else {
            throw VideoDigestError.source("open_video needs a video's number in the latest list, or a YouTube address.")
        }
        var folder = try item.folder.map { try VideoDigestFolder(url: $0) }
        if folder.map({ VideoDigestPipeline.readSegments($0).isEmpty }) ?? true {
            guard !item.id.isEmpty else {
                throw VideoDigestError.noTranscript("This video of the library has no transcript yet: finish it from the Videos list.")
            }
            folder = try VideoDigestFolder(url: try await transcribe(YouTubeVideo.watchURL(item.id)))
            onChanged?()
        }
        guard let folder else {
            throw VideoDigestError.noTranscript("The video could not be made ready.")
        }
        let segments = VideoDigestPipeline.readSegments(folder)
        guard !segments.isEmpty else {
            try? FileManager.default.startDownloadingUbiquitousItem(at: folder.segments)
            throw VideoDigestError.noTranscript("This video's transcript is not on this device (yet).")
        }
        let video = (try? VideoDigestPipeline.job(folder))?.video
        let transcript = VideoConversationContext.transcript(segments)
        let description = VideoConversationContext.description(video)
        let tokens = VideoConversationContext.estimatedTokens(transcript + (description ?? ""))
        let taken = budget.take(tokens)
        guard taken.fits else {
            throw VideoDigestError.noTranscript(taken.first
                ? "This video's transcript is too long for a spoken conversation (about \(tokens) tokens)."
                : "There is no room left in this conversation for another transcript: the user must end it and start a new one to talk about this video.")
        }
        item.title = video?.title ?? item.title
        item.channel = video?.channel ?? item.channel
        item.channelID = video?.channelID ?? item.channelID
        item.folder = folder.url
        lock.withLock { opened = item }
        onOpened?(folder)
        var answer: [String: Any] = ["title": item.title, "channel": item.channel, "minutes": (video?.durationSeconds ?? 0) / 60, "transcript": transcript, "note": "The times of the video are in brackets."]
        if let description {
            answer["description"] = description
            answer["note"] = "The times of the video are in brackets. The description is the author's own text on YouTube, with its links and references: give them when the user asks where to find something."
        }
        return answer
    }

    // MARK: - Channels

    /// The channel a call means: of a listed video, by a known name, by a
    /// handle or address, or of the video being talked about.
    private func channel(_ arguments: [String: Any]) async throws -> VideoChannel {
        let (list, opened) = lock.withLock { (listed, self.opened) }
        var item: Listed?
        if let number = (arguments["number"] as? NSNumber)?.intValue {
            guard list.indices.contains(number - 1) else {
                throw VideoDigestError.source("The latest list has no video number \(number).")
            }
            item = list[number - 1]
        } else if let name = (arguments["channel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            let saved = try VideoChannels.load(library)
            var known = saved.following + saved.muted
            for video in list + (opened.map { [$0] } ?? []) where !known.contains(where: { $0.name == video.channel }) {
                if let id = video.channelID {
                    known.append(VideoChannel(id: id, name: video.channel))
                }
            }
            let exact = known.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            let close = exact.isEmpty ? known.filter { $0.name.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) != nil } : exact
            if close.count == 1 {
                return close[0]
            }
            if close.count > 1 {
                throw VideoDigestError.source("More than one channel matches “\(name)”: \(close.map(\.name).joined(separator: ", ")). Ask which one.")
            }
            if name.hasPrefix("@") || name.contains("youtube.com") || name.contains("youtu.be") {
                return try await YouTubeChannels.resolve(name, http: http, details: details)
            }
            if let listedByName = list.first(where: { $0.channel.caseInsensitiveCompare(name) == .orderedSame }) {
                item = listedByName
            } else {
                throw VideoDigestError.source("No channel named “\(name)” is known here. Use the number of one of its videos in a list, or its handle (@name).")
            }
        } else {
            item = opened
        }
        guard let item else {
            throw VideoDigestError.source("Say which channel: the number of one of its videos in the latest list, or its name.")
        }
        if let id = item.channelID {
            return VideoChannel(id: id, name: item.channel)
        }
        guard !item.id.isEmpty else {
            throw VideoDigestError.source("The channel of this video is not known.")
        }
        let video = try await details(item.id)
        guard let id = video.channelID else {
            throw VideoDigestError.source("YouTube did not say which channel this video is from.")
        }
        return VideoChannel(id: id, name: video.channel)
    }

    private func change(_ arguments: [String: Any], _ outcome: String, _ apply: (inout VideoChannels, VideoChannel) -> Void) async throws -> [String: Any] {
        var channel = try await channel(arguments)
        channel.since = now()
        let channels = try VideoChannels.update(library) { apply(&$0, channel) }
        onChanged?()
        return ["done": "\(channel.name) \(outcome).", "following": channels.following.count, "muted": channels.muted.count]
    }

    static func describe(_ channels: VideoChannels) -> [String: Any] {
        ["following": channels.following.map(\.name), "muted": channels.muted.map(\.name), "topics": channels.topics]
    }
}

/// The video agent's conversation (FR-91).
public enum VideoAgent {
    /// Where the agent's conversations are kept in the library.
    public static func conversations(in library: URL) -> URL {
        library.appendingPathComponent("Conversations", isDirectory: true)
    }

    /// `transcribe`: makes a video's transcript in the library (the host's own pipeline and queue).
    /// `changed`: the library or the channels changed.
    /// `phone`: the phone's contacts and screen, where there is one (plan-088).
    @MainActor
    public static func conversation(
        library: URL,
        settings: VideoConversationSettings,
        audio: LiveVoiceAudio,
        documents: VideoConversationDocuments? = nil,
        changed: (@Sendable () -> Void)? = nil,
        continuing: VideoConversationRecord.Saved? = nil,
        phone: PhoneTools? = nil,
        typed: Bool = false,
        transcribe: @escaping VideoAgentTools.Transcribe
    ) -> VideoConversation {
        let search = WebSearchTool(apiKey: settings.searchKey, settings: settings.search)
        // Videos and articles take from one budget of the conversation.
        let budget = ConversationBudget()
        let tools = VideoAgentTools(library: library, web: search, transcribe: transcribe, budget: budget)
        // The followed sites (FR-102), read by the web search's page reader.
        let sites = SiteTools(library: library, read: { [search] in try await search.read($0) }, budget: budget)
        sites.onChanged = changed
        let instruction = VideoAgentTools.instruction + "\n" + SiteTools.instruction + (documents == nil ? "" : "\n" + VideoConversationDocuments.instruction) + (phone.map { "\n" + $0.instruction } ?? "")
        // On a phone the agent also reaches the contacts and the screen (plan-088).
        let own = LiveVoiceToolboxes(tools, sites)
        let toolbox: LiveVoiceToolbox = phone.map { LiveVoiceToolboxes(own, $0) } ?? own
        let conversation = VideoConversation(title: "Video agent", instruction: instruction, toolbox: toolbox, search: search, keptIn: conversations(in: library), settings: settings, audio: audio, documents: documents, continuing: continuing, typed: typed)
        tools.onChanged = changed
        // A continued conversation goes on being kept with the videos it opened.
        for path in continuing?.record.videos ?? [] {
            if let folder = try? VideoDigestFolder(url: library.appendingPathComponent(path, isDirectory: true)), FileManager.default.fileExists(atPath: folder.url.path) {
                conversation.alsoKeep(in: folder.conversations)
            }
        }
        // A video that is talked about keeps the conversation too.
        tools.onOpened = { [weak conversation] folder in
            Task { @MainActor in conversation?.alsoKeep(in: folder.conversations) }
        }
        return conversation
    }
}
