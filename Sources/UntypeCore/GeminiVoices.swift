import Foundation

/// A preset voice of the Gemini Live models (FR-109), as the service lists it.
public struct GeminiVoice: Codable, Sendable, Equatable, Identifiable {
    /// What is sent as the voice's name, e.g. `el-gr-tutor-2` or `kore`.
    public var id: String
    public var name: String
    /// The language the voice was made for, e.g. `el-GR`.
    public var language: String
    public var accent: String
    public var gender: String
    public var pitch: String
    public var persona: String
    public var about: String

    public init(id: String, name: String, language: String, accent: String = "", gender: String = "", pitch: String = "", persona: String = "", about: String = "") {
        self.id = id
        self.name = name
        self.language = language
        self.accent = accent
        self.gender = gender
        self.pitch = pitch
        self.persona = persona
        self.about = about
    }

    enum CodingKeys: String, CodingKey {
        case id, accent, gender, pitch, persona
        case name = "display_name"
        case language = "language_code"
        case about = "description"
    }

    /// Only the id is needed: a record without the rest is still a voice.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        func text(_ key: CodingKeys) -> String {
            (try? values.decodeIfPresent(String.self, forKey: key)) ?? ""
        }
        name = text(.name).isEmpty ? id : text(.name)
        language = text(.language)
        accent = text(.accent)
        gender = text(.gender)
        pitch = text(.pitch)
        persona = text(.persona)
        about = text(.about)
    }

    /// "female, low" — what tells voices of one name apart.
    public var traits: String {
        [gender, pitch].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Whether each word typed in a search starts a word of the voice
    /// ("male" does not find the female ones); the id and the language
    /// are also found by any part of them.
    public func matches(_ search: String) -> Bool {
        let all = [name, accent, gender, pitch, persona, about].joined(separator: " ").lowercased()
        let words = all.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let codes = (id + " " + language).lowercased()
        return search.lowercased().split(separator: " ").allSatisfy { typed in
            codes.contains(typed) || words.contains { $0.hasPrefix(typed) }
        }
    }
}

/// The preset voices, read from the service (over 2,000; in pages).
public enum GeminiVoices {
    static let address = "https://generativelanguage.googleapis.com/v1beta/voices"

    private struct Page: Decodable {
        var voices: [Lenient]?
        var nextPageToken: String?
        var next_page_token: String?
    }

    /// A record that cannot be read is left out and the others are kept.
    private struct Lenient: Decodable {
        var voice: GeminiVoice?
        init(from decoder: Decoder) throws {
            voice = try? GeminiVoice(from: decoder)
        }
    }

    public static func request(page token: String?, apiKey: String) -> URLRequest {
        var components = URLComponents(string: address)!
        components.queryItems = [URLQueryItem(name: "type", value: "prebuilt"), URLQueryItem(name: "pageSize", value: "1000")]
        if let token, !token.isEmpty {
            components.queryItems?.append(URLQueryItem(name: "pageToken", value: token))
        }
        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    /// All the voices, by language and then by name.
    public static func list(apiKey: String, fetch: (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }) async throws -> [GeminiVoice] {
        var found: [GeminiVoice] = []
        var token: String?
        var pages = 0
        repeat {
            let (data, response) = try await fetch(request(page: token, apiKey: apiKey))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                throw VideoDigestError.output("The list of voices could not be read (HTTP \(status))\(message.map { ": \($0)" } ?? ".")")
            }
            guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
                throw VideoDigestError.output("The list of voices could not be read: the answer was not the expected one.")
            }
            found += (page.voices ?? []).compactMap(\.voice)
            token = page.nextPageToken ?? page.next_page_token
            pages += 1
        } while !(token ?? "").isEmpty && pages < 50
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }.sorted {
            ($0.language, $0.name.localizedLowercase, $0.id) < ($1.language, $1.name.localizedLowercase, $1.id)
        }
    }
}
