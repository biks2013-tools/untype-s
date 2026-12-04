import Foundation
import Testing
@testable import UntypeCore

/// Pages served by address, as a site would.
private func server(_ pages: [String: String]) -> WebSearchTool.HTTP {
    { request in
        let address = request.url!.absoluteString
        guard let body = pages[address] else {
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private func temporaryLibrary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sites-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let day: TimeInterval = 86_400
private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func article(_ title: String, published: Date?) -> String {
    let date = published.map { "<meta property=\"article:published_time\" content=\"\(ISO8601DateFormatter().string(from: $0))\">" } ?? ""
    return "<html><head><meta property=\"og:title\" content=\"\(title)\">\(date)<title>\(title) \\ Example</title></head><body>…</body></html>"
}

@Suite struct SiteWatchTests {
    @Test func aPageWithoutAFeedGivesItsArticlesWithTheirOwnDates() async throws {
        let listing = """
        <html><head><title>News \\ Example</title></head><body>
        <a href="/news/fresh-model">Fresh</a>
        <a href="https://www.example.com/news/older-post?utm_source=x">Older</a>
        <a href="/news/announcements">Announcements</a>
        <a href="/careers">Careers</a>
        <a href="/news/fresh-model#top">Again</a>
        <a href="https://other.org/news/elsewhere">Elsewhere</a>
        </body></html>
        """
        let http = server([
            "https://www.example.com/news": listing,
            "https://www.example.com/news/fresh-model": article("A fresh model", published: now.addingTimeInterval(-day)),
            "https://www.example.com/news/older-post": article("An older post", published: now.addingTimeInterval(-40 * day)),
            "https://www.example.com/news/announcements": article("Announcements", published: nil)
        ])
        let site = try await SiteReader.discover("www.example.com/news", now: now, http: http)
        #expect(site.name == "Example")
        #expect(site.feed == nil)
        // Newest first: the section page counts from when it was seen (now).
        #expect(site.articles.map(\.url) == ["https://www.example.com/news/announcements", "https://www.example.com/news/fresh-model", "https://www.example.com/news/older-post"])
        #expect(site.articles.first { $0.url.hasSuffix("announcements") }?.isArticle == false)
        #expect(site.articles.first { $0.url.hasSuffix("fresh-model") }?.title == "A fresh model")
    }

    @Test func aSiteWithAFeedIsReadFromIt() async throws {
        let page = #"<html><head><link rel="alternate" type="application/rss+xml" title="Blog" href="/feed.xml"></head><body></body></html>"#
        let feed = """
        <?xml version="1.0"?><rss version="2.0"><channel><title>The Blog</title>
        <item><title>First &amp; best</title><link>https://blog.example.com/first</link><pubDate>Thu, 14 Jan 2027 08:00:00 +0000</pubDate></item>
        <item><title><![CDATA[Second]]></title><link>https://blog.example.com/second</link></item>
        </channel></rss>
        """
        let http = server(["https://blog.example.com": page, "https://blog.example.com/feed.xml": feed])
        let site = try await SiteReader.discover("blog.example.com", now: now, http: http)
        #expect(site.feed == "https://blog.example.com/feed.xml")
        #expect(site.articles.count == 2)
        let first = try #require(site.articles.first { $0.url.hasSuffix("first") })
        #expect(first.title == "First & best")
        #expect(first.published != nil)
        // An undated item already there when the site is followed is not new.
        #expect(site.articles.first { $0.url.hasSuffix("second") }?.seen == .distantPast)
    }

    @Test func anAtomFeedGivesItsEntries() {
        let feed = """
        <?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Atom site</title>
        <entry><title>Entry one</title><link href="https://a.example/one" rel="alternate"/><link href="https://a.example/one.json" rel="self"/><published>2027-01-10T10:00:00Z</published></entry>
        </feed>
        """
        let parsed = SiteReader.Feed.parse(feed)
        #expect(parsed.title == "Atom site")
        #expect(parsed.items == [.init(title: "Entry one", url: "https://a.example/one", published: SiteReader.date("2027-01-10T10:00:00Z"))])
    }

    @Test func aPageWithNoArticleLinksIsAnError() async {
        let http = server(["https://js.example.com/blog": "<html><body><div id=root></div><script src=/app.js></script></body></html>"])
        await #expect(throws: VideoDigestError.self) {
            try await SiteReader.discover("https://js.example.com/blog", now: now, http: http)
        }
    }

    @Test func theAgentListsNewArticlesAndReadsOnlyAListedOne() async throws {
        let library = try temporaryLibrary()
        let pages = Box([
            "https://example.com/news": #"<html><head><title>News | Example</title></head><body><a href="/news/one">1</a></body></html>"#,
            "https://example.com/news/one": article("One", published: now.addingTimeInterval(-2 * day))
        ])
        let reads = Box<[String]>([])
        let tools = SiteTools(library: library, read: { url in reads.value.append(url); return "The text of \(url)" }, http: { request in try await server(pages.value)(request) }, now: { now })
        let followed = await tools.run(name: "follow_site", arguments: #"{"address":"example.com/news"}"#)
        #expect(followed.contains("Example is now followed"))
        #expect(try WatchedSites.load(library).sites.count == 1)
        #expect(!FileManager.default.fileExists(atPath: VideoChannels.file(in: library).path))

        // A new article appears on the page.
        pages.value["https://example.com/news"] = #"<html><body><a href="/news/two">2</a><a href="/news/one">1</a></body></html>"#
        pages.value["https://example.com/news/two"] = article("Two", published: now.addingTimeInterval(-3600))
        let listed = await tools.run(name: "new_articles", arguments: #"{"days":1}"#)
        #expect(listed.contains("Two"))
        #expect(!listed.contains("\"One\""))
        let opened = await tools.run(name: "open_article", arguments: #"{"number":1}"#)
        #expect(opened.contains("The text of") && opened.contains("\"title\":\"Two\""))
        #expect(reads.value == ["https://example.com/news/two"])
        let refused = await tools.run(name: "open_article", arguments: #"{"number":5}"#)
        #expect(refused.contains("error"))

        let forgotten = await tools.run(name: "forget_site", arguments: #"{"site":"example"}"#)
        #expect(forgotten.contains("no longer followed"))
        #expect(try WatchedSites.load(library).sites.isEmpty)
    }

    @Test func aCheckKeepsWhatAnotherDeviceAdded() {
        var kept = WatchedSites()
        kept.follow(WatchedSite(address: "https://x.example/news", name: "X", feed: nil, since: now, articles: [SiteArticle(url: "https://x.example/news/a", title: "A", published: now, seen: now)]))
        let checked = WatchedSite(address: "https://x.example/news", name: "X", feed: nil, since: now, articles: [SiteArticle(url: "https://x.example/news/b", title: "B", published: now.addingTimeInterval(60), seen: now)])
        kept.merge(checked)
        #expect(kept.sites[0].articles.map(\.title) == ["B", "A"])
        kept.merge(WatchedSite(address: "https://gone.example", name: "Gone", feed: nil, since: now))
        #expect(kept.sites.count == 1)
    }

    @Test func aVideosDescriptionComesWithItsTranscript() {
        let video = VideoInfo(id: "abc", url: "", title: "T", channel: "C", durationSeconds: 60, description: "Links:\nhttps://bit.ly/paper\nhttps://github.com/x/y", chapters: [], thumbnailURL: "")
        let text = VideoConversationContext.instruction(title: "T", transcript: "[0:00] Hi", description: VideoConversationContext.description(video), tools: [])
        #expect(text.contains("DESCRIPTION\nLinks:\nhttps://bit.ly/paper\nhttps://github.com/x/y\nTRANSCRIPT"))
        let none = VideoConversationContext.instruction(title: "T", transcript: "[0:00] Hi", tools: [])
        #expect(!none.contains("DESCRIPTION"))
    }
}

private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
