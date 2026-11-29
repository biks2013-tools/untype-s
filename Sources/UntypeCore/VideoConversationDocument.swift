import Foundation

// A document written from a spoken conversation (FR-92, plan-084): what
// the user and the voice model found about a video, from the conversation,
// the web pages read in it and the videos' transcripts. The voice model
// only asks for it (what it should cover, in which language); the text
// model of the digests writes it, and the app checks every time and source.

public struct VideoConversationDocument: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        public var text: String
        /// Which video it rests on (1 for the first of the material), with `time`.
        public var video: Int?
        /// Seconds from the start of that video.
        public var time: Int?
        /// The web page it rests on, as the conversation's search listed it.
        public var source: String?
    }

    public struct Section: Codable, Sendable, Equatable {
        public var title: String
        public var points: [Point]
    }

    public var title: String
    public var summary: String
    public var sections: [Section]
    public var openQuestions: [String]

    enum CodingKeys: String, CodingKey {
        case title, summary, sections
        case openQuestions = "open_questions"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
        sections = try values.decodeIfPresent([Section].self, forKey: .sections) ?? []
        openQuestions = try values.decodeIfPresent([String].self, forKey: .openQuestions) ?? []
    }

    public init(title: String, summary: String, sections: [Section], openQuestions: [String]) {
        self.title = title
        self.summary = summary
        self.sections = sections
        self.openQuestions = openQuestions
    }
}

/// What a document is written from.
public struct VideoConversationMaterial: Sendable {
    public struct Video: Sendable {
        public var info: VideoInfo
        /// `[m:ss] words` lines; nil when it was too long to give to the writer.
        public var transcript: String?

        public init(info: VideoInfo, transcript: String?) {
            self.info = info
            self.transcript = transcript
        }
    }

    public struct Source: Sendable, Equatable {
        public var url: String
        public var title: String
        public var content: String

        public init(url: String, title: String, content: String) {
            self.url = url
            self.title = title
            self.content = content
        }
    }

    public var videos: [Video]
    public var turns: [VideoConversationTurn]
    public var sources: [Source]
    public var started: Date

    public init(videos: [Video], turns: [VideoConversationTurn], sources: [Source], started: Date) {
        self.videos = videos
        self.turns = turns
        self.sources = sources
        self.started = started
    }
}

public struct VideoConversationDocumentWriter: Sendable {
    /// The most characters of transcripts given to the writer; a longer one is left out, and the document says so.
    public static let transcriptCharacters = 150_000

    public let llm: LLMConfig

    public init(llm: LLMConfig) {
        self.llm = llm
    }

    public func write(_ material: VideoConversationMaterial, focus: String, language: String, title: String?) async throws -> VideoConversationDocument {
        let answer = try await VideoDigestAnalyzer(llm: llm).call(system: Self.prompt(language: language), user: Self.request(material, focus: focus, title: title))
        return try Self.checked(Self.parse(answer), against: material)
    }

    static func prompt(language: String) -> String {
        """
        You write a document from a spoken conversation between a user and a voice assistant about one or more videos. The user asked for the document; FOCUS says what it must cover.

        Use only the material you are given: the conversation, the web pages the assistant read during it, and the videos' transcripts. Add no knowledge of your own. The assistant's spoken answers may be wrong: where the transcript or a web page says otherwise, follow the transcript or the page. Keep what the user asked, decided or concluded. Write in \(language), whatever the language of the material.

        Answer with one JSON object and nothing else:
        {"title": "…", "summary": "two to four sentences", "sections": [{"title": "…", "points": [{"text": "one finding, in full sentences", "video": 1, "time": 754, "source": "https://…"}]}], "open_questions": ["…"]}

        - A point that rests on a video has "video" (the video's number in the material) and "time": the seconds from the start, taken from the bracketed time of the transcript line it rests on ([12:34] is 754). No "source".
        - A point that rests on a web page has "source": the page's address exactly as it is written in the material. No "video" or "time".
        - A point that is only something said in the conversation has none of the three.
        - Two to eight sections, each with one to eight points. No point may repeat another.
        - "open_questions": what was asked and stayed unanswered, or what the user said they want to look at next; an empty list when there is none.
        """
    }

    static func request(_ material: VideoConversationMaterial, focus: String, title: String?) -> String {
        var parts = ["FOCUS: \(focus.isEmpty ? "everything of substance that was discussed" : focus)"]
        if let title, !title.isEmpty {
            parts.append("TITLE ASKED FOR: \(title)")
        }
        parts.append("CONVERSATION (in order; TOOL lines say what the assistant looked up):\n" + material.turns.filter { !$0.text.isEmpty }.map { turn in
            "\(turn.role == .user ? "USER" : turn.role == .model ? "ASSISTANT" : "TOOL"): \(turn.text)"
        }.joined(separator: "\n"))
        for (index, video) in material.videos.enumerated() {
            let head = "VIDEO \(index + 1): \(video.info.title) — \(video.info.channel), \(VideoDigestTime.label(video.info.durationSeconds))"
            parts.append(video.transcript.map { "\(head)\nTRANSCRIPT ([time] words):\n\($0)" } ?? "\(head)\n(Its transcript is too long to be given here: use only what the conversation says of it, without times.)")
        }
        for source in material.sources {
            parts.append("WEB PAGE \(source.url)\nTITLE: \(source.title)\n\(source.content)")
        }
        return parts.joined(separator: "\n\n")
    }

    static func parse(_ answer: String) throws -> VideoConversationDocument {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end else {
            throw VideoDigestError.analysis("the model did not answer with the document's data.")
        }
        do {
            return try JSONDecoder().decode(VideoConversationDocument.self, from: Data(answer[start...end].utf8))
        } catch {
            throw VideoDigestError.analysis("the model's answer did not have the document's form (\(error.localizedDescription)).")
        }
    }

    /// Nothing the model gives is taken on trust: a time outside its video
    /// or of a video that was not given, and a source that is not one of
    /// the pages read, are taken off the point (the point stays, unmarked).
    /// Empty points and sections go; a document without any is refused.
    static func checked(_ document: VideoConversationDocument, against material: VideoConversationMaterial) throws -> VideoConversationDocument {
        let known = Set(material.sources.map(\.url))
        var checked = document
        checked.title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        checked.summary = document.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        checked.sections = document.sections.compactMap { section in
            let points = section.points.compactMap { point -> VideoConversationDocument.Point? in
                var point = point
                point.text = point.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !point.text.isEmpty else { return nil }
                if let number = point.video, let time = point.time, material.videos.indices.contains(number - 1), material.videos[number - 1].transcript != nil, time >= 0, time <= max(material.videos[number - 1].info.durationSeconds, 1) {
                    point.source = nil
                } else {
                    point.video = nil
                    point.time = nil
                    if let source = point.source, !known.contains(source) {
                        point.source = nil
                    }
                }
                return point
            }
            let title = section.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return points.isEmpty ? nil : VideoConversationDocument.Section(title: title, points: points)
        }
        checked.openQuestions = document.openQuestions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !checked.sections.isEmpty else {
            throw VideoDigestError.analysis("the model wrote a document without content.")
        }
        if checked.title.isEmpty {
            checked.title = material.videos.first?.info.title ?? "Notes from a conversation"
        }
        return checked
    }
}

/// The document as a page and as a Word file.
public struct VideoConversationDocumentPage: Sendable {
    public let document: VideoConversationDocument
    public let material: VideoConversationMaterial
    /// The models: who talked, who wrote.
    public let voiceModel: String
    public let textModel: String

    public init(document: VideoConversationDocument, material: VideoConversationMaterial, voiceModel: String, textModel: String) {
        self.document = document
        self.material = material
        self.voiceModel = voiceModel
        self.textModel = textModel
    }

    var date: String { VideoDigestDocument.dateText(material.started) }

    var basisNote: String {
        var note = "Written by \(textModel) from a spoken conversation with \(voiceModel) on \(date)"
        note += material.videos.isEmpty ? "" : ", the transcript\(material.videos.count == 1 ? "" : "s") of the video\(material.videos.count == 1 ? "" : "s") talked about"
        note += material.sources.isEmpty ? "." : " and the \(material.sources.count) web page\(material.sources.count == 1 ? "" : "s") read in it."
        if material.videos.contains(where: { $0.transcript == nil }) {
            note += " A transcript too long to give to the writer was left out: what is said of that video comes from the conversation alone."
        }
        return note + " Times and links were checked to exist; the wording is the model's: check it against the video and the pages."
    }

    private func sourceTitle(_ url: String) -> String {
        material.sources.first { $0.url == url }.map { $0.title.isEmpty ? url : $0.title } ?? url
    }

    private func watch(_ point: VideoConversationDocument.Point) -> (label: String, url: String)? {
        guard let number = point.video, let time = point.time, material.videos.indices.contains(number - 1) else { return nil }
        let label = (material.videos.count > 1 ? "Video \(number) · " : "") + VideoDigestTime.label(time)
        return (label, YouTubeVideo.watchURL(material.videos[number - 1].info.id, at: time))
    }

    private func esc(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    public func html() -> String {
        var body = "<section><h2>Summary</h2><p>\(esc(document.summary))</p></section>"
        for section in document.sections {
            body += "<section><h2>\(esc(section.title))</h2><ul>"
            for point in section.points {
                var marks = ""
                if let watch = watch(point) {
                    marks += " <a class=\"ts\" href=\"\(esc(watch.url))\" target=\"_blank\" rel=\"noopener\">\(esc(watch.label))</a>"
                }
                if let source = point.source {
                    marks += " <a class=\"src\" href=\"\(esc(source))\" target=\"_blank\" rel=\"noopener\">\(esc(sourceTitle(source)))</a>"
                }
                body += "<li>\(esc(point.text))\(marks)</li>"
            }
            body += "</ul></section>"
        }
        if !document.openQuestions.isEmpty {
            body += "<section><h2>Open questions</h2><ul>" + document.openQuestions.map { "<li>\(esc($0))</li>" }.joined() + "</ul></section>"
        }
        if !material.videos.isEmpty || !material.sources.isEmpty {
            body += "<section><h2>Sources</h2><ul>"
            for (index, video) in material.videos.enumerated() {
                body += "<li>\(material.videos.count > 1 ? "Video \(index + 1): " : "")<a href=\"\(esc(video.info.url))\" target=\"_blank\" rel=\"noopener\">\(esc(video.info.title))</a> — \(esc(video.info.channel)), \(VideoDigestTime.label(video.info.durationSeconds))</li>"
            }
            for source in material.sources {
                body += "<li><a href=\"\(esc(source.url))\" target=\"_blank\" rel=\"noopener\">\(esc(source.title.isEmpty ? source.url : source.title))</a></li>"
            }
            body += "</ul></section>"
        }
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(esc(document.title))</title>
        <style>
        :root{--bg:#f8f9fb;--fg:#1d2330;--muted:#5d6676;--card:#ffffff;--border:#dfe3ea;--accent:#2f62d8;--accent-dim:#e8eefc}
        @media (prefers-color-scheme: dark){:root:not([data-theme="light"]){--bg:#12151c;--fg:#e6e9ef;--muted:#9aa3b2;--card:#1a1f29;--border:#2a3140;--accent:#7aa2ff;--accent-dim:#1e2a45}}
        :root[data-theme="dark"]{--bg:#12151c;--fg:#e6e9ef;--muted:#9aa3b2;--card:#1a1f29;--border:#2a3140;--accent:#7aa2ff;--accent-dim:#1e2a45}
        *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:17px/1.65 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
        a{color:var(--accent)}
        .hero{text-align:center;padding:2.5rem 1.25rem 1.75rem;border-bottom:1px solid var(--border)}
        .kicker{font-size:12px;letter-spacing:.18em;text-transform:uppercase;color:var(--muted);font-weight:600;margin-bottom:.8rem}
        .hero h1{margin:0 auto;max-width:900px;font-size:clamp(24px,3.6vw,34px);line-height:1.25}
        main{max-width:860px;margin:0 auto;padding:1.5rem 1.25rem 1rem}
        section{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:1.1rem 1.4rem;margin-bottom:1.25rem}
        h2{font-size:21px;margin:.2rem 0 .7rem;line-height:1.35}
        ul{margin:0;padding-left:1.2rem}li{margin-bottom:.55rem}p{margin:0}
        a.ts,a.src{font-size:12px;text-decoration:none;background:var(--accent-dim);border-radius:6px;padding:.05rem .4rem;vertical-align:1px}
        a.ts{font-variant-numeric:tabular-nums;white-space:nowrap}
        .basis{font-size:13px;color:var(--muted);max-width:860px;margin:0 auto;padding:0 1.25rem 3rem}
        .theme{position:fixed;right:1rem;bottom:1rem;border:1px solid var(--border);background:var(--card);color:var(--fg);border-radius:20px;padding:.35rem .8rem;cursor:pointer}
        </style></head><body>
        <header class="hero">
        <div class="kicker">Notes from a conversation · \(esc(date))</div>
        <h1>\(esc(document.title))</h1>
        </header>
        <main>\(body)</main>
        <p class="basis">\(esc(basisNote))</p>
        <button class="theme" onclick="var r=document.documentElement;var d=r.getAttribute('data-theme')==='dark'||(!r.getAttribute('data-theme')&&matchMedia('(prefers-color-scheme: dark)').matches);r.setAttribute('data-theme',d?'light':'dark')">Light / dark</button>
        </body></html>
        """
    }

    public func docx() throws -> Data {
        var paragraphs: [String] = []
        var relationships: [String] = []
        var nextID = 10

        func xml(_ text: String) -> String { esc(text).replacingOccurrences(of: "'", with: "&apos;") }
        func run(_ text: String, bold: Bool = false, color: String? = nil, size: Int? = nil) -> String {
            var properties = ""
            if bold { properties += "<w:b/>" }
            if let color { properties += "<w:color w:val=\"\(color)\"/>" }
            if let size { properties += "<w:sz w:val=\"\(size)\"/>" }
            return "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")<w:t xml:space=\"preserve\">\(xml(text))</w:t></w:r>"
        }
        func hyperlink(_ text: String, _ url: String) -> String {
            nextID += 1
            relationships.append("<Relationship Id=\"rId\(nextID)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(xml(url))\" TargetMode=\"External\"/>")
            return "<w:hyperlink r:id=\"rId\(nextID)\"><w:r><w:rPr><w:rStyle w:val=\"Hyperlink\"/></w:rPr><w:t xml:space=\"preserve\">\(xml(text))</w:t></w:r></w:hyperlink>"
        }
        func paragraph(_ content: String, style: String? = nil) {
            paragraphs.append("<w:p>\(style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? "")\(content)</w:p>")
        }

        paragraph(run(document.title), style: "Title")
        paragraph(run("Notes from a conversation · \(date)", color: "5D6676"))
        paragraph(run("Summary"), style: "Heading1")
        paragraph(run(document.summary))
        for section in document.sections {
            paragraph(run(section.title), style: "Heading1")
            for point in section.points {
                var content = run("• " + point.text)
                if let watch = watch(point) {
                    content += run(" ") + hyperlink("[\(watch.label)]", watch.url)
                }
                if let source = point.source {
                    content += run(" ") + hyperlink("[\(sourceTitle(source))]", source)
                }
                paragraph(content)
            }
        }
        if !document.openQuestions.isEmpty {
            paragraph(run("Open questions"), style: "Heading1")
            document.openQuestions.forEach { paragraph(run("• " + $0)) }
        }
        if !material.videos.isEmpty || !material.sources.isEmpty {
            paragraph(run("Sources"), style: "Heading1")
            for (index, video) in material.videos.enumerated() {
                paragraph(run(material.videos.count > 1 ? "Video \(index + 1): " : "") + hyperlink(video.info.title, video.info.url) + run(" — \(video.info.channel), \(VideoDigestTime.label(video.info.durationSeconds))", color: "5D6676"))
            }
            for source in material.sources {
                paragraph(hyperlink(source.title.isEmpty ? source.url : source.title, source.url))
            }
        }
        paragraph(run(basisNote, color: "5D6676", size: 18))

        let body = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>\(paragraphs.joined())<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="567" w:footer="567" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        var zip = ZipStoreWriter()
        zip.add("[Content_Types].xml", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>
        """.utf8))
        zip.add("_rels/.rels", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
        """.utf8))
        zip.add("word/_rels/document.xml.rels", Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>\(relationships.joined())</Relationships>
        """.utf8))
        zip.add("word/styles.xml", Data(VideoDigestDocument.styles.utf8))
        zip.add("word/document.xml", Data(body.utf8))
        return zip.finish()
    }
}

/// What a conversation needs to write documents: the text model, whether a
/// Word file is wanted too, and who is told of a written document.
public struct VideoConversationDocuments: Sendable {
    public var llm: @Sendable () throws -> LLMConfig
    public var docx: @Sendable () -> Bool
    public var written: (@Sendable (URL) -> Void)?

    public init(llm: @escaping @Sendable () throws -> LLMConfig, docx: @escaping @Sendable () -> Bool, written: (@Sendable (URL) -> Void)? = nil) {
        self.llm = llm
        self.docx = docx
        self.written = written
    }

    public static let tool = LiveVoiceTool(
        name: "write_document",
        description: "Writes a document from this conversation for the user to keep: what was found and concluded, with the minutes of the video and the web pages it rests on. Another model writes it from the whole conversation, the pages you read and the videos' transcripts, so you need not repeat any content: say only what it should cover. It takes up to a minute; say that you are writing it before you call. Afterwards tell the user its title and sections in one sentence.",
        parameters: [
            .init(name: "focus", type: "string", description: "What the document should cover, as the user asked (for example: \"everything we discussed\", \"only the part about pricing\")."),
            .init(name: "language", type: "string", description: "The language to write it in, in English (\"Greek\", \"English\"): the one the user asks for, else the one they speak."),
            .init(name: "title", type: "string", description: "A title, only when the user gave one.")
        ],
        required: ["focus", "language"]
    )

    /// The line of the instruction that tells the model of the tool.
    public static let instruction = "When the user asks for a document, notes or a write-up of the conversation, call write_document (it is written for them and saved with the video); do not dictate a document aloud."
}
