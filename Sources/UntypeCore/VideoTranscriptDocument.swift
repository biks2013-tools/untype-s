import Foundation

/// The full transcript as documents (FR-88): a self-contained HTML page and,
/// on request, a Word document. The spoken text is shown as it is in the
/// transcript (punctuated); titles and notes are the editor's and look apart.
public struct VideoTranscriptDocument: Sendable {
    public var video: VideoInfo
    public var transcript: VideoFullTranscript
    public var source: VideoTranscriptSource
    public var thumbnail: Data?
    public var made: Date

    public init(video: VideoInfo, transcript: VideoFullTranscript, source: VideoTranscriptSource, thumbnail: Data?, made: Date = Date()) {
        self.video = video
        self.transcript = transcript
        self.source = source
        self.thumbnail = thumbnail
        self.made = made
    }

    /// Speakers are named only when the transcript tells more than one apart.
    var namesSpeakers: Bool {
        Set(transcript.sections.flatMap(\.paragraphs).map(\.speaker)).count > 1
    }

    var basisNote: String {
        let kept = transcript.verbatimLines == 0
            ? "Punctuation and paragraphs were added by a language model and checked word by word against the transcript."
            : "Punctuation and paragraphs were added by a language model and checked word by word against the transcript; \(transcript.verbatimLines) of \(transcript.lineCount) passages, where the check failed, are shown as transcribed."
        return "Made by untype on \(VideoDigestDocument.dateText(made)) from \(source.description). Every transcribed word is here, in order. \(kept) Section titles and notes are the model's. Machine transcripts can get names and numbers wrong: check them before quoting."
    }

    func sectionTitle(_ section: VideoFullTranscript.Section, index: Int) -> String {
        section.title.isEmpty ? (index == 0 ? "Opening" : "Section \(index + 1)") : section.title
    }

    /// The turns of a paragraph: YouTube's captions mark a change of speaker
    /// with ">>"; each turn is shown on its own line (no word is dropped).
    static func turns(_ text: String) -> [String] {
        let turns = text.components(separatedBy: ">>").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return turns.isEmpty ? [text] : turns
    }

    func speakerLabel(_ speaker: String?) -> String? {
        guard namesSpeakers, let speaker else { return nil }
        return "Speaker \(speaker)"
    }

    // MARK: - HTML

    public func html() -> String {
        var toc = ""
        var body = ""
        for (index, section) in transcript.sections.enumerated() {
            let id = "s\(index + 1)"
            let title = sectionTitle(section, index: index)
            toc += "<li><a href=\"#\(id)\">\(esc(title))</a></li>"
            body += "<section id=\"\(id)\"><h2>\(esc(title)) \(ts(section.start))</h2>"
            if let note = section.note {
                body += "<aside class=\"note\"><span>Note</span>\(esc(note))</aside>"
            }
            for paragraph in section.paragraphs {
                let who = speakerLabel(paragraph.speaker).map { "<span class=\"who\">\(esc($0))</span> " } ?? ""
                let turns = Self.turns(paragraph.text).map(esc)
                body += "<p>\(ts(paragraph.start)) \(who)\(turns.count > 1 ? "— " : "")\(turns.joined(separator: "<br>— "))</p>"
            }
            body += "</section>"
        }
        let thumb = thumbnail.map { "data:image/jpeg;base64,\($0.base64EncodedString())" } ?? video.thumbnailURL
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(esc(video.title)) — full transcript</title>
        <style>
        :root{--bg:#f8f9fb;--fg:#1d2330;--muted:#5d6676;--card:#ffffff;--border:#dfe3ea;--accent:#2f62d8;--accent-dim:#e8eefc;--note:#fff7e6;--note-border:#e6b85c}
        @media (prefers-color-scheme: dark){:root:not([data-theme="light"]){--bg:#12151c;--fg:#e6e9ef;--muted:#9aa3b2;--card:#1a1f29;--border:#2a3140;--accent:#7aa2ff;--accent-dim:#1e2a45;--note:#2a2416;--note-border:#8a6a2a}}
        :root[data-theme="dark"]{--bg:#12151c;--fg:#e6e9ef;--muted:#9aa3b2;--card:#1a1f29;--border:#2a3140;--accent:#7aa2ff;--accent-dim:#1e2a45;--note:#2a2416;--note-border:#8a6a2a}
        *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:17px/1.7 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
        a{color:var(--accent)}
        .hero{text-align:center;padding:2.5rem 1.25rem 2rem;border-bottom:1px solid var(--border)}
        .kicker{font-size:12px;letter-spacing:.18em;text-transform:uppercase;color:var(--muted);font-weight:600;margin-bottom:.8rem}
        .hero h1{margin:0 auto 1rem;max-width:900px;font-size:clamp(24px,3.6vw,34px);line-height:1.25}
        .hero-thumb{max-width:560px;margin:0 auto 1rem;border-radius:12px;overflow:hidden;box-shadow:0 8px 28px rgba(0,0,0,.25)}
        .hero-thumb img{width:100%;display:block}
        .hero-meta{display:flex;gap:1rem;flex-wrap:wrap;justify-content:center;font-size:14px;color:var(--muted)}
        .container{display:flex;gap:2rem;max-width:1180px;margin:0 auto;padding:1.5rem 1.25rem 3rem}
        .toc{position:sticky;top:1rem;align-self:flex-start;width:250px;flex:none;font-size:14px;line-height:1.5;background:var(--card);border:1px solid var(--border);border-radius:10px;padding:.75rem 1rem;max-height:calc(100vh - 2rem);overflow:auto}
        .toc ol{padding-left:1.1rem;margin:.4rem 0}.toc li{margin-bottom:.3rem}.toc a{color:var(--muted);text-decoration:none}.toc a:hover{color:var(--accent)}
        main{min-width:0;flex:1;max-width:820px}
        section{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:1.1rem 1.4rem;margin-bottom:1.25rem}
        h2{font-size:21px;margin:.2rem 0 .8rem;line-height:1.35}
        .note{font-size:15px;line-height:1.55;background:var(--note);border-left:3px solid var(--note-border);border-radius:6px;padding:.55rem .8rem;margin:0 0 1rem;color:var(--fg)}
        .note span{display:block;font-size:11px;letter-spacing:.12em;text-transform:uppercase;font-weight:700;color:var(--muted);margin-bottom:.15rem}
        a.ts{font-size:12px;font-variant-numeric:tabular-nums;text-decoration:none;background:var(--accent-dim);border-radius:6px;padding:.05rem .4rem;white-space:nowrap;vertical-align:1px}
        .who{font-size:13px;font-weight:600;color:var(--muted)}
        .basis{font-size:13px;color:var(--muted);max-width:1180px;margin:0 auto;padding:0 1.25rem 2rem}
        .theme{position:fixed;right:1rem;bottom:1rem;border:1px solid var(--border);background:var(--card);color:var(--fg);border-radius:20px;padding:.35rem .8rem;cursor:pointer}
        @media (max-width:820px){.container{flex-direction:column}.toc{position:static;width:100%;max-height:none}}
        </style></head><body>
        <header class="hero">
        <div class="kicker">Full transcript · \(esc(video.channel))</div>
        <h1>\(esc(video.title))</h1>
        <div class="hero-thumb"><a href="\(esc(video.url))" target="_blank" rel="noopener"><img src="\(esc(thumb))" alt="\(esc(video.title))"></a></div>
        <div class="hero-meta"><span><a href="\(esc(video.url))" target="_blank" rel="noopener">Watch on YouTube</a></span><span>\(VideoDigestTime.label(video.durationSeconds))</span><span>\(transcript.sections.count) sections</span></div>
        </header>
        <div class="container">
        <nav class="toc"><strong>Contents</strong><ol>\(toc)</ol></nav>
        <main>\(body)</main>
        </div>
        <p class="basis">\(esc(basisNote))</p>
        <button class="theme" onclick="var r=document.documentElement;var d=r.getAttribute('data-theme')==='dark'||(!r.getAttribute('data-theme')&&matchMedia('(prefers-color-scheme: dark)').matches);r.setAttribute('data-theme',d?'light':'dark')">Light / dark</button>
        </body></html>
        """
    }

    private func ts(_ seconds: Int) -> String {
        "<a class=\"ts\" href=\"\(esc(YouTubeVideo.watchURL(video.id, at: seconds)))\" target=\"_blank\" rel=\"noopener\">\(VideoDigestTime.label(seconds))</a>"
    }

    private func esc(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - DOCX

    public func docx() throws -> Data {
        var paragraphs: [String] = []
        var relationships: [String] = []
        var nextID = 10

        func xml(_ text: String) -> String { esc(text).replacingOccurrences(of: "'", with: "&apos;") }
        func run(_ text: String, bold: Bool = false, italic: Bool = false, color: String? = nil, size: Int? = nil) -> String {
            var properties = ""
            if bold { properties += "<w:b/>" }
            if italic { properties += "<w:i/>" }
            if let color { properties += "<w:color w:val=\"\(color)\"/>" }
            if let size { properties += "<w:sz w:val=\"\(size)\"/>" }
            return "<w:r>\(properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>")<w:t xml:space=\"preserve\">\(xml(text))</w:t></w:r>"
        }
        func hyperlink(_ text: String, _ url: String) -> String {
            nextID += 1
            relationships.append("<Relationship Id=\"rId\(nextID)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(xml(url))\" TargetMode=\"External\"/>")
            return "<w:hyperlink r:id=\"rId\(nextID)\"><w:r><w:rPr><w:rStyle w:val=\"Hyperlink\"/></w:rPr><w:t xml:space=\"preserve\">\(xml(text))</w:t></w:r></w:hyperlink>"
        }
        func time(_ seconds: Int) -> String {
            hyperlink("[\(VideoDigestTime.label(seconds))]", YouTubeVideo.watchURL(video.id, at: seconds))
        }
        func paragraph(_ content: String, style: String? = nil) {
            paragraphs.append("<w:p>\(style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? "")\(content)</w:p>")
        }

        paragraph(run(video.title), style: "Title")
        paragraph(run("Full transcript · ", color: "5D6676") + hyperlink("Watch on YouTube", video.url) + run(" · \(video.channel) · \(VideoDigestTime.label(video.durationSeconds))", color: "5D6676"))
        for (index, section) in transcript.sections.enumerated() {
            paragraph(run(sectionTitle(section, index: index) + " ") + time(section.start), style: "Heading1")
            if let note = section.note {
                paragraph(run("Note: ", bold: true, color: "8A6A2A") + run(note, italic: true, color: "5D6676"), style: "Quote")
            }
            for item in section.paragraphs {
                let who = speakerLabel(item.speaker).map { run($0 + ": ", bold: true, color: "5D6676") } ?? ""
                let turns = Self.turns(item.text)
                let text = turns.count > 1
                    ? turns.map { run("— " + $0) }.joined(separator: "<w:r><w:br/></w:r>")
                    : run(item.text)
                paragraph(time(item.start) + run(" ") + who + text)
            }
        }
        paragraph(run(basisNote, color: "5D6676", size: 18))

        let document = """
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
        zip.add("word/document.xml", Data(document.utf8))
        return zip.finish()
    }
}
