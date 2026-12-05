import Foundation

/// A video the agent found once (FR-108): when it was found, when it was
/// given to the user in a list and when it was opened to talk about.
public struct SeenVideo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var channel: String
    public var channelID: String?
    /// When YouTube says it was published; nil for a video the web search
    /// found by a topic (the search gives no dates).
    public var published: Date?
    /// The topic that found it; nil for a video of a followed channel.
    public var topic: String?
    /// When the agent found it first.
    public var found: Date
    /// When a list or a search had it last (entries not found for the longest time are dropped first).
    public var lastFound: Date
    /// When it was given to the user in a list; nil while it waits.
    public var presented: Date?
    /// When it was opened to talk about.
    public var opened: Date?

    public init(id: String, title: String, channel: String, channelID: String?, published: Date?, topic: String?, found: Date) {
        self.id = id
        self.title = title
        self.channel = channel
        self.channelID = channelID
        self.published = published
        self.topic = topic
        self.found = found
        self.lastFound = found
    }

    /// The day the video belongs to: its publication, or the day it was found when YouTube's date is not known.
    public var date: Date { published ?? found }
}

/// The videos the agent has found, kept in the library next to
/// `Channels.json` in a file of its own (a build that does not know it
/// leaves it alone).
public struct VideoHistory: Codable, Sendable, Equatable {
    public var videos: [SeenVideo] = []

    /// The most videos kept.
    public static let keep = 3_000

    public init() {}

    public subscript(id: String) -> SeenVideo? {
        videos.first { $0.id == id }
    }

    /// Notes that a video was found now; gives back what is known of it.
    @discardableResult
    public mutating func note(_ video: FoundVideo, topic: String?, at moment: Date) -> SeenVideo {
        if let index = videos.firstIndex(where: { $0.id == video.id }) {
            videos[index].lastFound = moment
            videos[index].title = video.title.isEmpty ? videos[index].title : video.title
            if !video.channel.isEmpty { videos[index].channel = video.channel }
            videos[index].channelID = video.channelID ?? videos[index].channelID
            videos[index].published = video.published ?? videos[index].published
            return videos[index]
        }
        let seen = SeenVideo(id: video.id, title: video.title, channel: video.channel, channelID: video.channelID, published: video.published, topic: topic, found: moment)
        videos.append(seen)
        return seen
    }

    public mutating func present(_ ids: [String], at moment: Date) {
        for index in videos.indices where ids.contains(videos[index].id) && videos[index].presented == nil {
            videos[index].presented = moment
        }
    }

    public mutating func open(_ id: String, at moment: Date) {
        if let index = videos.firstIndex(where: { $0.id == id }) {
            videos[index].opened = moment
            videos[index].presented = videos[index].presented ?? moment
        }
    }

    /// Drops the entries no list has had for the longest time, beyond `keep`.
    mutating func trim() {
        guard videos.count > Self.keep else { return }
        videos = Array(videos.sorted { $0.lastFound > $1.lastFound }.prefix(Self.keep))
    }

    public static func file(in library: URL) -> URL {
        library.appendingPathComponent("VideoHistory.json")
    }

    /// The history as it is now; empty when none was kept yet.
    public static func load(_ library: URL) throws -> VideoHistory {
        let file = file(in: library)
        let placeholder = library.appendingPathComponent(".VideoHistory.json.icloud")
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.fileExists(atPath: placeholder.path) else {
                return VideoHistory()
            }
            // Reading it as empty would make the next write erase it.
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            throw VideoDigestError.output("The history of videos is not on this device yet (iCloud is downloading it). Try again in a moment.")
        }
        do {
            return try VideoDigestInbox.decoder.decode(VideoHistory.self, from: Data(contentsOf: file))
        } catch {
            throw VideoDigestError.output("The history of videos could not be read: \(error.localizedDescription)")
        }
    }

    /// Reads, changes and writes the history; gives back what was written.
    @discardableResult
    public static func update(_ library: URL, _ change: (inout VideoHistory) -> Void) throws -> VideoHistory {
        var history = try load(library)
        change(&history)
        history.trim()
        do {
            try VideoDigestInbox.encoder.encode(history).write(to: file(in: library), options: .atomic)
        } catch {
            throw VideoDigestError.output("The history of videos could not be written: \(error.localizedDescription)")
        }
        return history
    }
}
