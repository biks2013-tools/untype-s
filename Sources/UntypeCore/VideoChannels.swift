import Foundation

// The YouTube channels the user follows or has muted and the topics they
// look for (FR-91, plan-083), kept in the library so the Mac and the iPhone
// share them, and what YouTube says without a key about channels.

public struct VideoChannel: Codable, Sendable, Equatable, Identifiable {
    /// YouTube's channel id (`UC…`).
    public var id: String
    public var name: String
    public var since: Date

    public init(id: String, name: String, since: Date = Date()) {
        self.id = id
        self.name = name
        self.since = since
    }
}

/// `<library>/Channels.json`. Every change reads the file, changes it and
/// writes it whole (two devices edit it through iCloud).
public struct VideoChannels: Codable, Sendable, Equatable {
    public var following: [VideoChannel] = []
    /// Channels whose videos are never listed.
    public var muted: [VideoChannel] = []
    public var topics: [String] = []

    public init() {}

    public func isMuted(_ id: String?) -> Bool {
        guard let id else { return false }
        return muted.contains { $0.id == id }
    }

    public mutating func follow(_ channel: VideoChannel) {
        muted.removeAll { $0.id == channel.id }
        if !following.contains(where: { $0.id == channel.id }) {
            following.append(channel)
        }
    }

    /// A muted channel is not followed either.
    public mutating func mute(_ channel: VideoChannel) {
        following.removeAll { $0.id == channel.id }
        if !muted.contains(where: { $0.id == channel.id }) {
            muted.append(channel)
        }
    }

    /// Neither followed nor muted any more.
    public mutating func remove(_ id: String) {
        following.removeAll { $0.id == id }
        muted.removeAll { $0.id == id }
    }

    /// Puts a followed channel at a place in the order (1 is the first):
    /// the order is the user's priority (FR-104). Out of range goes to an end.
    public mutating func move(_ id: String, to place: Int) {
        guard let index = following.firstIndex(where: { $0.id == id }) else { return }
        let channel = following.remove(at: index)
        following.insert(channel, at: min(max(place - 1, 0), following.count))
    }

    /// The followed channels moved as a list moves its rows.
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().map { following[$0] }
        let before = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { following.remove(at: index) }
        following.insert(contentsOf: moving, at: min(destination - before, following.count))
    }

    /// A followed channel's place in the order (0 is the first); nil when it is not followed.
    public func rank(_ id: String?) -> Int? {
        guard let id else { return nil }
        return following.firstIndex { $0.id == id }
    }

    public mutating func addTopic(_ topic: String) {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !topics.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        topics.append(trimmed)
    }

    public mutating func removeTopic(_ topic: String) {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        topics.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public static func file(in library: URL) -> URL {
        library.appendingPathComponent("Channels.json")
    }

    /// The lists as they are now; empty when none was made yet.
    public static func load(_ library: URL) throws -> VideoChannels {
        let file = file(in: library)
        let placeholder = library.appendingPathComponent(".Channels.json.icloud")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.fileExists(atPath: placeholder.path) else {
                return VideoChannels()
            }
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            throw VideoDigestError.output("The list of channels is not on this device yet (iCloud is downloading it). Try again in a moment.")
        }
        do {
            return try VideoDigestInbox.decoder.decode(VideoChannels.self, from: Data(contentsOf: file))
        } catch {
            throw VideoDigestError.output("The list of channels could not be read: \(error.localizedDescription)")
        }
    }

    /// Reads, changes and writes the lists; gives back what was written.
    @discardableResult
    public static func update(_ library: URL, _ change: (inout VideoChannels) -> Void) throws -> VideoChannels {
        var channels = try load(library)
        change(&channels)
        do {
            try VideoDigestInbox.encoder.encode(channels).write(to: file(in: library), options: .atomic)
        } catch {
            throw VideoDigestError.output("The list of channels could not be written: \(error.localizedDescription)")
        }
        return channels
    }
}

/// A video found on YouTube, not yet in the library.
public struct FoundVideo: Sendable, Equatable {
    public var id: String
    public var title: String
    public var channel: String
    public var channelID: String?
    public var published: Date?

    public init(id: String, title: String, channel: String, channelID: String?, published: Date?) {
        self.id = id
        self.title = title
        self.channel = channel
        self.channelID = channelID
        self.published = published
    }
}

/// A channel's newest videos and a channel's id, from pages YouTube gives
/// to anyone (no key). Never the captions: those are read only for a video
/// the user chose.
public enum YouTubeChannels {
    public static func feedURL(_ channelID: String) -> URL {
        URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)")!
    }

    /// The channel's latest videos (YouTube lists 15), newest first.
    public static func latest(_ channelID: String, http: WebSearchTool.HTTP = WebSearchTool.live) async throws -> [FoundVideo] {
        var request = URLRequest(url: feedURL(channelID), timeoutInterval: 20)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await http(request)
        guard response.statusCode == 200 else {
            throw VideoDigestError.source("YouTube answered HTTP \(response.statusCode) for a channel's videos.")
        }
        return parseFeed(data)
    }

    static func parseFeed(_ data: Data) -> [FoundVideo] {
        let text = String(decoding: data, as: UTF8.self)
        let formatter = ISO8601DateFormatter()
        return matches(#"<entry>(.*?)</entry>"#, in: text).compactMap { entry -> FoundVideo? in
            guard let id = matches(#"<yt:videoId>(.*?)</yt:videoId>"#, in: entry).first else { return nil }
            return FoundVideo(
                id: id,
                title: unescaped(matches(#"<title>(.*?)</title>"#, in: entry).first ?? id),
                channel: unescaped(matches(#"<name>(.*?)</name>"#, in: entry).first ?? ""),
                channelID: matches(#"<yt:channelId>(.*?)</yt:channelId>"#, in: entry).first,
                published: matches(#"<published>(.*?)</published>"#, in: entry).first.flatMap(formatter.date(from:))
            )
        }
        .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
    }

    /// The channel of a channel page: its id from the page's canonical
    /// address (other channel ids appear in a page too), its name from the title.
    static func channel(inPage html: String) -> VideoChannel? {
        guard let id = matches(#"<link rel="canonical" href="https://www\.youtube\.com/channel/(UC[A-Za-z0-9_-]{22})""#, in: html).first else { return nil }
        let name = matches(#"<meta property="og:title" content="([^"]*)""#, in: html).first.map(unescaped) ?? id
        return VideoChannel(id: id, name: name)
    }

    /// A channel from what the user typed: a channel address
    /// (`youtube.com/channel/UC…`, `youtube.com/@name`), a handle (`@name`)
    /// or the address of one of its videos.
    public static func resolve(
        _ text: String,
        http: WebSearchTool.HTTP = WebSearchTool.live,
        details: @Sendable (String) async throws -> VideoInfo = { try await YouTubeVideo.fetch($0).0 }
    ) async throws -> VideoChannel {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let handle = matches(#"(?:^|youtube\.com/)(@[A-Za-z0-9._-]+)"#, in: trimmed).first ?? matches(#"youtube\.com/(channel/UC[A-Za-z0-9_-]{22})"#, in: trimmed).first {
            var request = URLRequest(url: URL(string: "https://www.youtube.com/\(handle)")!, timeoutInterval: 20)
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            request.setValue("en", forHTTPHeaderField: "Accept-Language")
            // Without it YouTube answers from the EU with its consent page.
            request.setValue("SOCS=CAI", forHTTPHeaderField: "Cookie")
            let (data, response) = try await http(request)
            guard response.statusCode == 200, let channel = channel(inPage: String(decoding: data, as: UTF8.self)) else {
                throw VideoDigestError.source("No YouTube channel was found at \(handle).")
            }
            return channel
        }
        if let videoID = YouTubeVideo.videoID(from: trimmed) {
            let video = try await details(videoID)
            guard let id = video.channelID else {
                throw VideoDigestError.source("YouTube did not say which channel this video is from.")
            }
            return VideoChannel(id: id, name: video.channel)
        }
        throw VideoDigestError.source("Give a channel's address (youtube.com/@name), its handle (@name) or the address of one of its videos.")
    }

    /// What a text says of YouTube: the videos and the channels it points to, each once, in order.
    public struct References: Sendable, Equatable {
        public var videos: [String] = []
        /// `@handle` or `channel/UC…`.
        public var channels: [String] = []
        public var isEmpty: Bool { videos.isEmpty && channels.isEmpty }
    }

    /// A channel a text points to, and how many of its references are of it.
    public struct Mentioned: Sendable, Equatable, Identifiable {
        public var channel: VideoChannel
        public var mentions: Int
        public var id: String { channel.id }
    }

    /// The channels found in a text, most mentioned first.
    public struct Found: Sendable, Equatable {
        public var channels: [Mentioned] = []
        /// References whose channel could not be read (a removed video, a page that did not answer).
        public var unread = 0
        /// Videos beyond `videoLimit`, not looked at.
        public var skipped = 0
    }

    /// The most videos of one text whose details are read (YouTube is asked once per video).
    public static let videoLimit = 40

    public static func references(in text: String) -> References {
        var references = References()
        for id in matches(#"(?:youtube\.com/[^\s<>\"']*?[?&]v=|youtu\.be/|youtube\.com/shorts/|youtube\.com/embed/|youtube\.com/live/)([A-Za-z0-9_-]{11})(?![A-Za-z0-9_-])"#, in: text) where !references.videos.contains(id) {
            references.videos.append(id)
        }
        for path in matches(#"youtube\.com/(@[A-Za-z0-9._-]*[A-Za-z0-9_-]|channel/UC[A-Za-z0-9_-]{22})"#, in: text) where !references.channels.contains(path) {
            references.channels.append(path)
        }
        return references
    }

    /// The channels of the videos and channel addresses a text holds (FR-93).
    /// Only the videos' details are read, never their captions, four at a time.
    public static func channels(
        mentionedIn text: String,
        http: @escaping WebSearchTool.HTTP = WebSearchTool.live,
        details: @escaping @Sendable (String) async throws -> VideoInfo = { try await YouTubeVideo.fetch($0).0 }
    ) async -> Found {
        let references = references(in: text)
        var found = Found()
        found.skipped = max(0, references.videos.count - videoLimit)
        var lookups: [@Sendable () async -> VideoChannel?] = []
        for id in references.videos.prefix(videoLimit) {
            let lookup: @Sendable () async -> VideoChannel? = {
                guard let video = try? await details(id), let channel = video.channelID else { return nil }
                return VideoChannel(id: channel, name: video.channel)
            }
            lookups.append(lookup)
        }
        for path in references.channels {
            let lookup: @Sendable () async -> VideoChannel? = {
                try? await resolve("https://www.youtube.com/" + path, http: http, details: details)
            }
            lookups.append(lookup)
        }
        let all = lookups
        var resolved = [VideoChannel?](repeating: nil, count: all.count)
        await withTaskGroup(of: (Int, VideoChannel?).self) { group in
            var next = 0
            // Four at a time.
            while next < min(4, all.count) {
                let index = next
                group.addTask { (index, await all[index]()) }
                next += 1
            }
            for await (index, channel) in group {
                resolved[index] = channel
                if next < all.count {
                    let following = next
                    group.addTask { (following, await all[following]()) }
                    next += 1
                }
            }
        }
        for channel in resolved {
            guard let channel else {
                found.unread += 1
                continue
            }
            if let index = found.channels.firstIndex(where: { $0.channel.id == channel.id }) {
                found.channels[index].mentions += 1
            } else {
                found.channels.append(Mentioned(channel: channel, mentions: 1))
            }
        }
        // Most mentioned first; the text's order among equals.
        found.channels = found.channels.enumerated().sorted { $0.element.mentions != $1.element.mentions ? $0.element.mentions > $1.element.mentions : $0.offset < $1.offset }.map(\.element)
        return found
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    static func unescaped(_ text: String) -> String {
        var result = text
        for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }
}

/// The followed and muted channels and the topics, for a screen that shows
/// and changes them (the Mac's sheet, the iPhone's list).
@MainActor
public final class VideoChannelsModel: ObservableObject {
    @Published public private(set) var channels = VideoChannels()
    @Published public var problem: String?
    @Published public private(set) var working = false

    private let library: URL
    /// Access to the library while it is read or written (the iPhone's security scope).
    private let access: (() -> () -> Void)?

    public init(library: URL, access: (() -> () -> Void)? = nil) {
        self.library = library
        self.access = access
        reload()
    }

    public func reload() {
        let done = access?()
        defer { done?() }
        do {
            channels = try VideoChannels.load(library)
            sites = try WatchedSites.load(library).sites
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Sites (FR-102)

    /// The followed web sites.
    @Published public private(set) var sites: [WatchedSite] = []

    /// Follows the site at an address (its articles' page or its feed).
    public func followSite(_ text: String) async {
        working = true
        defer { working = false }
        do {
            let site = try await SiteReader.discover(text)
            let done = access?()
            defer { done?() }
            sites = try WatchedSites.update(library) { $0.follow(site) }.sites
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    public func forgetSite(_ site: WatchedSite) {
        let done = access?()
        defer { done?() }
        do {
            sites = try WatchedSites.update(library) { $0.remove(site.address) }.sites
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func change(_ apply: (inout VideoChannels) -> Void) {
        let done = access?()
        defer { done?() }
        do {
            channels = try VideoChannels.update(library, apply)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Follows the channel at an address, a handle or a video's address.
    public func follow(_ text: String) async {
        working = true
        defer { working = false }
        do {
            let channel = try await YouTubeChannels.resolve(text)
            change { $0.follow(channel) }
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Channels from a text (FR-93)

    /// What the last text held.
    @Published public private(set) var found: YouTubeChannels.Found?
    /// The found channels the user wants to follow.
    @Published public var chosen: Set<String> = []

    public enum Standing { case new, following, muted }

    public func standing(_ channel: VideoChannel) -> Standing {
        if channels.muted.contains(where: { $0.id == channel.id }) { return .muted }
        return channels.following.contains(where: { $0.id == channel.id }) ? .following : .new
    }

    /// Finds the channels a text points to. The new ones are chosen;
    /// followed ones need nothing, and a muted one is the user's to choose.
    public func find(in text: String) async {
        guard !YouTubeChannels.references(in: text).isEmpty else {
            found = nil
            problem = "This text has no YouTube address in it (a video's, or a channel's as youtube.com/@name)."
            return
        }
        working = true
        defer { working = false }
        problem = nil
        reload()
        let result = await YouTubeChannels.channels(mentionedIn: text)
        found = result
        chosen = Set(result.channels.map(\.channel).filter { standing($0) == .new }.map(\.id))
    }

    /// Follows the chosen ones of the found channels.
    public func followChosen() {
        guard let found else { return }
        let picked = found.channels.map(\.channel).filter { chosen.contains($0.id) }
        change { channels in picked.forEach { channels.follow($0) } }
        if problem == nil {
            chosen = []
        }
    }

    public func clearFound() {
        found = nil
        chosen = []
    }

    /// Changes the order of the followed channels (FR-104).
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) { change { $0.move(fromOffsets: source, toOffset: destination) } }
    /// `place`: 1 is the first.
    public func move(_ channel: VideoChannel, to place: Int) { change { $0.move(channel.id, to: place) } }
    public func follow(_ channel: VideoChannel) { change { $0.follow(channel) } }
    public func mute(_ channel: VideoChannel) { change { $0.mute(channel) } }
    public func forget(_ channel: VideoChannel) { change { $0.remove(channel.id) } }
    public func addTopic(_ topic: String) { change { $0.addTopic(topic) } }
    public func removeTopic(_ topic: String) { change { $0.removeTopic(topic) } }
}
