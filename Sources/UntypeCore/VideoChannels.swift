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

    public func follow(_ channel: VideoChannel) { change { $0.follow(channel) } }
    public func mute(_ channel: VideoChannel) { change { $0.mute(channel) } }
    public func forget(_ channel: VideoChannel) { change { $0.remove(channel.id) } }
    public func addTopic(_ topic: String) { change { $0.addTopic(topic) } }
    public func removeTopic(_ topic: String) { change { $0.removeTopic(topic) } }
}
