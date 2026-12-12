import Foundation

/// Ends the conversation going on and starts another (FR-113): a new one
/// (nil), or an earlier one, continued. The app gives it.
public protocol ConversationSwitch: Sendable {
    func switchTo(_ saved: VideoConversationRecord.Saved?) async
}

/// The agent's tools for its own saved conversations (FR-113): listing
/// them, reading one to answer about it, deleting one, and, where the app
/// can switch, starting a new conversation or going on with an earlier one.
public final class ConversationTools: LiveVoiceToolbox, @unchecked Sendable {
    /// The most conversations in one list.
    static let listLimit = 30
    /// The most of a conversation's text in one answer, in characters; the rest comes in parts.
    static let textLimit = 8_000

    private let folder: URL
    private let library: URL?
    private let switcher: ConversationSwitch?
    private let lock = NSLock()
    /// The files listed so far, each under the number it was given.
    private var listed: [String] = []
    private var current: String?
    /// A conversation was deleted.
    public var onChanged: (@Sendable () -> Void)?

    /// `folder`: where the agent's conversations are kept. `library`: the
    /// videos' library, whose videos keep copies of them. `switcher`: nil
    /// where the app cannot change the conversation going on.
    public init(folder: URL, library: URL?, switcher: ConversationSwitch?) {
        self.folder = folder
        self.library = library
        self.switcher = switcher
    }

    /// The file of the conversation going on: it is not deleted or continued.
    public var currentFile: URL? {
        get { lock.withLock { current.map { URL(fileURLWithPath: $0) } } }
        set { lock.withLock { current = newValue?.standardizedFileURL.path } }
    }

    private static let which = LiveVoiceTool.Parameter(name: "conversation", type: "integer", description: "The conversation's number, as list_conversations gave it.")

    static let reading = [
        LiveVoiceTool(
            name: "list_conversations",
            description: "Lists the user's earlier conversations with you, the latest first, numbered, each with its title, when it was last spoken in and how long it is. With `about`, only those where these words were said.",
            parameters: [.init(name: "about", type: "string", description: "Words to look for in what was said and in the titles. Leave it out for all conversations.")],
            required: []
        ),
        LiveVoiceTool(
            name: "read_conversation",
            description: "Gives what was said in an earlier conversation, so that you can answer about it. A long one comes in parts; the answer says when there is more.",
            parameters: [which, .init(name: "part", type: "integer", description: "Which part of a long conversation: 1 is its beginning. Give it only to go on.")],
            required: ["conversation"]
        ),
        LiveVoiceTool(
            name: "delete_conversation",
            description: "Deletes an earlier conversation for good. Only after the user asked for it and said yes to the one you named.",
            parameters: [which],
            required: ["conversation"]
        )
    ]

    static let switching = [
        LiveVoiceTool(
            name: "new_conversation",
            description: "Ends this conversation (it is kept) and starts a new, empty one. Only when the user asks for a new conversation.",
            parameters: [],
            required: []
        ),
        LiveVoiceTool(
            name: "continue_conversation",
            description: "Ends this conversation (it is kept) and goes on with an earlier one, which you will then have before you. Only when the user asks to go on with it.",
            parameters: [which],
            required: ["conversation"]
        )
    ]

    public var tools: [LiveVoiceTool] { Self.reading + (switcher == nil ? [] : Self.switching) }

    public var instruction: String {
        var lines = [
            "You can look at the user's earlier conversations with you: list_conversations lists them, the latest first, and with `about` finds those where something was said; read_conversation gives what was said in one. Use them when the user asks what you talked about before or speaks of an earlier conversation. Say a conversation by its title and its day, not by its number.",
            "delete_conversation deletes a conversation for good. Call it only when the user asks: first say the title and the day of the one you mean, wait for the user's yes, and then call it. One at a time. The conversation going on cannot be deleted."
        ]
        if switcher != nil {
            lines.append("new_conversation ends this conversation and starts a new one; continue_conversation ends it and goes on with an earlier one. Call them only when the user asks. First say in a few words what you are doing, then call the tool: after it this conversation is over, so say nothing more.")
        }
        return lines.joined(separator: "\n")
    }

    public func run(name: String, arguments: String) async -> String {
        do {
            let given = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            let answer: [String: Any]
            switch name {
            case "list_conversations": answer = list(given)
            case "read_conversation": answer = try read(given)
            case "delete_conversation": answer = try delete(given)
            case "new_conversation":
                guard let switcher else { throw VideoDigestError.source("A new conversation cannot be started from here.") }
                await switcher.switchTo(nil)
                answer = ["done": "This conversation ends now and a new one starts. Say nothing more."]
            case "continue_conversation":
                guard let switcher else { throw VideoDigestError.source("Another conversation cannot be continued from here.") }
                let saved = try other(given, to: "continue")
                await switcher.switchTo(saved)
                answer = ["done": "This conversation ends now and “\(Self.name(saved.record))” goes on. Say nothing more."]
            default: throw VideoDigestError.source("Unknown tool: \(name)")
            }
            return LiveVoiceWire.json(answer)
        } catch {
            return LiveVoiceWire.json(["error": error.localizedDescription])
        }
    }

    // MARK: The conversations

    private func number(of file: URL) -> Int {
        let path = file.standardizedFileURL.path
        return lock.withLock {
            if let index = listed.firstIndex(of: path) {
                return index + 1
            }
            listed.append(path)
            return listed.count
        }
    }

    private func isCurrent(_ file: URL) -> Bool {
        lock.withLock { current } == file.standardizedFileURL.path
    }

    /// The conversation of a number, read from its file as it is now.
    private func saved(_ given: [String: Any]) throws -> VideoConversationRecord.Saved {
        let known = lock.withLock { listed }
        guard let number = given["conversation"] as? Int, known.indices.contains(number - 1) else {
            throw VideoDigestError.source("Give the conversation's number, as list_conversations gave it (call it first).")
        }
        let file = URL(fileURLWithPath: known[number - 1])
        guard let record = try? VideoDigestInbox.decoder.decode(VideoConversationRecord.self, from: Data(contentsOf: file)) else {
            throw VideoDigestError.source("This conversation is no longer kept.")
        }
        return .init(file: file, record: record)
    }

    /// An earlier conversation, never the one going on.
    private func other(_ given: [String: Any], to what: String) throws -> VideoConversationRecord.Saved {
        let saved = try saved(given)
        guard !isCurrent(saved.file) else {
            throw VideoDigestError.source("That is the conversation going on now: you cannot \(what) it.")
        }
        return saved
    }

    private static func name(_ record: VideoConversationRecord) -> String {
        (record.title ?? "").isEmpty ? "the conversation of \(day.string(from: record.lastActive))" : record.title!
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    /// What the user and the model said, without the tools' lines.
    private static func said(_ record: VideoConversationRecord) -> [String] {
        record.turns.compactMap { turn -> String? in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard turn.role != .tool, !text.isEmpty else { return nil }
            return (turn.role == .user ? "User: " : "You: ") + text
        }
    }

    private func list(_ given: [String: Any]) -> [String: Any] {
        let words = Self.plain(given["about"] as? String ?? "").split { !($0.isLetter || $0.isNumber) }.map(String.init)
        let all = VideoConversationRecord.all(in: folder)
        let found = words.isEmpty ? all : all.filter { saved in
            let text = Self.plain(([saved.record.title ?? ""] + Self.said(saved.record)).joined(separator: "\n"))
            return words.allSatisfy(text.contains)
        }
        var answer: [String: Any] = ["conversations": found.prefix(Self.listLimit).map { saved -> [String: Any] in
            var entry: [String: Any] = [
                "number": number(of: saved.file),
                "last_spoken": Self.day.string(from: saved.record.lastActive),
                "turns": saved.record.turns.filter { $0.role != .tool }.count
            ]
            if let title = saved.record.title, !title.isEmpty {
                entry["title"] = title
            } else if let first = Self.said(saved.record).first {
                entry["begins"] = String(first.prefix(120))
            }
            if isCurrent(saved.file) {
                entry["this_one"] = true
            }
            return entry
        }]
        if found.isEmpty {
            answer["note"] = words.isEmpty ? "No conversation is kept." : "No conversation has these words; try other words, or list them all."
        } else if found.count > Self.listLimit {
            answer["note"] = "\(found.count - Self.listLimit) older conversations are not listed: give `about` to find one."
        }
        return answer
    }

    private func read(_ given: [String: Any]) throws -> [String: Any] {
        let saved = try saved(given)
        let text = Self.said(saved.record).joined(separator: "\n")
        let parts = max(1, (text.count + Self.textLimit - 1) / Self.textLimit)
        let part = given["part"] as? Int ?? 1
        guard (1...parts).contains(part) else {
            throw VideoDigestError.source("This conversation has \(parts) part\(parts == 1 ? "" : "s").")
        }
        var answer: [String: Any] = [
            "conversation": Self.name(saved.record),
            "last_spoken": Self.day.string(from: saved.record.lastActive),
            "said": String(text.dropFirst((part - 1) * Self.textLimit).prefix(Self.textLimit))
        ]
        if parts > 1 {
            answer["part"] = "\(part) of \(parts)"
            if part < parts {
                answer["more"] = "It goes on: call read_conversation with part \(part + 1) for the rest."
            }
        }
        return answer
    }

    private func delete(_ given: [String: Any]) throws -> [String: Any] {
        let saved = try other(given, to: "delete")
        try VideoConversationRecord.delete(saved, copiesIn: library)
        onChanged?()
        return ["done": "Deleted: \(Self.name(saved.record))."]
    }
}
