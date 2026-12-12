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

    /// The most videos of the library in one list (a voice cannot use more).
    static let listLimit = 30
    /// How many found videos one call gives: what the user is told at a time,
    /// so that what a list gave is what the user was given (FR-108).
    static let pageSize = 5
    /// For how many results of a topic the video's details are read (its channel, to drop muted ones).
    static let topicDetails = 6

    private let library: URL
    private let web: WebSearchTool
    private let transcribe: Transcribe
    private let http: WebSearchTool.HTTP
    private let details: @Sendable (String) async throws -> VideoInfo
    private let now: @Sendable () -> Date
    private let calendar: Calendar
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
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.library = library
        self.budget = budget
        self.web = web
        self.transcribe = transcribe
        self.http = http
        self.details = details
        self.now = now
        self.calendar = calendar
    }

    private static let whichVideo: [LiveVoiceTool.Parameter] = [
        .init(name: "number", type: "integer", description: "The video's number, as a list of this conversation gave it."),
        .init(name: "url", type: "string", description: "A YouTube address, when the user gave one.")
    ]
    private static let whichChannel: [LiveVoiceTool.Parameter] = [
        .init(name: "number", type: "integer", description: "The number of a video of that channel, as a list of this conversation gave it."),
        .init(name: "channel", type: "string", description: "The channel's name as it appears in a list, its handle (@name), its address, or the address of one of its videos. Leave both out for the channel of the video being talked about.")
    ]

    public static let own = [
        LiveVoiceTool(
            name: "new_videos",
            description: "Gives the next few videos of the last days that the user has not been given yet: those of the channels the user follows, and those the web search finds for the user's topics (or for one topic you give). Videos of muted channels and videos given in an earlier list, of this or of an older conversation, are left out. Each call gives the next ones, numbered, with their addresses; \"more\" says how many still wait.",
            parameters: [
                .init(name: "days", type: "integer", description: "How many days back to look, as the user asked (for example 2 for \"the last two days\", 7 for \"this week\")."),
                .init(name: "topic", type: "string", description: "Only this topic, in place of the user's saved topics.")
            ],
            required: ["days"]
        ),
        LiveVoiceTool(
            name: "videos_of_day",
            description: "The videos of one day of the user's calendar (today, yesterday, the day before…), those given to the user before among them, each marked with presented_before and, when it was opened, talked_about. A few at a time: page 2 gives the next ones.",
            parameters: [
                .init(name: "days_ago", type: "integer", description: "0 for today, 1 for yesterday, 2 for the day before yesterday, and so on."),
                .init(name: "page", type: "integer", description: "1 (or left out) for the first videos of the day, 2 for the next ones.")
            ],
            required: ["days_ago"]
        ),
        LiveVoiceTool(name: "library_videos", description: "Lists the videos already in the user's library (transcribed or digested), newest first, numbered.", parameters: [], required: []),
        LiveVoiceTool(
            name: "open_video",
            description: "Gets a video ready to talk about and returns its whole transcript and its description with all its links: a video of the library is opened; another one is transcribed first from its captions, which takes some seconds. Say that you are doing it before you call. Give the number a list gave it, or an address.",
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
        "new_videos gives a few videos at a time and never one it gave before, in this or in an older conversation: say every video of its answer, the title and the channel with their numbers, and ask which one interests them or whether to go on; to go on, call new_videos again. Do not bring back videos of earlier lists or talk again about what was said of them, unless the user asks.",
        "When the user asks for the videos of a day (today's, yesterday's, the day before's), call videos_of_day: it also has the ones given before, marked presented_before, and talked_about says when one was opened. Say which ones are new to them.",
        "A video's number stays the same for the whole conversation. Never name a video, a channel or a date that a tool did not give you.",
        "Every list and open_video give a video's address (url). Give it when the user asks for the link or the address of a video, exactly as the tool gave it; never make one up.",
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
            case "videos_of_day": answer = try await videosOfDay(given)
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

    /// The numbers of these videos in the conversation: a video keeps the
    /// number it got first, and a new one takes the next, so that a number
    /// said some lists ago still means the same video.
    private func numbers(_ items: [Listed]) -> [Int] {
        lock.withLock {
            items.map { item in
                if let index = listed.firstIndex(where: { item.id.isEmpty ? $0.folder == item.folder : $0.id == item.id }) {
                    listed[index].folder = item.folder ?? listed[index].folder
                    return index + 1
                }
                listed.append(item)
                return listed.count
            }
        }
    }

    private func listed(number: Int) throws -> Listed {
        let list = lock.withLock { listed }
        guard list.indices.contains(number - 1) else {
            throw VideoDigestError.source("No list of this conversation gave a video the number \(number).")
        }
        return list[number - 1]
    }

    /// A day as the user's calendar has it.
    private func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// How long ago a day was, in the user's calendar: "today", "yesterday", "3 days ago".
    private func ago(_ date: Date) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now())).day ?? 0
        return days <= 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
    }

    private typealias Found = (video: FoundVideo, topic: String?)

    /// The followed channels' videos since `cutoff`, in the user's order of
    /// the channels, then what the web search finds for the topics. Topic
    /// results among `skipping` are not read again.
    private func gather(_ channels: VideoChannels, since cutoff: Date, days: Int, followed: Bool, topics: [String], skipping: Set<String>) async -> (found: [Found], problems: [String]) {
        var problems: [String] = []
        var found: [Found] = []
        let http = self.http
        await withTaskGroup(of: (VideoChannel, Result<[FoundVideo], Error>).self) { group in
            for channel in channels.following where followed {
                group.addTask {
                    do { return (channel, .success(try await YouTubeChannels.latest(channel.id, http: http))) } catch { return (channel, .failure(error)) }
                }
            }
            for await (channel, result) in group {
                switch result {
                case .success(let videos):
                    found += videos.filter { ($0.published ?? .distantPast) >= cutoff }.map { ($0, nil) }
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
        var known = Set(found.map(\.video.id)).union(skipping)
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
                    found.append((video, topic))
                }
            } catch {
                problems.append("The search for “\(topic)” failed: \(error.localizedDescription)")
            }
        }
        return (found.filter { !channels.isMuted($0.video.channelID) }, problems)
    }

    /// The videos as a list gives them to the model, with their numbers.
    private func entries(_ videos: [SeenVideo], presentedBefore: Set<String>? = nil) -> [[String: Any]] {
        let have = inLibrary()
        let folders = videos.map { video in have.first { $0.video?.id == video.id }?.entry.folder }
        let numbers = numbers(zip(videos, folders).map { Listed(id: $0.id, title: $0.title, channel: $0.channel, channelID: $0.channelID, folder: $1) })
        return videos.enumerated().map { index, video -> [String: Any] in
            var entry: [String: Any] = [
                "number": numbers[index],
                "title": video.title,
                "channel": video.channel,
                "url": YouTubeVideo.watchURL(video.id),
                "found_by": video.topic.map { "the topic “\($0)”" } ?? (video.published == nil ? "an address the user gave" : "a channel you follow"),
                "in_library": folders[index] != nil
            ]
            if let published = video.published {
                entry["published"] = "\(day(published)) (\(ago(published)))"
            } else {
                entry["found"] = "\(day(video.found)) (\(ago(video.found)))"
            }
            if let presentedBefore {
                entry["presented_before"] = presentedBefore.contains(video.id)
            }
            if let opened = video.opened {
                entry["talked_about"] = ago(opened)
            }
            return entry
        }
    }

    private static let undated = "Videos found by a topic have no publication date here, only the day they were found: do not say when they were published."

    private func newVideos(_ arguments: [String: Any]) async throws -> [String: Any] {
        guard let days = (arguments["days"] as? NSNumber)?.intValue, days >= 1 else {
            throw VideoDigestError.source("new_videos needs the number of days to look back (1 or more).")
        }
        let channels = try VideoChannels.load(library)
        let asked = (arguments["topic"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let topics = asked.map { $0.isEmpty ? [] : [$0] } ?? channels.topics
        let moment = now()
        let presented = Set(try VideoHistory.load(library).videos.filter { $0.presented != nil }.map(\.id))
        let gathered = await gather(channels, since: moment.addingTimeInterval(-Double(days) * 86_400), days: days, followed: asked == nil, topics: topics, skipping: presented)

        // What was given to the user before is not given again (FR-108): the
        // next few of those that wait, and these count as given from now on.
        let waiting = gathered.found.filter { !presented.contains($0.video.id) }
        let page = waiting.prefix(Self.pageSize)
        let history = try VideoHistory.update(library) { history in
            for item in gathered.found {
                history.note(item.video, topic: item.topic, at: moment)
            }
            history.present(page.map(\.video.id), at: moment)
        }
        let videos = page.compactMap { history[$0.video.id] }
        var answer: [String: Any] = ["videos": entries(videos)]
        let more = waiting.count - page.count
        if more > 0 {
            answer["more"] = "\(more) more wait: call new_videos again for the next ones."
        }
        let left = gathered.found.count - waiting.count
        if left > 0 {
            answer["left_out"] = "\(left) of these days were given to the user in earlier lists and are not repeated. videos_of_day lists a day's videos again when the user asks for them."
        }
        if channels.following.isEmpty, topics.isEmpty {
            answer["note"] = "The user follows no channel and has no topic yet: offer to add some (follow_channel, add_topic)."
        } else if gathered.found.isEmpty {
            answer["note"] = "Nothing new in the last \(days) days."
        } else if waiting.isEmpty {
            answer["note"] = "Nothing the user has not been given already in the last \(days) days."
        }
        if videos.contains(where: { $0.published == nil }) {
            answer["about_topic_results"] = Self.undated
        }
        if !gathered.problems.isEmpty {
            answer["problems"] = gathered.problems
        }
        return answer
    }

    /// The videos of one day of the user's calendar, those given before
    /// among them (FR-108).
    private func videosOfDay(_ arguments: [String: Any]) async throws -> [String: Any] {
        guard let daysAgo = (arguments["days_ago"] as? NSNumber)?.intValue, daysAgo >= 0 else {
            throw VideoDigestError.source("videos_of_day needs days_ago: 0 for today, 1 for yesterday, 2 for the day before.")
        }
        let pageNumber = max(1, (arguments["page"] as? NSNumber)?.intValue ?? 1)
        let moment = now()
        guard let start = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: moment)),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            throw VideoDigestError.source("That day could not be worked out.")
        }
        let channels = try VideoChannels.load(library)
        let before = try VideoHistory.load(library)
        // The channels are read again, so that the day is whole; the topics
        // are searched only for today (a search of an older day finds what
        // is new now, not what was new then).
        let gathered = await gather(channels, since: start, days: daysAgo + 1, followed: true, topics: daysAgo == 0 ? channels.topics : [], skipping: Set(before.videos.map(\.id)))
        var history = try VideoHistory.update(library) { history in
            for item in gathered.found {
                history.note(item.video, topic: item.topic, at: moment)
            }
        }
        let ofDay = history.videos
            .filter { $0.date >= start && $0.date < end && !channels.isMuted($0.channelID) }
            .sorted { a, b in
                let ra = channels.rank(a.channelID) ?? Int.max, rb = channels.rank(b.channelID) ?? Int.max
                return ra != rb ? ra < rb : a.date > b.date
            }
        let page = Array(ofDay.dropFirst((pageNumber - 1) * Self.pageSize).prefix(Self.pageSize))
        history = try VideoHistory.update(library) { $0.present(page.map(\.id), at: moment) }
        var answer: [String: Any] = [
            "day": "\(day(start)) (\(ago(start)))",
            "videos": entries(page, presentedBefore: Set(before.videos.filter { $0.presented != nil }.map(\.id))),
            "total_of_the_day": ofDay.count
        ]
        let more = ofDay.count - (pageNumber - 1) * Self.pageSize - page.count
        if more > 0 {
            answer["more"] = "\(more) more of this day: call videos_of_day with page \(pageNumber + 1)."
        }
        if ofDay.isEmpty {
            answer["note"] = "No video of that day is known."
        }
        if page.contains(where: { $0.published == nil }) {
            answer["about_topic_results"] = Self.undated
        }
        if !gathered.problems.isEmpty {
            answer["problems"] = gathered.problems
        }
        return answer
    }

    private func libraryVideos() -> [String: Any] {
        let have = inLibrary().prefix(Self.listLimit)
        let numbers = numbers(have.map { Listed(id: $0.video?.id ?? "", title: $0.entry.title, channel: $0.video?.channel ?? "", channelID: $0.video?.channelID, folder: $0.entry.folder) })
        return ["videos": have.enumerated().map { index, item -> [String: Any] in
            var entry: [String: Any] = ["number": numbers[index], "title": item.entry.title, "channel": item.video?.channel ?? "", "added": day(item.entry.updated), "ready_to_talk": item.entry.canTalk]
            if let id = item.video?.id, !id.isEmpty {
                entry["url"] = YouTubeVideo.watchURL(id)
            }
            return entry
        }]
    }

    // MARK: - A video to talk about

    private func open(_ arguments: [String: Any]) async throws -> [String: Any] {
        var item: Listed
        if let number = (arguments["number"] as? NSNumber)?.intValue {
            item = try listed(number: number)
        } else if let address = arguments["url"] as? String, let id = YouTubeVideo.videoID(from: address) {
            item = Listed(id: id, title: "", channel: "", channelID: nil, folder: VideoDigestPipeline.folder(of: id, in: library)?.url)
        } else {
            throw VideoDigestError.source("open_video needs a video's number, as a list gave it, or a YouTube address.")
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
        // The history keeps that it was talked about (FR-108); a history that cannot be read does not stop the video.
        let id = video?.id ?? item.id
        let before = id.isEmpty ? nil : (try? VideoHistory.load(library))?[id]?.opened
        if !id.isEmpty {
            let moment = now()
            _ = try? VideoHistory.update(library) { history in
                if history[id] == nil {
                    history.note(FoundVideo(id: id, title: item.title, channel: item.channel, channelID: item.channelID, published: nil), topic: nil, at: moment)
                }
                history.open(id, at: moment)
            }
        }
        var answer: [String: Any] = ["title": item.title, "channel": item.channel, "minutes": (video?.durationSeconds ?? 0) / 60, "transcript": transcript, "note": "The times of the video are in brackets."]
        if !id.isEmpty {
            answer["url"] = YouTubeVideo.watchURL(id)
        }
        if let before {
            answer["talked_about_before"] = "\(day(before)) (\(ago(before))): the user knows this video; do not go over it from the start unless asked."
        }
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
            item = try listed(number: number)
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
            throw VideoDigestError.source("Say which channel: the number of one of its videos, or its name.")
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
    /// `mail`: the user's work mail and calendar, where the app reaches them (FR-111).
    /// `switcher`: ends this conversation for a new or an earlier one, where the app can (FR-113).
    @MainActor
    public static func conversation(
        library: URL,
        settings: VideoConversationSettings,
        audio: LiveVoiceAudio,
        documents: VideoConversationDocuments? = nil,
        changed: (@Sendable () -> Void)? = nil,
        continuing: VideoConversationRecord.Saved? = nil,
        phone: PhoneTools? = nil,
        mail: WorkMailTools? = nil,
        switcher: ConversationSwitch? = nil,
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
        // The agent's own earlier conversations (FR-113).
        let history = ConversationTools(folder: conversations(in: library), library: library, switcher: switcher)
        history.onChanged = changed
        let instruction = VideoAgentTools.instruction + "\n" + SiteTools.instruction + "\n" + history.instruction + (documents == nil ? "" : "\n" + VideoConversationDocuments.instruction) + (phone.map { "\n" + $0.instruction(workCalendar: mail != nil) } ?? "") + (mail == nil ? "" : "\n" + WorkMailTools.instruction)
        // On a phone the agent also reaches the contacts and the screen (plan-088).
        let own = LiveVoiceToolboxes(tools, sites)
        var toolbox: LiveVoiceToolbox = phone.map { LiveVoiceToolboxes(own, $0) } ?? own
        // And the user's work mail and calendar (FR-111).
        if let mail {
            toolbox = LiveVoiceToolboxes(toolbox, mail)
        }
        toolbox = LiveVoiceToolboxes(toolbox, history)
        let conversation = VideoConversation(title: "Video agent", instruction: instruction, toolbox: toolbox, search: search, keptIn: conversations(in: library), settings: settings, audio: audio, documents: documents, continuing: continuing, typed: typed)
        tools.onChanged = changed
        history.currentFile = conversation.file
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
