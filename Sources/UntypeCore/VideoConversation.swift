import Combine
import Foundation

// Talking about a video with a speech-to-speech model (FR-90, plan-082):
// the model has the video's transcript and a web search; the conversation
// is kept in the video's folder.

/// The conversation's settings. None has a default: a missing one is named.
public struct VideoConversationSettings: Sendable, Equatable {
    public static let providerKey = "UNTYPE_VIDEO_TALK_PROVIDER"
    public static let geminiModelKey = "UNTYPE_VIDEO_TALK_GEMINI_MODEL"
    public static let openAIModelKey = "UNTYPE_VIDEO_TALK_OPENAI_MODEL"
    public static let openAITranscriptionKey = "UNTYPE_VIDEO_TALK_OPENAI_TRANSCRIPTION_MODEL"
    public static let geminiKeyKey = "GOOGLE_API_KEY"
    public static let openAIKeyKey = "OPENAI_API_KEY"
    /// Azure (Microsoft Foundry): its own resource, deployment and key, since
    /// the realtime models are often deployed apart from the chat models.
    public static let azureEndpointKey = "UNTYPE_VIDEO_TALK_AZURE_ENDPOINT"
    public static let azureDeploymentKey = "UNTYPE_VIDEO_TALK_AZURE_DEPLOYMENT"
    public static let azureTranscriptionKey = "UNTYPE_VIDEO_TALK_AZURE_TRANSCRIPTION_DEPLOYMENT"
    public static let azureKeyKey = "UNTYPE_VIDEO_TALK_AZURE_API_KEY"

    public var provider: LiveVoiceProvider
    public var model: String
    public var apiKey: String
    /// OpenAI: the model that writes down what the user said.
    public var transcriptionModel: String?
    /// Azure: the resource's address (`model` is the deployment's name).
    public var endpoint: String?
    public var searchKey: String
    public var search: WebSearchSettings

    public init(provider: LiveVoiceProvider, model: String, apiKey: String, transcriptionModel: String?, endpoint: String? = nil, searchKey: String, search: WebSearchSettings) {
        self.provider = provider
        self.model = model
        self.apiKey = apiKey
        self.transcriptionModel = transcriptionModel
        self.endpoint = endpoint
        self.searchKey = searchKey
        self.search = search
    }

    /// The provider the user chose, when one is set and known.
    public static func provider(in environment: [String: String]) -> LiveVoiceProvider? {
        environment[providerKey].flatMap { LiveVoiceProvider(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    }

    /// `provider`: the one chosen in the window; nil reads `UNTYPE_VIDEO_TALK_PROVIDER`.
    public static func load(_ environment: [String: String], provider chosen: LiveVoiceProvider? = nil) throws -> VideoConversationSettings {
        var missing: [String] = []
        func value(_ key: String) -> String {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                missing.append(key)
                return ""
            }
            return raw
        }
        var provider = chosen
        if provider == nil {
            let raw = value(providerKey)
            provider = LiveVoiceProvider(rawValue: raw.lowercased())
            if provider == nil, !raw.isEmpty {
                throw VideoDigestError.configuration("\(providerKey) must be gemini, openai or azure, not “\(raw)”.")
            }
        }
        var model = "", apiKey = "", transcription: String?, endpoint: String?
        switch provider {
        case .gemini:
            model = value(geminiModelKey)
            apiKey = value(geminiKeyKey)
        case .openai:
            model = value(openAIModelKey)
            transcription = value(openAITranscriptionKey)
            apiKey = value(openAIKeyKey)
        case .azure:
            endpoint = value(azureEndpointKey)
            model = value(azureDeploymentKey)
            transcription = value(azureTranscriptionKey)
            apiKey = value(azureKeyKey)
            if let endpoint, !endpoint.isEmpty, !model.isEmpty {
                _ = try LiveVoiceWire.azureURL(endpoint: endpoint, deployment: model)
            }
        case nil:
            break
        }
        let searchKey = value(WebSearchSettings.keyKey)
        let search = try WebSearchSettings.load(environment, missing: &missing)
        guard let provider, let search, missing.isEmpty else {
            throw VideoDigestError.configuration("Talking about a video needs these settings in ~/.tool-agents/untype/.env: \(missing.joined(separator: ", ")). (What each one is: docs/design/configuration-guide.md, “Talking about a video”.)")
        }
        return VideoConversationSettings(provider: provider, model: model, apiKey: apiKey, transcriptionModel: transcription, endpoint: endpoint, searchKey: searchKey, search: search)
    }
}

/// What the model is told: how to talk, and the whole transcript.
public enum VideoConversationContext {
    /// Both models take 128,000 tokens; the rest is left for the conversation and the web pages.
    public static let tokenLimit = 100_000

    /// About how many tokens a text is. Measured 2026-11-29: an English
    /// transcript of 68,023 characters was 22,877 tokens (3 bytes a token);
    /// Greek is two bytes a letter, so the same division holds roughly.
    public static func estimatedTokens(_ text: String) -> Int {
        text.utf8.count / 3
    }

    /// The transcript in lines of about 30 s: `[12:05] words`, with the
    /// speaker when more than one speaks.
    public static func transcript(_ segments: [MeetingSegment]) -> String {
        let lines = VideoTranscriptEditing.lines(segments)
        let speakers = Set(lines.map(\.speaker)).count > 1
        return lines.map { line in
            let speaker = speakers ? line.speaker.map { "(Speaker \($0)) " } ?? "" : ""
            return "[\(VideoDigestTime.label(line.start))] \(speaker)\(line.text)"
        }.joined(separator: "\n")
    }

    public static func instruction(title: String, transcript: String, tools: [LiveVoiceTool]) -> String {
        var lines = [
            "You discuss a video with the user, by voice.",
            "Answer in the language the user speaks (Greek when they speak Greek), even though the transcript may be in another language.",
            "Base every answer on the transcript below; when the transcript does not cover the question, say so, and then you may add what you know, marked as your own.",
            "When it helps, say at which minute of the video something is said (the times are in brackets).",
            "Keep answers short, as in a conversation, unless the user asks for detail.",
            "The microphone may also pick up other people talking near the user, a television or other sounds. Answer only what is addressed to you in this conversation; say nothing to speech that is clearly not."
        ]
        if tools.contains(where: { $0.name == VideoConversationDocuments.tool.name }) {
            lines.append(VideoConversationDocuments.instruction)
        }
        if tools.contains(where: { $0.name == "web_search" }) {
            lines.append("For what the transcript does not cover, or when the user asks you to look something up, use web_search (and web_page for a listed result whose content you still need). Say in a few words that you are searching before you call it, and say which site an answer comes from.")
        }
        lines += ["", "VIDEO: \(title)", "TRANSCRIPT", transcript]
        return lines.joined(separator: "\n")
    }

    /// What was said in the conversation being continued, for the end of
    /// the instruction: as many of the latest turns as fit in `tokens`.
    /// `agent`: the video agent, whose lists and opened transcripts are gone.
    public static func earlier(_ turns: [VideoConversationTurn], started: Date, agent: Bool, tokens: Int) -> String {
        let lines = turns.compactMap { turn -> String? in
            let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            switch turn.role {
            case .user: return "User: " + text
            case .model: return "You: " + text
            case .tool: return "(Tool) " + String(text.prefix(400))
            }
        }
        var kept: [String] = []
        var used = 0
        for line in lines.reversed() {
            let cost = estimatedTokens(line) + 1
            guard used + cost <= tokens else { break }
            kept.insert(line, at: 0)
            used += cost
        }
        let date = ISO8601DateFormatter.string(from: started, timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withSpaceBetweenDateAndTime])
        var head = [
            "",
            "EARLIER IN THIS CONVERSATION",
            "This conversation continues one that began on \(date). What was said in it follows\(kept.count < lines.count ? " (its oldest part left out)" : ""). Go on from there: do not repeat it unless asked, and do not greet the user again."
        ]
        if agent {
            head.append("The numbers of the lists given then no longer hold, and the transcripts of the videos opened then are not here: call library_videos or new_videos again for a list, and open_video before you answer about what a video says.")
        }
        return (head + kept).joined(separator: "\n")
    }

    /// The instruction for a video's folder. Refuses a video without a
    /// transcript on this device and one too long for the models.
    public static func instruction(for folder: VideoDigestFolder, tools: [LiveVoiceTool]) throws -> (title: String, instruction: String) {
        let segments = VideoDigestPipeline.readSegments(folder)
        guard !segments.isEmpty else {
            try? FileManager.default.startDownloadingUbiquitousItem(at: folder.segments)
            throw VideoDigestError.noTranscript("This video's transcript is not on this device (yet).")
        }
        let job = try? VideoDigestPipeline.job(folder)
        let title = job?.video?.title ?? folder.url.lastPathComponent
        let text = instruction(title: title, transcript: transcript(segments), tools: tools)
        let tokens = estimatedTokens(text)
        guard tokens <= tokenLimit else {
            throw VideoDigestError.noTranscript("This video's transcript is too long for a spoken conversation: about \(tokens.formatted()) tokens, and the models take \(tokenLimit.formatted()) with room left for the conversation.")
        }
        return (title, text)
    }
}

public struct VideoConversationTurn: Codable, Sendable, Equatable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, model, tool
    }

    public var id: Int
    public var role: Role
    public var text: String
    public var at: Date
}

/// A conversation as it is kept: `<stem>.conversations/<start>.json`.
public struct VideoConversationRecord: Codable, Sendable, Equatable {
    public var provider: LiveVoiceProvider
    public var model: String
    public var started: Date
    public var turns: [VideoConversationTurn]
    /// The video agent's: the videos it opened, as paths from the library
    /// (each keeps a copy of the conversation). Nil for a video's own.
    public var videos: [String]?

    public init(provider: LiveVoiceProvider, model: String, started: Date, turns: [VideoConversationTurn], videos: [String]? = nil) {
        self.provider = provider
        self.model = model
        self.started = started
        self.turns = turns
        self.videos = videos
    }
}

extension VideoConversationRecord {
    /// A saved conversation with its file, for a list.
    public struct Saved: Identifiable, Sendable, Equatable {
        public let file: URL
        public let record: VideoConversationRecord
        public var id: String { file.path }

        public init(file: URL, record: VideoConversationRecord) {
            self.file = file
            self.record = record
        }
    }

    /// The documents written from conversations kept in a folder, newest first.
    public static func documents(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension == "html" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// The conversations kept in a folder (a video's `.conversations`, or the agent's), newest first.
    public static func all(in folder: URL) -> [Saved] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? VideoDigestInbox.decoder.decode(VideoConversationRecord.self, from: Data(contentsOf: file))).map { Saved(file: file, record: $0) }
        }
        .sorted { $0.record.started > $1.record.started }
    }
}

extension VideoDigestFolder {
    /// The spoken conversations about the video, one file each (FR-90).
    public var conversations: URL { file(".conversations") }
}

/// The microphone and the loudspeaker of a conversation.
public protocol LiveVoiceAudio: AnyObject, Sendable {
    /// Starts capturing; `microphone` gets PCM16 mono at `LiveVoice.sampleRate`.
    func start(microphone: @escaping @Sendable (Data) -> Void) async throws
    /// Plays the model's speech (PCM16 mono at `LiveVoice.sampleRate`), after what is queued.
    func play(_ pcm: Data, item: String?)
    /// Stops the playback and drops what is queued. Gives the answer that
    /// was playing and how much of it was heard.
    func interrupt() -> (item: String?, playedMilliseconds: Int)
    func stop() async
    /// The model gets silence in place of the microphone.
    var isMuted: Bool { get set }
    /// The kind of microphone, for OpenAI's noise filter; nil sends none.
    var noiseReduction: LiveVoiceNoiseReduction? { get }
}

public extension LiveVoiceAudio {
    var noiseReduction: LiveVoiceNoiseReduction? { nil }
}

/// One spoken conversation about a video.
@MainActor
public final class VideoConversation: ObservableObject {
    public enum State: Equatable, Sendable {
        case idle
        case connecting
        case listening
        case ended(String?)
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var turns: [VideoConversationTurn] = []
    /// What went wrong on the way, when something did.
    @Published public private(set) var notice: String?
    @Published public var muted = false {
        didSet { gate() }
    }

    /// The microphone is open only while the user says so (`speaking`): for
    /// places where other people talk and the model would answer them.
    @Published public var onDemand = false {
        didSet { gate() }
    }

    /// With `onDemand`: the user is speaking to the model now.
    @Published public var speaking = false {
        didSet { gate() }
    }

    /// What the model hears: the microphone, or silence. Closing it after
    /// speaking is what tells the model the question is over.
    private func gate() {
        audio.isMuted = muted || dictating || (onDemand && !speaking)
    }

    /// The user is dictating with untype: the model must not hear it.
    /// Its microphone would also hear the model, so the model stops talking
    /// and what it says meanwhile is not played.
    public var dictating = false {
        didSet {
            gate()
            if dictating, !oldValue {
                stopPlayback()
            }
        }
    }

    public let title: String
    public let settings: VideoConversationSettings
    /// Counts and times only: never what was said or searched.
    public var onEvent: (String) -> Void = { _ in }

    /// Where the conversation is kept: every folder gets the same file.
    private var keptIn: [URL]
    let instruction: String
    private let audio: LiveVoiceAudio
    private let toolbox: LiveVoiceToolbox
    private let search: WebSearchTool
    private let urlSession: URLSession
    private var started = Date()
    /// The name of the conversation's file (and its documents' first part);
    /// set from the file of a conversation that is continued.
    private var name: String?
    private var stem: String { name ?? Self.stamp.string(from: started) }
    private let current = SessionBox()
    private var resumeHandle: String?
    private var reconnects = 0
    private var endedByUser = false
    private var openUser: Int?
    private var openModel: Int?
    private var userTurns: [String: Int] = [:]
    private var speechEndedAt: Date?
    /// The answer the user cut off: its late audio is not played.
    private var cutOff: String?
    private var answers = 0
    private var toolCalls = 0
    /// Answers cut off by the user's voice (or by a sound taken for it).
    private var interruptions = 0

    /// About one video (FR-90). Throws when the video has no transcript here or it is too long.
    /// `documents`: with it the model can write a document from the conversation (FR-92).
    /// `continuing`: an earlier conversation about it, which goes on in the
    /// same file; one the video agent had (a copy kept here) goes on in a new
    /// file, so the agent's own copy is left as it was.
    public convenience init(folder: VideoDigestFolder, settings: VideoConversationSettings, audio: LiveVoiceAudio, documents: VideoConversationDocuments? = nil, continuing: VideoConversationRecord.Saved? = nil, searchHTTP: @escaping WebSearchTool.HTTP = WebSearchTool.live, urlSession: URLSession = .shared) throws {
        let search = WebSearchTool(apiKey: settings.searchKey, settings: settings.search, http: searchHTTP)
        let (title, instruction) = try VideoConversationContext.instruction(for: folder, tools: WebSearchTool.tools + (documents == nil ? [] : [VideoConversationDocuments.tool]))
        let sameFile = continuing.map { ($0.record.videos ?? []).isEmpty } ?? false
        self.init(title: title, instruction: instruction, toolbox: search, search: search, keptIn: folder.conversations, settings: settings, audio: audio, documents: documents, continuing: continuing, sameFile: sameFile, urlSession: urlSession)
    }

    /// With any instruction and tools (the video agent, FR-91). `search`:
    /// the web search among the tools, whose sizes can change while talking.
    /// `keptIn`: the folder that gets the conversation's file.
    /// `continuing`: an earlier conversation to go on from (FR-95): the model
    /// is given what was said, and the turns are shown again. `sameFile`:
    /// it is saved over the earlier one's file (else in a new one).
    public init(title: String, instruction: String, toolbox: LiveVoiceToolbox, search: WebSearchTool, keptIn: URL, settings: VideoConversationSettings, audio: LiveVoiceAudio, documents: VideoConversationDocuments? = nil, continuing saved: VideoConversationRecord.Saved? = nil, sameFile: Bool = true, urlSession: URLSession = .shared) {
        self.documents = documents
        self.title = title
        if let continuing = saved?.record {
            let agent = toolbox.tools.contains { $0.name == "open_video" }
            let room = max(0, VideoConversationContext.tokenLimit - VideoConversationContext.estimatedTokens(instruction))
            self.instruction = instruction + "\n" + VideoConversationContext.earlier(continuing.turns, started: continuing.started, agent: agent, tokens: room)
        } else {
            self.instruction = instruction
        }
        self.toolbox = toolbox
        self.search = search
        self.keptIn = [keptIn]
        self.settings = settings
        self.audio = audio
        self.urlSession = urlSession
        if let saved {
            let continuing = saved.record
            // Numbered anew: ids must be unique for the lists on screen.
            turns = continuing.turns.filter { !$0.text.isEmpty }.enumerated().map { index, turn in
                VideoConversationTurn(id: index, role: turn.role, text: turn.text, at: turn.at)
            }
            if sameFile {
                // The file's own name, not one made again from the start
                // (which depends on the time zone).
                started = continuing.started
                name = saved.file.deletingPathExtension().lastPathComponent
            }
        }
        documentsWritten = Self.documentsWritten(in: keptIn, stamp: stem)
    }

    /// How many documents a continued conversation already has (its
    /// documents are numbered on from there, not written over).
    static func documentsWritten(in folder: URL, stamp: String) -> Int {
        let prefix = stamp + "-document-"
        return VideoConversationRecord.documents(in: folder).compactMap { file -> Int? in
            let name = file.deletingPathExtension().lastPathComponent
            return name.hasPrefix(prefix) ? Int(name.dropFirst(prefix.count)) : nil
        }.max() ?? 0
    }

    /// The conversation is also kept in this folder from now on (a video
    /// the agent opened keeps the conversation about it).
    public func alsoKeep(in folder: URL) {
        guard !keptIn.contains(folder) else {
            return
        }
        keptIn.append(folder)
        save()
    }

    private let documents: VideoConversationDocuments?
    /// The web pages read in the conversation, for a document written from it.
    private var sources: [VideoConversationMaterial.Source] = []
    private var documentsWritten = 0

    private var tools: [LiveVoiceTool] {
        toolbox.tools + (documents == nil ? [] : [VideoConversationDocuments.tool])
    }

    /// Nothing is in progress since then: no answer being given, no tool running.
    @Published public private(set) var quietSince: Date?
    private var toolsRunning = 0

    /// The search's numbers, changeable while talking.
    public var searchSettings: WebSearchSettings {
        get { search.settings }
        set { search.settings = newValue }
    }

    public func start() async {
        guard state == .idle else {
            return
        }
        state = .connecting
        gate()
        do {
            let current = self.current
            try await audio.start { pcm in current.session?.send(audio: pcm) }
        } catch {
            state = .ended(error.localizedDescription)
            return
        }
        onEvent("video talk: \(turns.isEmpty ? "started" : "continued after \(turns.count) turns") with \(settings.provider.rawValue), about \(VideoConversationContext.estimatedTokens(instruction)) tokens to start with")
        connect()
    }

    public func end() {
        guard !endedByUser else {
            return
        }
        endedByUser = true
        current.session?.close()
        finish(nil)
    }

    private func connect() {
        let session = LiveVoiceSession(
            .init(provider: settings.provider, model: settings.model, apiKey: settings.apiKey, transcriptionModel: settings.transcriptionModel, endpoint: settings.endpoint, instruction: instruction, tools: tools, resumeHandle: resumeHandle,
                  // Azure's realtime is not known to take it (plan-087): only OpenAI's.
                  noiseReduction: settings.provider == .openai ? audio.noiseReduction : nil),
            urlSession: urlSession
        )
        current.session = session
        Task { [weak self] in
            for await event in session.events() {
                await self?.handle(event, from: session)
            }
        }
    }

    private func handle(_ event: LiveVoiceEvent, from session: LiveVoiceSession) {
        guard session === current.session else {
            return
        }
        switch event {
        case .turnComplete where toolsRunning == 0:
            quietSince = Date()
        case .ready, .resumeHandle, .goingAway, .closed, .failure, .turnComplete:
            break
        default:
            quietSince = nil
        }
        switch event {
        case .ready:
            state = .listening
        case .userSpeechStarted, .interrupted:
            stopPlayback()
        case .userSpeechEnded:
            speechEndedAt = Date()
        case .userTurn(let id):
            userTurns[id] = add(.user, "")
            openModel = nil
        case .userText(let text, let id, let replaces):
            let index: Int
            if let id {
                index = userTurns[id] ?? add(.user, "")
                userTurns[id] = index
            } else {
                index = openUser ?? add(.user, "")
                openUser = index
                openModel = nil
            }
            turns[index].text = replaces ? text : turns[index].text + text
        case .modelText(let text):
            let index = openModel ?? add(.model, "")
            openModel = index
            openUser = nil
            turns[index].text += text
        case .audio(let pcm, let item):
            if let since = speechEndedAt {
                speechEndedAt = nil
                answers += 1
                onEvent("video talk: answer \(answers) began \(Int(Date().timeIntervalSince(since) * 1000)) ms after the question ended")
            }
            // Not while the user dictates, and not the rest of an answer that was cut off.
            if !dictating, item == nil || item != cutOff {
                audio.play(pcm, item: item)
            }
        case .turnComplete:
            openUser = nil
            openModel = nil
            save()
        case .toolCalls(let calls):
            openModel = nil
            run(calls, on: session)
        case .resumeHandle(let handle):
            resumeHandle = handle
        case .goingAway:
            // Gemini ends a connection after some minutes: go on in a new one.
            if resumeHandle != nil {
                reconnect()
            }
        case .failure(let message):
            notice = message
            onEvent("video talk: the model reported an error")
        case .closed(let reason):
            guard !endedByUser else {
                return
            }
            if settings.provider == .gemini, resumeHandle != nil, state == .listening, reconnects < 8 {
                reconnect()
            } else {
                finish(reason)
            }
        }
    }

    /// Stops the model's voice and drops what is queued. OpenAI leaves the
    /// playback to the app, so it is told how much of the answer was heard.
    private func stopPlayback() {
        let played = audio.interrupt()
        if played.item != nil || played.playedMilliseconds > 0 {
            interruptions += 1
            onEvent("video talk: interruption \(interruptions) cut off an answer after \(played.playedMilliseconds) ms of it")
        }
        if let item = played.item {
            cutOff = item
            current.session?.interrupted(item: item, playedMilliseconds: played.playedMilliseconds)
        }
        openModel = nil
    }

    private func reconnect() {
        reconnects += 1
        onEvent("video talk: reconnecting (\(reconnects))")
        let old = current.session
        connect()
        old?.close()
    }

    private func run(_ calls: [LiveVoiceToolCall], on session: LiveVoiceSession) {
        let entries = calls.map { ($0, add(.tool, "\($0.name) \($0.arguments)")) }
        toolsRunning += 1
        Task { [weak self, toolbox] in
            var results: [(call: LiveVoiceToolCall, output: String)] = []
            for (call, index) in entries {
                let began = Date()
                let output: String
                if call.name == VideoConversationDocuments.tool.name, let self {
                    output = await self.writeDocument(call.arguments)
                } else {
                    output = await toolbox.run(name: call.name, arguments: call.arguments)
                }
                results.append((call, output))
                self?.finished(call, output: output, turn: index, seconds: Date().timeIntervalSince(began))
            }
            self?.toolsRunning -= 1
            session.send(toolResults: results)
        }
    }

    private func finished(_ call: LiveVoiceToolCall, output: String, turn index: Int, seconds: TimeInterval) {
        toolCalls += 1
        onEvent("video talk: \(call.name) took \(Int(seconds * 1000)) ms, \(output.count) characters")
        turns[index].text += "\n" + Self.summary(of: output)
        remember(output)
        save()
    }

    /// Keeps the pages a web tool read, for a document.
    private func remember(_ output: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            return
        }
        var read: [(url: String, title: String, content: String)] = []
        for result in object["results"] as? [[String: Any]] ?? [] {
            if let url = result["url"] as? String, let content = result["content"] as? String ?? result["extract"] as? String, !content.isEmpty {
                read.append((url, result["title"] as? String ?? "", content))
            }
        }
        if object["results"] == nil, let url = object["url"] as? String, let content = object["content"] as? String {
            read.append((url, "", content))
        }
        for page in read {
            if let index = sources.firstIndex(where: { $0.url == page.url }) {
                // The whole page replaces the search's short extract.
                if page.content.count > sources[index].content.count {
                    sources[index].content = page.content
                }
            } else {
                sources.append(.init(url: page.url, title: page.title, content: page.content))
            }
        }
    }

    /// The videos this conversation is kept with (the one it is about, or those the agent opened).
    private func videos() -> [VideoConversationMaterial.Video] {
        var budget = VideoConversationDocumentWriter.transcriptCharacters
        return keptIn.compactMap { kept -> VideoConversationMaterial.Video? in
            guard let folder = try? VideoDigestFolder(url: kept.deletingLastPathComponent()), let info = (try? VideoDigestPipeline.job(folder))?.video else {
                return nil
            }
            let transcript = VideoConversationContext.transcript(VideoDigestPipeline.readSegments(folder))
            guard !transcript.isEmpty, transcript.count <= budget else {
                return .init(info: info, transcript: nil)
            }
            budget -= transcript.count
            return .init(info: info, transcript: transcript)
        }
    }

    /// Writes a document from the conversation so far (FR-92) beside its
    /// record; the answer tells the voice model what was written.
    private func writeDocument(_ arguments: String) async -> String {
        guard let documents else {
            return LiveVoiceWire.json(["error": "Documents cannot be written here."])
        }
        do {
            let given = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            guard let language = (given["language"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty else {
                throw VideoDigestError.source("write_document needs the language to write in.")
            }
            let llm = try documents.llm()
            let material = VideoConversationMaterial(videos: videos(), turns: turns.filter { !$0.text.hasPrefix(VideoConversationDocuments.tool.name) }, sources: sources, started: started)
            guard material.turns.contains(where: { $0.role == .user && !$0.text.isEmpty }) else {
                throw VideoDigestError.source("Nothing has been said yet to write a document from.")
            }
            let document = try await VideoConversationDocumentWriter(llm: llm).write(material, focus: given["focus"] as? String ?? "", language: language, title: given["title"] as? String)
            let page = VideoConversationDocumentPage(document: document, material: material, voiceModel: "\(settings.provider.title) (\(settings.model))", textModel: llm.model)
            documentsWritten += 1
            let name = "\(stem)-document-\(documentsWritten)"
            let html = Data(page.html().utf8)
            let docx = documents.docx() ? try page.docx() : nil
            var shown: URL?
            for (index, folder) in keptIn.enumerated() {
                if index > 0, !FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path) {
                    continue
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent(name + ".html")
                try html.write(to: file, options: .atomic)
                try docx?.write(to: folder.appendingPathComponent(name + ".docx"), options: .atomic)
                // The copy beside a video is the one to show, when there is one.
                if shown == nil || index > 0 {
                    shown = shown.map { _ in file } ?? file
                }
            }
            onEvent("video talk: a document of \(document.sections.count) sections was written from \(material.turns.count) turns, \(material.videos.count) videos, \(material.sources.count) pages")
            if let shown {
                documents.written?(shown)
            }
            return LiveVoiceWire.json(["done": "The document was written and saved.", "title": document.title, "sections": document.sections.map(\.title), "word_file": docx != nil])
        } catch {
            return LiveVoiceWire.json(["error": error.localizedDescription])
        }
    }

    /// What a tool gave back, for the list of turns: the results' titles and
    /// addresses and how much content came, not the content.
    static func summary(of output: String) -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            return "\(output.count) characters"
        }
        if let error = object["error"] as? String {
            return "Failed: \(error)"
        }
        if let results = object["results"] as? [[String: Any]] {
            return results.map { result in
                let content = (result["content"] as? String).map { " [content: \($0.count.formatted()) characters]" } ?? ""
                return "\(result["number"] as? Int ?? 0). \(result["title"] as? String ?? "") — \(result["url"] as? String ?? "")\(content)"
            }.joined(separator: "\n")
        }
        if let content = object["content"] as? String {
            return "\(object["url"] as? String ?? "") [content: \(content.count.formatted()) characters]"
        }
        if let videos = object["videos"] as? [[String: Any]] {
            let lines = videos.map { "\($0["number"] as? Int ?? 0). \($0["title"] as? String ?? "") — \($0["channel"] as? String ?? "")" }
            return (lines + [object["note"] as? String].compactMap { $0 }).joined(separator: "\n")
        }
        if let transcript = object["transcript"] as? String {
            return "\(object["title"] as? String ?? "") [transcript: \(transcript.count.formatted()) characters]"
        }
        if let sections = object["sections"] as? [String], let title = object["title"] as? String {
            return "“\(title)”: " + sections.joined(separator: " · ")
        }
        if let done = object["done"] as? String {
            return done
        }
        if object["following"] != nil || object["topics"] != nil {
            return ["following", "muted", "topics"].compactMap { key in
                (object[key] as? [String]).map { "\(key): \($0.isEmpty ? "none" : $0.joined(separator: ", "))" }
            }.joined(separator: "\n")
        }
        return "\(output.count) characters"
    }

    private func add(_ role: VideoConversationTurn.Role, _ text: String) -> Int {
        turns.append(VideoConversationTurn(id: turns.count, role: role, text: text, at: Date()))
        return turns.count - 1
    }

    private func finish(_ reason: String?) {
        state = .ended(reason)
        current.session = nil
        let audio = self.audio
        Task { await audio.stop() }
        save()
        onEvent("video talk: ended after \(Int(Date().timeIntervalSince(started))) s, \(answers) answers, \(interruptions) interrupted, \(toolCalls) tool calls\(reason == nil ? "" : " (closed by the service)")")
    }

    /// The videos the agent opened, as paths from the library (nil for a video's own).
    private var videosKept: [String]? {
        guard keptIn.count > 1 else {
            return nil
        }
        let library = keptIn[0].deletingLastPathComponent().standardizedFileURL.path + "/"
        return keptIn.dropFirst().compactMap { kept in
            let video = kept.deletingLastPathComponent().standardizedFileURL.path
            return video.hasPrefix(library) ? String(video.dropFirst(library.count)) : nil
        }
    }

    /// Where this conversation is kept.
    public var file: URL {
        keptIn[0].appendingPathComponent(stem + ".json")
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        return formatter
    }()

    private func save() {
        let said = turns.filter { !$0.text.isEmpty }
        guard !said.isEmpty else {
            return
        }
        do {
            let record = try VideoDigestInbox.encoder.encode(VideoConversationRecord(provider: settings.provider, model: settings.model, started: started, turns: said, videos: videosKept))
            for (index, folder) in keptIn.enumerated() {
                // A video deleted meanwhile must not come back as a folder with only this file in it.
                if index > 0, !FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path) {
                    continue
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try record.write(to: folder.appendingPathComponent(file.lastPathComponent), options: .atomic)
            }
        } catch {
            notice = "The conversation could not be saved: \(error.localizedDescription)"
        }
    }
}

/// The connection in use, read from the microphone's thread.
private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LiveVoiceSession?

    var session: LiveVoiceSession? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// A recorded question in place of the microphone, for checks without one
/// (`untype video-talk --audio-file`): the file once, at the pace it was
/// spoken, then silence. What the model says is counted, not played.
public final class LiveVoiceFileAudio: LiveVoiceAudio, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting = Data()
    private var feeding: Task<Void, Never>?
    private var played = 0
    public var isMuted = false

    /// `pcm`: PCM16 mono at `LiveVoice.sampleRate`.
    public init(pcm: Data = Data()) {
        waiting = pcm
    }

    /// A recording to play to the model after what is waiting.
    public func say(_ pcm: Data) {
        lock.withLock { waiting.append(pcm) }
    }

    /// Seconds of the model's speech received.
    public var secondsPlayed: Double {
        Double(lock.withLock { played }) / Double(LiveVoice.sampleRate * 2)
    }

    public func start(microphone: @escaping @Sendable (Data) -> Void) async throws {
        let chunk = LiveVoice.sampleRate * 2 / 10
        feeding = Task { [weak self] in
            // The connection needs a moment before audio is accepted.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            while !Task.isCancelled, let self {
                let piece = self.lock.withLock { () -> Data in
                    let piece = self.waiting.prefix(chunk)
                    self.waiting.removeFirst(piece.count)
                    return Data(piece)
                }
                microphone(piece.count == chunk ? piece : piece + Data(count: chunk - piece.count))
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    public func play(_ pcm: Data, item: String?) {
        lock.withLock { played += pcm.count }
    }

    public func interrupt() -> (item: String?, playedMilliseconds: Int) {
        (nil, 0)
    }

    public func stop() async {
        feeding?.cancel()
    }
}
