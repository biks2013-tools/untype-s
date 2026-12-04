import Foundation

// The sites the user follows (FR-102, plan-091): their new articles are
// found when the agent is asked (no background check), from the site's
// RSS or Atom feed when it has one, otherwise from the article links of the
// page the user gave, each article's date read from its own page. Kept in
// `<library>/Sites.json`, apart from `Channels.json` (an older Mac build
// writes that file whole and would drop anything it does not know).

public struct SiteArticle: Codable, Sendable, Equatable {
    public var url: String
    public var title: String
    /// The date the site gives it; nil when it gives none.
    public var published: Date?
    /// When untype first saw it.
    public var seen: Date
    /// False for a link of the page that is not an article (a section, a
    /// tag): kept so that it is not read again, never listed.
    public var isArticle: Bool

    public init(url: String, title: String, published: Date?, seen: Date, isArticle: Bool = true) {
        self.url = url
        self.title = title
        self.published = published
        self.seen = seen
        self.isArticle = isArticle
    }

    /// The date it counts as new from.
    public var date: Date { published ?? seen }
}

public struct WatchedSite: Codable, Sendable, Equatable, Identifiable {
    /// The page the user gave (its listing of articles, or the feed itself).
    public var address: String
    public var name: String
    /// The RSS or Atom feed, when the site has one.
    public var feed: String?
    public var since: Date
    /// What untype has seen of it, newest first (at most `WatchedSites.keep`).
    public var articles: [SiteArticle]

    public var id: String { address }

    public init(address: String, name: String, feed: String?, since: Date, articles: [SiteArticle] = []) {
        self.address = address
        self.name = name
        self.feed = feed
        self.since = since
        self.articles = articles
    }
}

/// `<library>/Sites.json`. Every change reads the file, changes it and
/// writes it whole (two devices edit it through iCloud).
public struct WatchedSites: Codable, Sendable, Equatable {
    public var sites: [WatchedSite] = []

    /// The most articles kept per site.
    public static let keep = 300

    public init() {}

    public static func file(in library: URL) -> URL {
        library.appendingPathComponent("Sites.json")
    }

    /// The sites as they are now; empty when none was followed yet.
    public static func load(_ library: URL) throws -> WatchedSites {
        let file = file(in: library)
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.fileExists(atPath: library.appendingPathComponent(".Sites.json.icloud").path) else {
                return WatchedSites()
            }
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            throw VideoDigestError.output("The list of sites is not on this device yet (iCloud is downloading it). Try again in a moment.")
        }
        do {
            return try VideoDigestInbox.decoder.decode(WatchedSites.self, from: Data(contentsOf: file))
        } catch {
            throw VideoDigestError.output("The list of sites could not be read: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public static func update(_ library: URL, _ change: (inout WatchedSites) -> Void) throws -> WatchedSites {
        var sites = try load(library)
        change(&sites)
        do {
            try VideoDigestInbox.encoder.encode(sites).write(to: file(in: library), options: .atomic)
        } catch {
            throw VideoDigestError.output("The list of sites could not be written: \(error.localizedDescription)")
        }
        return sites
    }

    /// Adds a site, or puts it in place of the one at the same address.
    public mutating func follow(_ site: WatchedSite) {
        if let index = sites.firstIndex(where: { $0.address == site.address }) {
            sites[index] = site
        } else {
            sites.append(site)
        }
    }

    public mutating func remove(_ address: String) {
        sites.removeAll { $0.address == address }
    }

    /// What a check found, merged into the site kept now (another device
    /// may have changed the file meanwhile). Nothing when it is no longer followed.
    public mutating func merge(_ checked: WatchedSite) {
        guard let index = sites.firstIndex(where: { $0.address == checked.address }) else { return }
        var site = sites[index]
        var known = Dictionary(site.articles.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        for article in checked.articles {
            if var old = known[article.url] {
                old.title = article.title.isEmpty ? old.title : article.title
                old.published = article.published ?? old.published
                old.seen = min(old.seen, article.seen)
                old.isArticle = article.isArticle
                known[article.url] = old
            } else {
                known[article.url] = article
            }
        }
        site.feed = checked.feed ?? site.feed
        site.articles = Array(known.values.sorted { $0.date > $1.date }.prefix(Self.keep))
        sites[index] = site
    }
}

/// Reading a site: its feed, its page's article links, an article's title and date.
public enum SiteReader {
    /// The most article pages read in one check (each one is a request).
    public static let detailLimit = 8

    /// The address as a URL (`https://` added when missing).
    public static func normalized(_ text: String) throws -> URL {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.lowercased().hasPrefix("http://"), !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed), let host = url.host, host.contains(".") else {
            throw VideoDigestError.source("This is not a site's address. Give it as anthropic.com/news, for example.")
        }
        return url
    }

    static func get(_ url: URL, http: WebSearchTool.HTTP) async throws -> (text: String, url: URL) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await http(request)
        guard (200..<300).contains(response.statusCode) else {
            throw VideoDigestError.source("\(url.host ?? "The site") answered HTTP \(response.statusCode).")
        }
        return (String(decoding: data, as: UTF8.self), response.url ?? url)
    }

    /// A new site to follow, with what it has now: the articles found at
    /// once are not new (except those with their own date).
    public static func discover(_ text: String, now: Date = Date(), http: @escaping WebSearchTool.HTTP = WebSearchTool.live) async throws -> WatchedSite {
        let address = try normalized(text)
        let (page, final) = try await get(address, http: http)
        var site: WatchedSite
        if isFeed(page) {
            site = WatchedSite(address: address.absoluteString, name: Feed.parse(page).title ?? (address.host ?? ""), feed: final.absoluteString, since: now)
        } else {
            let name = meta("og:site_name", in: page) ?? title(of: page).map(siteName) ?? (address.host ?? "")
            site = WatchedSite(address: address.absoluteString, name: name.isEmpty ? (address.host ?? "") : name, feed: feedLink(in: page, base: final)?.absoluteString, since: now)
        }
        return try await check(site, now: now, page: site.feed == nil ? (page, final) : nil, http: http)
    }

    /// The site with what it has now merged in.
    public static func check(_ site: WatchedSite, now: Date = Date(), page given: (text: String, url: URL)? = nil, http: @escaping WebSearchTool.HTTP = WebSearchTool.live) async throws -> WatchedSite {
        var site = site
        let first = site.articles.isEmpty
        var known = Set(site.articles.map(\.url))
        var added: [SiteArticle] = []
        if let feed = site.feed, let url = URL(string: feed) {
            let parsed = Feed.parse(try await get(url, http: http).text)
            guard !parsed.items.isEmpty || parsed.isFeed else {
                throw VideoDigestError.source("The feed of \(site.name) could not be read.")
            }
            for item in parsed.items where known.insert(item.url).inserted {
                // Undated ones already there when the site was followed are not new.
                added.append(SiteArticle(url: item.url, title: item.title, published: item.published, seen: first && item.published == nil ? .distantPast : now))
            }
            // A newer title or date of a known one.
            for item in parsed.items {
                if let index = site.articles.firstIndex(where: { $0.url == item.url }) {
                    site.articles[index].title = item.title.isEmpty ? site.articles[index].title : item.title
                    site.articles[index].published = item.published ?? site.articles[index].published
                }
            }
        } else {
            guard let base = URL(string: site.address) else {
                throw VideoDigestError.source("The address of \(site.name) is not valid.")
            }
            let page: (text: String, url: URL)
            if let given {
                page = given
            } else {
                page = try await get(base, http: http)
            }
            let links = articleLinks(in: page.text, base: page.url)
            guard !links.isEmpty else {
                throw VideoDigestError.source("No article links can be read from the page of \(site.name): the site may draw it with JavaScript. Give the address of its RSS or Atom feed, if it has one.")
            }
            let unread = Array(links.filter { !known.contains($0) }.prefix(detailLimit))
            let details = await withTaskGroup(of: (Int, String, Details?).self) { group -> [(String, Details?)] in
                for (index, link) in unread.enumerated() {
                    group.addTask {
                        guard let url = URL(string: link) else { return (index, link, nil) }
                        let page = try? await get(url, http: http)
                        return (index, link, page.map { details(of: $0.text) })
                    }
                }
                var collected: [(Int, String, Details?)] = []
                for await item in group { collected.append(item) }
                return collected.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
            }
            for (link, found) in details {
                // A page that could not be read is tried again next time.
                guard let found else { continue }
                known.insert(link)
                added.append(SiteArticle(url: link, title: found.title, published: found.published, seen: now, isArticle: found.published != nil))
            }
        }
        site.articles = Array((added + site.articles).sorted { $0.date > $1.date }.prefix(WatchedSites.keep))
        return site
    }

    // MARK: Pages

    struct Details: Equatable {
        var title: String
        var published: Date?
    }

    /// An article page's title and the date it gives.
    static func details(of page: String) -> Details {
        let title = meta("og:title", in: page) ?? self.title(of: page) ?? ""
        let raw = meta("article:published_time", in: page)
            ?? first(#""datePublished"\s*:\s*"([^"]+)""#, in: page)
            ?? first(#"<time[^>]*date[tT]ime="([^"]+)""#, in: page)
        return Details(title: title, published: raw.flatMap(date))
    }

    static func isFeed(_ text: String) -> Bool {
        let head = text.prefix(600).lowercased()
        return head.contains("<rss") || head.contains("<feed") || head.contains("<rdf:rdf")
    }

    /// The page's own RSS or Atom feed, from its `<link rel="alternate">`.
    static func feedLink(in page: String, base: URL) -> URL? {
        for tag in all(#"<link\b[^>]*>"#, in: page) {
            let lower = tag.lowercased()
            guard lower.contains("alternate"), lower.contains("application/rss+xml") || lower.contains("application/atom+xml"),
                  let href = first(#"href\s*=\s*["']([^"']+)["']"#, in: tag) else { continue }
            if let url = URL(string: decode(href), relativeTo: base)?.absoluteURL {
                return url
            }
        }
        return nil
    }

    /// The addresses under the page's own path that the page points to, in order:
    /// anthropic.com/news gives anthropic.com/news/…, never its other pages.
    static func articleLinks(in page: String, base: URL) -> [String] {
        guard let host = base.host?.lowercased() else { return [] }
        var prefix = base.path
        if !prefix.hasSuffix("/") { prefix += "/" }
        let skipped = ["/page/", "/tag/", "/tags/", "/category/", "/categories/", "/author/", "/authors/", "/feed", "/rss", "/search", "/topics/"]
        var seen = Set<String>()
        var links: [String] = []
        for href in all(#"href\s*=\s*["']([^"'#]+)["'#]"#, in: page, group: 1) {
            guard let url = URL(string: decode(href), relativeTo: base)?.absoluteURL,
                  url.scheme?.hasPrefix("http") == true,
                  url.host?.lowercased().replacingOccurrences(of: "www.", with: "") == host.replacingOccurrences(of: "www.", with: "") else { continue }
            let path = url.path
            guard path.hasPrefix(prefix), path.count > prefix.count,
                  !skipped.contains(where: { path.lowercased().contains($0) }),
                  !path.lowercased().hasSuffix(".xml"), !path.lowercased().hasSuffix(".jpg"), !path.lowercased().hasSuffix(".png"), !path.lowercased().hasSuffix(".css"), !path.lowercased().hasSuffix(".js") else { continue }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            components?.fragment = nil
            guard let clean = components?.url?.absoluteString, seen.insert(clean).inserted else { continue }
            links.append(clean)
        }
        return links
    }

    static func title(of page: String) -> String? {
        first(#"<title[^>]*>([^<]*)</title>"#, in: page).map(decode).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "News \ Anthropic" → "Anthropic"; a page title without a separator stays.
    static func siteName(_ title: String) -> String {
        for separator in [" \\ ", " | ", " – ", " — ", " - "] where title.contains(separator) {
            return title.components(separatedBy: separator).last?.trimmingCharacters(in: .whitespaces) ?? title
        }
        return title
    }

    static func meta(_ name: String, in page: String) -> String? {
        for tag in all(#"<meta\b[^>]*>"#, in: page) {
            let lower = tag.lowercased()
            guard lower.contains("\"\(name)\"") || lower.contains("'\(name)'") else { continue }
            if let content = first(#"content\s*=\s*"([^"]*)""#, in: tag) ?? first(#"content\s*=\s*'([^']*)'"#, in: tag) {
                let text = decode(content).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
        }
        return nil
    }

    static func date(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime], [.withFullDate]] {
            iso.formatOptions = options
            if let date = iso.date(from: trimmed) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        if trimmed.count >= 10, let day = iso.date(from: String(trimmed.prefix(10))) {
            return day
        }
        return nil
    }

    static func decode(_ text: String) -> String {
        var result = text
        for (entity, character) in [("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&#8217;", "’"), ("&#8216;", "‘"), ("&#8220;", "“"), ("&#8221;", "”"), ("&#8211;", "–"), ("&#8212;", "—"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }

    static func first(_ pattern: String, in text: String) -> String? {
        all(pattern, in: text, group: 1).first
    }

    static func all(_ pattern: String, in text: String, group: Int = 0) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard match.numberOfRanges > group, let range = Range(match.range(at: group), in: text) else { return nil }
            return String(text[range])
        }
    }

    // MARK: Feeds

    /// An RSS (0.9x, 1.0, 2.0) or Atom feed.
    public struct Feed: Equatable {
        public struct Item: Equatable {
            public var title: String
            public var url: String
            public var published: Date?
        }

        public var title: String?
        public var items: [Item] = []
        /// The text was a feed (perhaps with no items yet).
        public var isFeed = false

        public static func parse(_ text: String) -> Feed {
            let reader = FeedReader()
            let parser = XMLParser(data: Data(text.utf8))
            parser.delegate = reader
            parser.parse()
            return reader.feed
        }
    }

    private final class FeedReader: NSObject, XMLParserDelegate {
        var feed = Feed()
        private var item: Feed.Item?
        private var text = ""
        private var depth = 0
        private var inItem = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let element = name.lowercased()
            text = ""
            if ["rss", "feed", "rdf:rdf", "channel"].contains(element) {
                feed.isFeed = true
            }
            if element == "item" || element == "entry" {
                inItem = true
                item = Feed.Item(title: "", url: "", published: nil)
            }
            // Atom: <link href="…" rel="alternate"/> (no rel is alternate).
            if element == "link", let href = attributes["href"], inItem, item?.url.isEmpty == true {
                let rel = attributes["rel"] ?? "alternate"
                if rel == "alternate" {
                    item?.url = href
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let element = name.lowercased()
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if inItem {
                switch element {
                case "title": item?.title = SiteReader.decode(value)
                case "link" where !value.isEmpty && item?.url.isEmpty == true: item?.url = value
                case "guid" where item?.url.isEmpty == true && value.hasPrefix("http"): item?.url = value
                case "pubdate", "published", "dc:date", "updated":
                    if item?.published == nil {
                        item?.published = SiteReader.date(value)
                    }
                case "item", "entry":
                    if let item, !item.url.isEmpty {
                        feed.items.append(item)
                    }
                    item = nil
                    inItem = false
                default: break
                }
            } else if element == "title", feed.title == nil, !value.isEmpty {
                feed.title = SiteReader.decode(value)
            }
            text = ""
        }
    }
}

/// How much material (transcripts, articles) a conversation has taken in,
/// shared by the toolboxes that add it, against `VideoConversationContext.tokenLimit`.
public final class ConversationBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var used = 0

    public init() {}

    /// Takes `tokens` when they fit; false when they do not. `first`: nothing was taken yet.
    func take(_ tokens: Int) -> (fits: Bool, first: Bool) {
        lock.withLock {
            guard used + tokens <= VideoConversationContext.tokenLimit else { return (false, used == 0) }
            used += tokens
            return (true, used == tokens)
        }
    }
}

/// The agent's tools for the followed sites (FR-102): follow one, list its
/// new articles, read one to talk about it.
public final class SiteTools: LiveVoiceToolbox, @unchecked Sendable {
    /// Reads an article's text (the web search's page reader).
    public typealias Read = @Sendable (_ url: String) async throws -> String

    /// The most articles in one list.
    static let listLimit = 30
    /// The most characters of one article given to the model.
    static let articleCharacters = 40_000

    private let library: URL
    private let read: Read
    private let http: WebSearchTool.HTTP
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var listed: [(site: String, article: SiteArticle)] = []
    private var listedSites: [WatchedSite] = []
    private let budget: ConversationBudget

    /// The sites changed: lists on screen are stale.
    public var onChanged: (@Sendable () -> Void)?

    public init(library: URL, read: @escaping Read, budget: ConversationBudget = ConversationBudget(), http: @escaping WebSearchTool.HTTP = WebSearchTool.live, now: @escaping @Sendable () -> Date = { Date() }) {
        self.library = library
        self.budget = budget
        self.read = read
        self.http = http
        self.now = now
    }

    private static let whichSite: [LiveVoiceTool.Parameter] = [
        .init(name: "number", type: "integer", description: "The site's number in the latest list_sites."),
        .init(name: "site", type: "string", description: "The site's name or address.")
    ]

    public static let own = [
        LiveVoiceTool(
            name: "follow_site",
            description: "Adds a web site to the ones the user follows, so that its new articles appear in new_articles. Give the address of the page that lists its articles (for example anthropic.com/news) or of its RSS feed. It reads the site at once and returns its latest articles.",
            parameters: [.init(name: "address", type: "string", description: "The address, as the user gave it or as you know it.")],
            required: ["address"]
        ),
        LiveVoiceTool(name: "forget_site", description: "Stops following a site.", parameters: whichSite, required: []),
        LiveVoiceTool(name: "list_sites", description: "The sites the user follows, numbered, with their addresses.", parameters: [], required: []),
        LiveVoiceTool(
            name: "new_articles",
            description: "Reads the followed sites now and lists the articles published (or, for a site that gives no dates, first seen) in the last days, newest first, numbered.",
            parameters: [
                .init(name: "days", type: "integer", description: "How many days back to look, as the user asked."),
                .init(name: "site", type: "string", description: "Only this site (its name or address).")
            ],
            required: ["days"]
        ),
        LiveVoiceTool(
            name: "open_article",
            description: "Reads an article of the latest new_articles list and returns its text, to talk about it. Say that you are reading it before you call.",
            parameters: [.init(name: "number", type: "integer", description: "The article's number in the latest new_articles list.")],
            required: ["number"]
        )
    ]

    public var tools: [LiveVoiceTool] { Self.own }

    public static let instruction = [
        "You also follow web sites for the user (follow_site, forget_site, list_sites) and tell them what is new on them (new_articles), as you do for channels. To talk about an article, read it first with open_article, then base every answer about it on its text, and say when the text does not cover a question.",
        "When you list articles, say at most five at a time: the title, the site and the date, with their numbers. Never name an article, a site or a date that a tool did not give you."
    ].joined(separator: "\n")

    public func run(name: String, arguments: String) async -> String {
        do {
            let given = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            let answer: [String: Any]
            switch name {
            case "follow_site": answer = try await follow(given)
            case "forget_site":
                let site = try site(given)
                try WatchedSites.update(library) { $0.remove(site.address) }
                onChanged?()
                answer = ["done": "\(site.name) is no longer followed."]
            case "list_sites": answer = try list()
            case "new_articles": answer = try await newArticles(given)
            case "open_article": answer = try await open(given)
            default: throw VideoDigestError.source("Unknown tool: \(name)")
            }
            return LiveVoiceWire.json(answer)
        } catch {
            return LiveVoiceWire.json(["error": error.localizedDescription])
        }
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func follow(_ given: [String: Any]) async throws -> [String: Any] {
        guard let address = (given["address"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else {
            throw VideoDigestError.source("follow_site needs the site's address.")
        }
        let site = try await SiteReader.discover(address, now: now(), http: http)
        try WatchedSites.update(library) { $0.follow(site) }
        onChanged?()
        let latest = site.articles.filter(\.isArticle).prefix(3).map { article -> [String: Any] in
            var entry: [String: Any] = ["title": article.title]
            if let published = article.published { entry["published"] = Self.day.string(from: published) }
            return entry
        }
        var answer: [String: Any] = ["done": "\(site.name) is now followed.", "read_from": site.feed == nil ? "its page" : "its feed", "latest_articles": latest]
        if site.feed == nil, latest.isEmpty {
            answer["warning"] = "None of the article pages read gave a date, so new articles of this site cannot be told apart: tell the user, and ask for the site's RSS feed address if it has one."
        }
        return answer
    }

    private func list() throws -> [String: Any] {
        let sites = try WatchedSites.load(library).sites
        lock.withLock { listedSites = sites }
        if sites.isEmpty {
            return ["sites": [], "note": "The user follows no site yet."]
        }
        return ["sites": sites.enumerated().map { ["number": $0.offset + 1, "name": $0.element.name, "address": $0.element.address] }]
    }

    private func site(_ given: [String: Any]) throws -> WatchedSite {
        let sites = try WatchedSites.load(library).sites
        if let number = (given["number"] as? NSNumber)?.intValue {
            let listed = lock.withLock { listedSites }
            guard listed.indices.contains(number - 1) else {
                throw VideoDigestError.source("The latest list_sites has no site number \(number).")
            }
            guard let site = sites.first(where: { $0.address == listed[number - 1].address }) else {
                throw VideoDigestError.source("That site is no longer followed.")
            }
            return site
        }
        guard let text = (given["site"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw VideoDigestError.source("Say which site: its number in list_sites, its name or its address.")
        }
        return try Self.match(text, in: sites)
    }

    static func match(_ text: String, in sites: [WatchedSite]) throws -> WatchedSite {
        let bare = { (value: String) in
            value.lowercased().replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "www.", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        let wanted = bare(text)
        let exact = sites.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame || bare($0.address) == wanted }
        let close = exact.isEmpty ? sites.filter { $0.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil || bare($0.address).contains(wanted) } : exact
        guard close.count == 1 else {
            throw VideoDigestError.source(close.isEmpty
                ? "No followed site matches “\(text)”."
                : "More than one site matches “\(text)”: \(close.map(\.name).joined(separator: ", ")). Ask which one.")
        }
        return close[0]
    }

    private func newArticles(_ given: [String: Any]) async throws -> [String: Any] {
        guard let days = (given["days"] as? NSNumber)?.intValue, days >= 1 else {
            throw VideoDigestError.source("new_articles needs the number of days to look back (1 or more).")
        }
        var sites = try WatchedSites.load(library).sites
        if let text = (given["site"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            sites = [try Self.match(text, in: sites)]
        }
        if sites.isEmpty {
            return ["articles": [], "note": "The user follows no site yet: offer to add one (follow_site)."]
        }
        let now = now()
        let http = self.http
        var problems: [String] = []
        var checked: [WatchedSite] = []
        await withTaskGroup(of: (WatchedSite, Result<WatchedSite, Error>).self) { group in
            for site in sites {
                group.addTask {
                    do { return (site, .success(try await SiteReader.check(site, now: now, http: http))) } catch { return (site, .failure(error)) }
                }
            }
            for await (site, result) in group {
                switch result {
                case .success(let site): checked.append(site)
                case .failure(let error):
                    problems.append(error.localizedDescription)
                    checked.append(site)
                }
            }
        }
        try WatchedSites.update(library) { kept in checked.forEach { kept.merge($0) } }
        onChanged?()
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let found = checked.flatMap { site in site.articles.filter { $0.isArticle && $0.date >= cutoff }.map { (site: site.name, article: $0) } }
            .sorted { $0.article.date > $1.article.date }
            .prefix(Self.listLimit)
        let list = Array(found)
        lock.withLock { listed = list }
        var answer: [String: Any] = [
            "articles": list.enumerated().map { index, item -> [String: Any] in
                var entry: [String: Any] = ["number": index + 1, "title": item.article.title, "site": item.site]
                if let published = item.article.published {
                    entry["published"] = Self.day.string(from: published)
                } else {
                    entry["first_seen"] = Self.day.string(from: item.article.seen)
                }
                return entry
            }
        ]
        if list.isEmpty {
            answer["note"] = "Nothing new in the last \(days) days."
        }
        if !problems.isEmpty {
            answer["problems"] = problems
        }
        return answer
    }

    private func open(_ given: [String: Any]) async throws -> [String: Any] {
        let list = lock.withLock { listed }
        guard let number = (given["number"] as? NSNumber)?.intValue, list.indices.contains(number - 1) else {
            throw VideoDigestError.source("Give the article's number in the latest new_articles list (call it first).")
        }
        let item = list[number - 1]
        var text = try await read(item.article.url)
        if text.count > Self.articleCharacters {
            text = String(text.prefix(Self.articleCharacters)) + "\n[cut: the article is longer]"
        }
        guard budget.take(VideoConversationContext.estimatedTokens(text)).fits else {
            throw VideoDigestError.noTranscript("There is no room left in this conversation for another article: the user must end it and start a new one.")
        }
        var answer: [String: Any] = ["title": item.article.title, "site": item.site, "address": item.article.url, "text": text]
        if let published = item.article.published {
            answer["published"] = Self.day.string(from: published)
        }
        return answer
    }
}
