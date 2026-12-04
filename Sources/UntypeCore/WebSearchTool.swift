import Foundation

/// How much a web search gives back to the model (FR-90). No setting has a
/// default: a missing one is named.
public struct WebSearchSettings: Sendable, Equatable {
    public static let keyKey = "TAVILY_API_KEY"
    public static let resultsKey = "UNTYPE_WEB_SEARCH_RESULTS"
    public static let contentsKey = "UNTYPE_WEB_SEARCH_CONTENTS"
    public static let charactersKey = "UNTYPE_WEB_SEARCH_CONTENT_CHARACTERS"

    /// How many results the list has.
    public var results: Int
    /// For how many of the first results the page content comes with the list.
    public var contents: Int
    /// The most characters of one page's content.
    public var characters: Int

    public init(results: Int, contents: Int, characters: Int) throws {
        guard (1...20).contains(results) else {
            throw VideoDigestError.configuration("\(Self.resultsKey) must be between 1 and 20.")
        }
        guard (0...results).contains(contents) else {
            throw VideoDigestError.configuration("\(Self.contentsKey) must be between 0 and \(Self.resultsKey) (\(results)).")
        }
        guard characters >= 500 else {
            throw VideoDigestError.configuration("\(Self.charactersKey) must be at least 500.")
        }
        self.results = results
        self.contents = contents
        self.characters = characters
    }

    /// The three numbers from the environment; `missing` gets the keys that are not set.
    public static func load(_ environment: [String: String], missing: inout [String]) throws -> WebSearchSettings? {
        var numbers: [Int] = []
        for key in [resultsKey, contentsKey, charactersKey] {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                missing.append(key)
                continue
            }
            guard let number = Int(raw) else {
                throw VideoDigestError.configuration("\(key) is not a whole number: \(raw)")
            }
            numbers.append(number)
        }
        guard numbers.count == 3 else {
            return nil
        }
        return try WebSearchSettings(results: numbers[0], contents: numbers[1], characters: numbers[2])
    }
}

/// Web search for a voice model (FR-90): `web_search` gives a numbered list
/// of results with the page content of the first ones; `web_page` gives the
/// content of another listed result. Search and page reading by Tavily.
/// One instance per conversation: it remembers which addresses it listed.
public final class WebSearchTool: LiveVoiceToolbox, @unchecked Sendable {
    public var tools: [LiveVoiceTool] { Self.tools }

    public typealias HTTP = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public static let tools = [
        LiveVoiceTool(
            name: "web_search",
            description: "Search the web. Returns a numbered list of results (title, address, short extract) and the page content of the first ones. Use it for what the video's transcript does not cover or for newer information.",
            parameters: [.init(name: "query", type: "string", description: "The search terms, in the language most likely to find good results.")],
            required: ["query"]
        ),
        LiveVoiceTool(
            name: "web_page",
            description: "Get the page content of one result of an earlier web_search whose content was not returned. Give the result's number in the latest search, or its address exactly as listed. Only results that a web_search listed in this conversation are accepted.",
            parameters: [
                .init(name: "number", type: "integer", description: "The result's number in the latest web_search."),
                .init(name: "url", type: "string", description: "The result's address, exactly as web_search listed it.")
            ],
            required: []
        )
    ]

    public static let live: HTTP = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw VideoDigestError.source("The web search gave no HTTP answer.")
        }
        return (data, http)
    }

    private let apiKey: String
    private let lock = NSLock()
    private var current: WebSearchSettings
    private var listed: Set<String> = []
    private var latest: [String] = []
    private let http: HTTP

    public init(apiKey: String, settings: WebSearchSettings, http: @escaping HTTP = WebSearchTool.live) {
        self.apiKey = apiKey
        current = settings
        self.http = http
    }

    /// In force from the next call.
    public var settings: WebSearchSettings {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    /// Runs a tool call; the answer is a JSON object (`{"error": …}` when it failed).
    public func run(name: String, arguments: String) async -> String {
        do {
            let given = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            switch name {
            case "web_search": return LiveVoiceWire.json(try await search(given))
            case "web_page": return LiveVoiceWire.json(try await page(given))
            default: throw VideoDigestError.source("Unknown tool: \(name)")
            }
        } catch {
            return LiveVoiceWire.json(["error": error.localizedDescription])
        }
    }

    /// YouTube videos about a topic published in about the last `days`
    /// days, as the web search finds them (FR-91): ids and titles only.
    public func youtube(_ topic: String, days: Int) async throws -> [(id: String, title: String)] {
        let range = days <= 1 ? "day" : days <= 7 ? "week" : days <= 31 ? "month" : "year"
        let answer = try await call("search", ["query": topic, "max_results": settings.results, "include_domains": ["youtube.com"], "time_range": range])
        var seen = Set<String>()
        return (answer["results"] as? [[String: Any]] ?? []).compactMap { result -> (id: String, title: String)? in
            guard let address = result["url"] as? String, address.contains("watch"), let id = YouTubeVideo.videoID(from: address), seen.insert(id).inserted else { return nil }
            let title = (result["title"] as? String ?? id).replacingOccurrences(of: " - YouTube", with: "")
            return (id, title)
        }
    }

    private func search(_ arguments: [String: Any]) async throws -> [String: Any] {
        let settings = self.settings
        guard let query = (arguments["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            throw VideoDigestError.source("web_search needs a query.")
        }
        let answer = try await call("search", ["query": query, "max_results": settings.results])
        let results = Array((answer["results"] as? [[String: Any]] ?? []).prefix(settings.results))
        let addresses = results.compactMap { $0["url"] as? String }
        lock.withLock {
            listed.formUnion(addresses)
            latest = addresses
        }
        let content = try await contents(Array(addresses.prefix(settings.contents)), characters: settings.characters)
        let withContent = min(settings.contents, results.count)
        return [
            "query": query,
            "results": results.enumerated().map { index, result -> [String: Any] in
                var entry: [String: Any] = ["number": index + 1, "title": result["title"] as? String ?? "", "url": result["url"] as? String ?? "", "extract": result["content"] as? String ?? ""]
                if index < withContent {
                    entry["content"] = content[result["url"] as? String ?? ""] ?? "[the page could not be read]"
                }
                return entry
            },
            "note": "Content is included for the first \(withContent) of \(results.count) results; ask web_page for another one's content."
        ]
    }

    private func page(_ arguments: [String: Any]) async throws -> [String: Any] {
        let settings = self.settings
        let (listed, latest) = lock.withLock { (self.listed, self.latest) }
        var address = (arguments["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if address.isEmpty, let number = (arguments["number"] as? NSNumber)?.intValue {
            guard latest.indices.contains(number - 1) else {
                throw VideoDigestError.source("The latest web_search has no result number \(number).")
            }
            address = latest[number - 1]
        }
        guard !address.isEmpty else {
            throw VideoDigestError.source("web_page needs a result's number or address.")
        }
        guard listed.contains(address) else {
            throw VideoDigestError.source("This address is not among the results of a web_search in this conversation.")
        }
        guard let content = try await contents([address], characters: settings.characters)[address] else {
            throw VideoDigestError.source("The page could not be read.")
        }
        return ["url": address, "content": content]
    }

    /// The text of one page that the user chose elsewhere (an article of a
    /// followed site, FR-102), whole: the caller cuts it.
    public func read(_ address: String) async throws -> String {
        let answer = try await call("extract", ["urls": [address]])
        guard let text = (answer["results"] as? [[String: Any]])?.first?["raw_content"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VideoDigestError.source("The article could not be read.")
        }
        return text
    }

    /// The page text of each address that could be read, cut at `characters`.
    private func contents(_ addresses: [String], characters: Int) async throws -> [String: String] {
        guard !addresses.isEmpty else {
            return [:]
        }
        let answer = try await call("extract", ["urls": addresses])
        var found: [String: String] = [:]
        for result in answer["results"] as? [[String: Any]] ?? [] {
            guard let address = result["url"] as? String, let text = result["raw_content"] as? String else { continue }
            found[address] = text.count > characters ? String(text.prefix(characters)) + "\n[cut: \(characters) of \(text.count) characters]" : text
        }
        return found
    }

    private func call(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://api.tavily.com/" + path)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 40
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await http(request)
        guard (200..<300).contains(response.statusCode), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw VideoDigestError.source("The web search failed (HTTP \(response.statusCode)).")
        }
        return object
    }
}
