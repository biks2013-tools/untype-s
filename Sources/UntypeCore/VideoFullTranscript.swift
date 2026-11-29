import Foundation

/// What a video request makes (FR-88, plan-081).
public enum VideoDigestOutput: String, Codable, Sendable, CaseIterable {
    /// The digest of plan-080: key points, how it is said, sections, quotes, moments.
    case digest
    /// Everything said, punctuated and in sections, with the editor's notes.
    case transcript
    case both

    public var includesDigest: Bool { self != .transcript }
    public var includesTranscript: Bool { self != .digest }

    /// For pickers.
    public var title: String {
        switch self {
        case .digest: return "Digest"
        case .transcript: return "Full transcript"
        case .both: return "Both"
        }
    }

    /// The two outputs together.
    public func adding(_ other: VideoDigestOutput) -> VideoDigestOutput {
        self == other ? self : .both
    }
}

/// A transcript line of about 30 s, as the model sees it: `L17 [12:05] (Speaker 2) words`.
public struct VideoTranscriptLine: Codable, Sendable, Equatable {
    public var id: Int
    /// Seconds from the start of the video.
    public var start: Int
    public var speaker: String?
    public var text: String
}

/// One part of the transcript after the model's edit and the app's check,
/// saved as `<stem>.full-transcript.parts/NN.json` so a stopped run resumes.
public struct VideoTranscriptPart: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public var id: Int
        public var text: String
        /// false: the model's text was refused and the line is as transcribed.
        public var edited: Bool
    }

    public struct SectionStart: Codable, Sendable, Equatable {
        public var line: Int
        public var title: String
        public var note: String?
    }

    public var lines: [Line]
    /// Ids of the lines that start a paragraph.
    public var paragraphs: [Int]
    public var sections: [SectionStart]
}

/// The full transcript of a video: every word that was transcribed, in
/// sections with titles and the editor's notes (`<stem>.full-transcript.json`).
public struct VideoFullTranscript: Codable, Sendable, Equatable {
    public struct Paragraph: Codable, Sendable, Equatable {
        public var start: Int
        public var speaker: String?
        public var text: String
    }

    public struct Section: Codable, Sendable, Equatable {
        /// Empty for the lines before the first titled section.
        public var title: String
        public var note: String?
        public var start: Int
        public var paragraphs: [Paragraph]
    }

    public var sections: [Section]
    public var lineCount: Int
    /// Lines whose punctuation the model added and the check accepted.
    public var editedLines: Int
    /// Language of the titles and notes.
    public var language: String

    public var verbatimLines: Int { lineCount - editedLines }
}

public enum VideoTranscriptEditing {
    /// Characters of transcript per call: the answer repeats the text, and a
    /// call's answer is capped at 16 000 tokens (more per character in Greek).
    public static let partCharacters = 12_000

    /// The transcript as numbered lines of about 30 s (a new line at every
    /// change of speaker), the same cut as the digest's.
    public static func lines(_ segments: [MeetingSegment]) -> [VideoTranscriptLine] {
        var lines: [VideoTranscriptLine] = []
        var start = 0
        var speaker: String?
        var words: [String] = []
        func flush() {
            guard !words.isEmpty else { return }
            let who = speaker.map { $0.hasPrefix("spk:") ? String($0.dropFirst(4)) : $0 }
            lines.append(VideoTranscriptLine(id: lines.count, start: start / 1000, speaker: who, text: words.joined(separator: " ")))
            words.removeAll()
        }
        for segment in MeetingTranscriptFormat.ordered(segments) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if words.isEmpty {
                start = segment.startMs
                speaker = segment.speaker
            } else if segment.speaker != speaker || segment.startMs - start >= 30_000 {
                flush()
                start = segment.startMs
                speaker = segment.speaker
            }
            words.append(text)
        }
        flush()
        return lines
    }

    /// Consecutive lines of at most `maxCharacters` each.
    public static func parts(_ lines: [VideoTranscriptLine], maxCharacters: Int = partCharacters) -> [[VideoTranscriptLine]] {
        var parts: [[VideoTranscriptLine]] = []
        var current: [VideoTranscriptLine] = []
        var size = 0
        for line in lines {
            let length = line.text.count + 24
            if !current.isEmpty, size + length > maxCharacters {
                parts.append(current)
                current = []
                size = 0
            }
            current.append(line)
            size += length
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    static func render(_ line: VideoTranscriptLine) -> String {
        let who = line.speaker.map { " (Speaker \($0))" } ?? ""
        return "L\(line.id) [\(VideoDigestTime.label(line.start))]\(who) \(line.text)"
    }

    /// What the model may add or remove between words: spaces and these
    /// punctuation marks. Everything else (letters, accents, digits, `$`, `%`,
    /// `+`, `#`, `/`, the captions' `>>`) must stay as transcribed.
    static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:?!…—–-«»\"'‘’“”()[]"))

    /// The words of a text as compared: split at spaces and punctuation, in
    /// lower case ("Ήταν, λοιπόν!" and "ήταν λοιπόν" are the same words;
    /// "ηταν", "C" for "C++" and "20" for "$20" are not).
    public static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: separators).filter { !$0.isEmpty }
    }

    static func prompt(language: String) -> String {
        """
        You edit part of a video's transcript so it reads well, WITHOUT changing a single word.
        Each input line is: L<id> [time] (speaker) words. For every line, in the same order, give the same words with punctuation and capital letters added. Rules for "text":
        - keep every word, in the same order, spelled exactly as given, even when it looks misheard, repeated, a filler ("um", "εεε") or grammatically wrong;
        - never add, drop, merge, split, translate, correct or reorder words; never turn numbers into digits or digits into words;
        - only add punctuation (. , ; : ? ! — « » " ' ( )) and change letter case.
        Also mark where paragraphs start (line ids where a new thought begins; a paragraph is usually 2 to 6 lines) and where sections start (a new topic: about one section per 3 to 8 minutes of video). If this part is not the start of the video, open a section at its first line only when a new topic starts there. For each section give a short title and a note of one or two sentences for the reader (what the section is about, or context the listener needs). Write titles and notes in \(language); "text" stays in the language spoken.
        Answer with ONE JSON object and nothing else:
        {"lines":[{"id":17,"text":"…"}],"paragraphs":[17,21],"sections":[{"line":17,"title":"…","note":"…"}]}
        """
    }

    /// The model's answer for `part`, checked line by line; a line whose words
    /// differ from the transcript, or that the answer lacks, repeats or
    /// reorders, is kept as transcribed. An answer that cannot be read keeps
    /// the whole part as transcribed. Never throws: the transcript is never lost.
    public static func checked(_ answer: String?, part: [VideoTranscriptLine]) -> VideoTranscriptPart {
        let ids = Set(part.map(\.id))
        let verbatim = VideoTranscriptPart(lines: part.map { .init(id: $0.id, text: $0.text, edited: false) }, paragraphs: part.first.map { [$0.id] } ?? [], sections: [])
        guard let answer, let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [String: Any] else {
            return verbatim
        }
        // The answer's text per id, kept only when each id comes once and in increasing order.
        var given: [Int: String] = [:]
        var repeated = Set<Int>()
        var outOfOrder = Set<Int>()
        var last = Int.min
        for item in object["lines"] as? [[String: Any]] ?? [] {
            guard let id = item["id"] as? Int, let text = item["text"] as? String, ids.contains(id) else { continue }
            if given[id] != nil { repeated.insert(id) }
            if id <= last { outOfOrder.insert(id) }
            last = max(last, id)
            given[id] = text
        }
        let lines = part.map { line -> VideoTranscriptPart.Line in
            guard let text = given[line.id], !repeated.contains(line.id), !outOfOrder.contains(line.id) else {
                return .init(id: line.id, text: line.text, edited: false)
            }
            let edited = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !edited.isEmpty, words(edited) == words(line.text) else {
                return .init(id: line.id, text: line.text, edited: false)
            }
            return .init(id: line.id, text: edited, edited: true)
        }
        var paragraphs = Set((object["paragraphs"] as? [Any] ?? []).compactMap { $0 as? Int }.filter(ids.contains))
        if let first = part.first { paragraphs.insert(first.id) }
        var sections: [VideoTranscriptPart.SectionStart] = []
        var seen = Set<Int>()
        for item in object["sections"] as? [[String: Any]] ?? [] {
            guard let line = item["line"] as? Int, ids.contains(line), seen.insert(line).inserted,
                  let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { continue }
            let note = (item["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            sections.append(.init(line: line, title: title, note: note?.isEmpty == false ? note : nil))
            paragraphs.insert(line)
        }
        sections.sort { $0.line < $1.line }
        return VideoTranscriptPart(lines: lines, paragraphs: paragraphs.sorted(), sections: sections)
    }

    /// The parts put together: sections in order (lines before the first
    /// titled one in an untitled section), paragraphs broken also at every
    /// change of speaker. Fails when the result would not hold exactly the
    /// transcript's words.
    public static func assemble(_ parts: [VideoTranscriptPart], lines: [VideoTranscriptLine], language: String) throws -> VideoFullTranscript {
        let byID = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        let edits = Dictionary(parts.flatMap(\.lines).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let paragraphStarts = Set(parts.flatMap(\.paragraphs))
        let sectionStarts = Dictionary(parts.flatMap(\.sections).map { ($0.line, $0) }, uniquingKeysWith: { first, _ in first })
        var sections: [VideoFullTranscript.Section] = []
        var edited = 0
        for line in lines {
            let text = edits[line.id].map { $0.text } ?? line.text
            if edits[line.id]?.edited == true { edited += 1 }
            if let start = sectionStarts[line.id] {
                sections.append(.init(title: start.title, note: start.note, start: line.start, paragraphs: []))
            } else if sections.isEmpty {
                sections.append(.init(title: "", note: nil, start: line.start, paragraphs: []))
            }
            var section = sections.removeLast()
            if let previous = section.paragraphs.last, !paragraphStarts.contains(line.id), previous.speaker == line.speaker {
                section.paragraphs[section.paragraphs.count - 1].text += " " + text
            } else {
                section.paragraphs.append(.init(start: line.start, speaker: line.speaker, text: text))
            }
            sections.append(section)
        }
        let result = VideoFullTranscript(sections: sections, lineCount: lines.count, editedLines: edited, language: language)
        let expected = lines.flatMap { words($0.text) }
        let written = result.sections.flatMap(\.paragraphs).flatMap { words($0.text) }
        guard written == expected, byID.count == lines.count else {
            throw VideoDigestError.output("The full transcript would not hold every word of the transcript; it was not written.")
        }
        return result
    }
}

extension VideoDigestAnalyzer {
    /// The full transcript: each part punctuated by the model (up to three at
    /// a time) and checked, then put together. `saved`/`save` keep the checked
    /// parts so a stopped run resumes where it got to.
    public func fullTranscript(
        transcript: [MeetingSegment],
        language: String,
        saved: @Sendable (Int) -> VideoTranscriptPart?,
        save: @Sendable (Int, VideoTranscriptPart) throws -> Void,
        progress: @Sendable (String) -> Void = { _ in }
    ) async throws -> VideoFullTranscript {
        let lines = VideoTranscriptEditing.lines(transcript)
        guard !lines.isEmpty else {
            throw VideoDigestError.noTranscript("The video has no words to transcribe.")
        }
        let parts = VideoTranscriptEditing.parts(lines)
        var done: [Int: VideoTranscriptPart] = [:]
        for index in parts.indices {
            if let part = saved(index), part.lines.map(\.id) == parts[index].map(\.id) {
                done[index] = part
            }
        }
        let system = VideoTranscriptEditing.prompt(language: language)
        let pending = parts.indices.filter { done[$0] == nil }
        var next = 0
        try await withThrowingTaskGroup(of: (Int, VideoTranscriptPart).self) { group in
            func start() {
                guard next < pending.count else { return }
                let index = pending[next]
                next += 1
                let part = parts[index]
                group.addTask {
                    let answer = try await self.call(system: system, user: part.map(VideoTranscriptEditing.render).joined(separator: "\n"))
                    return (index, VideoTranscriptEditing.checked(answer, part: part))
                }
            }
            for _ in 0..<3 { start() }
            while let (index, part) = try await group.next() {
                try save(index, part)
                done[index] = part
                progress("Full transcript: part \(done.count) of \(parts.count)")
                start()
            }
        }
        return try VideoTranscriptEditing.assemble(parts.indices.compactMap { done[$0] }, lines: lines, language: language)
    }
}
