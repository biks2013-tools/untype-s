import Foundation

/// The page of a video that has only its transcript (the agent opened it to
/// talk about it, FR-91): the transcript as it was read, with links to each
/// moment of the video, then the conversations about it and the documents
/// written from them. Made from the folder alone, with no model, each time
/// it is opened, so newer conversations are on it.
public enum VideoTranscriptPage {
    /// Lines are joined into paragraphs of about this long.
    static let paragraphSeconds = 60

    /// Writes `<stem>.transcript.html` in the folder and gives it.
    /// `linkDocuments`: the documents are links (a browser opening the file);
    /// else only named (a page loaded with no folder around it, the iPhone's).
    public static func write(for folderURL: URL, linkDocuments: Bool = true) throws -> URL {
        let folder = try VideoDigestFolder(url: folderURL)
        let job = try VideoDigestPipeline.job(folder)
        guard let video = job.video else {
            throw VideoDigestError.output("The video's details are missing.")
        }
        let segments = VideoDigestPipeline.readSegments(folder)
        guard !segments.isEmpty else {
            try? FileManager.default.startDownloadingUbiquitousItem(at: folder.segments)
            throw VideoDigestError.output("The video's transcript is not on this device yet (iCloud is downloading it). Try again in a moment.")
        }
        let conversations = VideoConversationRecord.all(in: folder.conversations)
        let documents = VideoConversationRecord.documents(in: folder.conversations).map {
            folder.conversations.lastPathComponent + "/" + $0.lastPathComponent
        }
        let page = html(video: video, source: job.source, segments: segments, conversations: conversations.map(\.record), documents: documents, linkDocuments: linkDocuments)
        let file = folder.file(".transcript.html")
        do {
            try Data(page.utf8).write(to: file, options: .atomic)
        } catch {
            throw VideoDigestError.output(error.localizedDescription)
        }
        return file
    }

    /// Segments joined into paragraphs: (start in seconds, text).
    static func paragraphs(_ segments: [MeetingSegment]) -> [(start: Int, text: String)] {
        var result: [(start: Int, text: String)] = []
        for segment in segments.sorted(by: { $0.startMs < $1.startMs }) {
            let start = segment.startMs / 1000
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = result.last, start - last.start < paragraphSeconds {
                result[result.count - 1].text += " " + text
            } else {
                result.append((start, text))
            }
        }
        return result
    }

    /// `relative documents`: paths from the video's folder.
    static func html(video: VideoInfo, source: VideoTranscriptSource?, segments: [MeetingSegment], conversations: [VideoConversationRecord], documents: [String], linkDocuments: Bool = true) -> String {
        func ts(_ seconds: Int) -> String {
            "<a class=\"ts\" href=\"\(esc(YouTubeVideo.watchURL(video.id, at: seconds)))\" target=\"_blank\" rel=\"noopener\">\(VideoDigestTime.label(seconds))</a>"
        }
        let transcript = paragraphs(segments).map { "<p>\(ts($0.start)) \(esc($0.text))</p>" }.joined()

        var talks = ""
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        for record in conversations {
            let turns = record.turns.filter { $0.role != .tool && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !turns.isEmpty else { continue }
            talks += "<details><summary>\(esc(formatter.string(from: record.started))) · \(turns.count) turns</summary>"
            for turn in turns {
                talks += "<p class=\"turn \(turn.role == .user ? "you" : "model")\"><span>\(turn.role == .user ? "You" : "Model")</span>\(esc(turn.text))</p>"
            }
            talks += "</details>"
        }
        let written = documents.map { path -> String in
            let name = esc((path as NSString).lastPathComponent)
            return linkDocuments ? "<li><a href=\"\(esc(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path))\">\(name)</a></li>" : "<li>\(name)</li>"
        }.joined()
        var after = ""
        if !written.isEmpty {
            let hint = linkDocuments ? "" : "<p class=\"basis\">Open them from Talk → Documents.</p>"
            after += "<section><h2>Documents</h2><ul>\(written)</ul>\(hint)</section>"
        }
        if !talks.isEmpty {
            after += "<section><h2>Conversations</h2>\(talks)</section>"
        }
        let basis = "Made by untype from \(source?.description ?? "the video's transcript"), as it was read: no model has worked on it. Machine transcripts can get names and numbers wrong. For a digest or a punctuated full transcript, use + Digest or + Transcript in the Videos list."

        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(esc(video.title)) — transcript</title>
        <style>
        :root{--bg:#f8f9fb;--fg:#1d2330;--muted:#5d6676;--card:#ffffff;--border:#dfe3ea;--accent:#2f62d8;--accent-dim:#e8eefc;--you:#eef6ee}
        @media (prefers-color-scheme: dark){:root:not([data-theme="light"]){--bg:#12151c;--fg:#e6e9ef;--muted:#9aa3b2;--card:#1a1f29;--border:#2a3140;--accent:#7aa2ff;--accent-dim:#1e2a45;--you:#1b2a1e}}
        :root[data-theme="dark"]{--bg:#12151c;--fg:#e6e9ef;--muted:#9aa3b2;--card:#1a1f29;--border:#2a3140;--accent:#7aa2ff;--accent-dim:#1e2a45;--you:#1b2a1e}
        *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:17px/1.7 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
        a{color:var(--accent)}
        .hero{text-align:center;padding:2rem 1rem 1.5rem;border-bottom:1px solid var(--border)}
        .kicker{font-size:12px;letter-spacing:.18em;text-transform:uppercase;color:var(--muted);font-weight:600;margin-bottom:.8rem}
        .hero h1{margin:0 auto .8rem;max-width:900px;font-size:clamp(22px,3.6vw,32px);line-height:1.25}
        .hero-meta{display:flex;gap:1rem;flex-wrap:wrap;justify-content:center;font-size:14px;color:var(--muted)}
        main{max-width:820px;margin:0 auto;padding:1.25rem 1rem 2rem}
        section{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:1rem 1.25rem;margin-bottom:1.25rem}
        h2{font-size:20px;margin:.2rem 0 .8rem}
        a.ts{font-size:12px;font-variant-numeric:tabular-nums;text-decoration:none;background:var(--accent-dim);border-radius:6px;padding:.05rem .4rem;white-space:nowrap;vertical-align:1px}
        details{border-top:1px solid var(--border);padding:.5rem 0}summary{cursor:pointer;font-weight:600}
        .turn{font-size:15px;line-height:1.55;border-radius:8px;padding:.45rem .7rem;margin:.5rem 0}
        .turn.you{background:var(--you)}.turn span{display:block;font-size:11px;letter-spacing:.12em;text-transform:uppercase;font-weight:700;color:var(--muted)}
        .basis{font-size:13px;color:var(--muted);max-width:820px;margin:0 auto;padding:0 1rem 2rem}
        </style></head><body>
        <header class="hero">
        <div class="kicker">Transcript · \(esc(video.channel))</div>
        <h1>\(esc(video.title))</h1>
        <div class="hero-meta"><span><a href="\(esc(video.url))" target="_blank" rel="noopener">Watch on YouTube</a></span><span>\(VideoDigestTime.label(video.durationSeconds))</span><span>\(conversations.count) conversation\(conversations.count == 1 ? "" : "s")</span></div>
        </header>
        <main>
        \(after)
        <section><h2>Transcript</h2>\(transcript)</section>
        </main>
        <p class="basis">\(esc(basis))</p>
        </body></html>
        """
    }

    static func esc(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension VideoDigestEntry {
    /// Only the transcript was made (the agent opened the video to talk about
    /// it): no digest, no full transcript, nothing failed.
    public var transcriptOnly: Bool {
        stage == .transcribed && error == nil && html == nil && transcriptHTML == nil
    }
}
