#if os(macOS)
import AppKit
import Foundation
import SwiftUI

/// The video digests on the Mac: the window's requests and the iPhone's
/// (from iCloud), one at a time.
@MainActor
public final class VideoDigestModel: ObservableObject {
    public static let languages = ["English", "Greek", "French", "German", "Spanish", "Italian"]

    @Published public var address = ""
    /// "" = the language spoken in the video.
    @Published public var language = ""
    @Published public var docx = false
    /// What a request makes (FR-88).
    @Published public var output: VideoDigestOutput = .digest
    @Published public private(set) var running: String?
    @Published public private(set) var progress = ""
    @Published public private(set) var waiting = 0
    @Published public var problem: String?
    @Published public private(set) var entries: [VideoDigestEntry] = []

    /// The analysis model: the model of Refine, set by the app.
    public var llmConfig: (() throws -> LLMConfig)?
    public var onEvent: (String) -> Void = { _ in }

    /// `adding`: an output to add to the folder being resumed (`request.docx`: with a Word document).
    private var queue: [(VideoDigestRequest, inbox: (VideoDigestInboxRequest, URL)?, resume: URL?, adding: VideoDigestOutput?)] = []
    private var timer: Timer?
    /// The window where a video is talked about (FR-90), made when first used.
    private var talkWindow: VideoConversationWindowController?

    public init() {}

    /// Opens the conversation window on a video.
    public func talk(about entry: VideoDigestEntry) {
        conversationWindow().show(entry)
    }

    /// Opens the conversation window on the video agent (FR-91): new videos,
    /// a chosen one transcribed and talked about, followed and muted channels.
    public func talkToAgent() {
        do {
            conversationWindow().showAgent(library: try settings().library)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func conversationWindow() -> VideoConversationWindowController {
        let window = talkWindow ?? VideoConversationWindowController()
        talkWindow = window
        window.model.onEvent = onEvent
        window.model.dictating = dictating
        window.model.llm = llmConfig
        window.model.wantsDocx = { [weak self] in self?.docx ?? false }
        window.model.transcribe = { [weak self] url in
            guard let self else { throw VideoDigestError.configuration("untype is closing.") }
            return try await self.transcribe(url)
        }
        window.model.changed = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        return window
    }

    /// The library's folder, for the channels sheet; nil (with the reason shown) when it is not set.
    public func library() -> URL? {
        do {
            return try settings().library
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    /// Only a video's transcript, from its captions, for the agent: through
    /// this model, so the list shows it being made and nothing else starts meanwhile.
    func transcribe(_ url: String) async throws -> URL {
        guard running == nil else {
            throw VideoDigestError.configuration("untype is making another video now. Try again when it is done.")
        }
        running = url
        progress = "Reading the captions"
        defer {
            running = nil
            progress = ""
            if let settings = try? settings() {
                entries = VideoDigestEntry.all(in: settings.library)
            }
            if !queue.isEmpty {
                Task { await runNext() }
            }
        }
        let settings = try settings()
        guard let llmConfig else {
            throw VideoDigestError.configuration("No language model is set for the digest.")
        }
        let pipeline = VideoDigestPipeline(
            media: YtDlpMediaSource(settings: settings),
            analyzer: VideoDigestAnalyzer(llm: try llmConfig()),
            transcriber: nil,
            device: "mac",
            onEvent: { [weak self] line in Task { @MainActor in self?.onEvent("diagnostic.info: [untype] \(line)") } }
        )
        try FileManager.default.createDirectory(at: settings.library, withIntermediateDirectories: true)
        return try await pipeline.transcribe(VideoDigestRequest(url: url, language: language.isEmpty ? nil : language, docx: docx, output: output), library: settings.library, progress: { _ in }).url
    }

    /// The user is dictating with untype: a conversation's model must not hear it.
    public var dictating = false {
        didSet { talkWindow?.model.dictating = dictating }
    }

    private func settings() throws -> VideoDigestMacSettings {
        try VideoDigestMacSettings.load(MeetingAssistantSettings.environment())
    }

    /// Looks at the library and the iCloud requests now and every 30 s.
    public func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func refresh() {
        guard let settings = try? settings() else { return }
        entries = VideoDigestEntry.all(in: settings.library)
        for file in VideoDigestInbox.waiting(settings.library) {
            guard let claimed = VideoDigestInbox.claim(file) else { continue }
            onEvent("diagnostic.info: [untype] video digest: a request from the \(claimed.0.from) was picked up")
            enqueue(claimed.0.request, inbox: claimed, resume: nil)
        }
    }

    public var canStart: Bool {
        YouTubeVideo.videoID(from: address) != nil
    }

    public func startFromWindow() {
        guard canStart else {
            problem = "This is not a YouTube address."
            return
        }
        problem = nil
        enqueue(VideoDigestRequest(url: address.trimmingCharacters(in: .whitespacesAndNewlines), language: language.isEmpty ? nil : language, docx: docx, output: output), inbox: nil, resume: nil)
        address = ""
    }

    public func resume(_ entry: VideoDigestEntry) {
        guard let job = try? VideoDigestPipeline.job(VideoDigestFolder(url: entry.folder)) else { return }
        enqueue(job.request, inbox: nil, resume: entry.folder)
    }

    /// Removes a video from the library (to the Trash).
    public func delete(_ entry: VideoDigestEntry) {
        // A conversation about it would write into the deleted folder.
        if talkWindow?.model.entry?.id == entry.id {
            talkWindow?.model.end()
        }
        do {
            try entry.delete()
            onEvent("diagnostic.info: [untype] video digest: a video was moved to the Trash")
        } catch {
            problem = error.localizedDescription
        }
        if let settings = try? settings() {
            entries = VideoDigestEntry.all(in: settings.library)
        }
    }

    /// Opens the page of a video that has only its transcript (made anew, with its conversations).
    public func openTranscript(_ entry: VideoDigestEntry) {
        do {
            NSWorkspace.shared.open(try VideoTranscriptPage.write(for: entry.folder))
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Makes the full transcript of a digested video, or the digest of a transcribed one.
    public func add(_ output: VideoDigestOutput, to entry: VideoDigestEntry) {
        guard var request = try? VideoDigestPipeline.job(VideoDigestFolder(url: entry.folder)).request else { return }
        request.docx = docx
        enqueue(request, inbox: nil, resume: entry.folder, adding: output)
    }

    private func enqueue(_ request: VideoDigestRequest, inbox: (VideoDigestInboxRequest, URL)?, resume: URL?, adding: VideoDigestOutput? = nil) {
        queue.append((request, inbox, resume, adding))
        waiting = queue.count
        if running == nil {
            Task { await runNext() }
        }
    }

    private func runNext() async {
        guard !queue.isEmpty else {
            running = nil
            waiting = 0
            return
        }
        let (request, inbox, resume, adding) = queue.removeFirst()
        waiting = queue.count
        running = request.url
        progress = "Starting"
        var made: URL?
        var failure: String?
        do {
            let settings = try settings()
            guard let llmConfig else {
                throw VideoDigestError.configuration("No language model is set for the digest.")
            }
            let environment = try MeetingAssistantSettings.environment()
            let soniox = environment["SONIOX_API_KEY"].flatMap { $0.isEmpty ? nil : SonioxFileTranscriber(apiKey: $0, languageHints: []) }
            let pipeline = VideoDigestPipeline(
                media: YtDlpMediaSource(settings: settings),
                analyzer: VideoDigestAnalyzer(llm: try llmConfig()),
                transcriber: soniox,
                device: "mac",
                onEvent: { [weak self] line in Task { @MainActor in self?.onEvent("diagnostic.info: [untype] \(line)") } }
            )
            let report: @Sendable (String) -> Void = { [weak self] line in
                Task { @MainActor in self?.progress = line }
            }
            try FileManager.default.createDirectory(at: settings.library, withIntermediateDirectories: true)
            let folder: VideoDigestFolder
            if let resume, let adding {
                folder = try await pipeline.add(adding, to: VideoDigestFolder(url: resume), docx: request.docx, progress: report)
            } else if let resume {
                folder = try await pipeline.resume(VideoDigestFolder(url: resume), progress: report)
            } else {
                folder = try await pipeline.run(request, library: settings.library, progress: report)
            }
            made = folder.url
            if inbox == nil {
                let page = adding == .transcript ? folder.transcriptHTML : (adding == .digest ? folder.html : folder.page)
                if let page, FileManager.default.fileExists(atPath: page.path) {
                    NSWorkspace.shared.open(page)
                }
            }
        } catch {
            failure = error.localizedDescription
            if inbox == nil {
                problem = error.localizedDescription
            }
        }
        if let (request, claimed) = inbox {
            VideoDigestInbox.finish(request, claimed: claimed, folder: made, error: failure)
        }
        if let settings = try? settings() {
            entries = VideoDigestEntry.all(in: settings.library)
        }
        running = nil
        progress = ""
        await runNext()
    }
}

struct VideoDigestView: View {
    @ObservedObject var model: VideoDigestModel
    @State private var deleting: VideoDigestEntry?
    @State private var channelsLibrary: LibraryFolder?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("YouTube address", text: $model.address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(model.startFromWindow)
                Button("Paste") {
                    model.address = NSPasteboard.general.string(forType: .string) ?? ""
                }
            }
            HStack(spacing: 16) {
                Picker("Make", selection: $model.output) {
                    ForEach(VideoDigestOutput.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                .help("Digest: what the video says and how. Full transcript: every word said, punctuated and in sections with notes.")
                Spacer()
            }
            HStack(spacing: 16) {
                Picker("Language", selection: $model.language) {
                    Text("As spoken in the video").tag("")
                    ForEach(VideoDigestModel.languages, id: \.self) { Text($0).tag($0) }
                }
                .frame(maxWidth: 280)
                Toggle("Also a Word document", isOn: $model.docx)
                Spacer()
                Button(model.output == .transcript ? "Transcribe" : "Digest") { model.startFromWindow() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canStart)
            }
            if let running = model.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(running).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(model.progress + (model.waiting > 0 ? " · \(model.waiting) waiting" : "")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let problem = model.problem {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button { model.problem = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(8)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            Divider()
            HStack {
                Text("Videos").font(.headline)
                Spacer()
                Button("Channels…") { channelsLibrary = model.library().map(LibraryFolder.init) }
                    .help("The YouTube channels you follow, the muted ones and your topics")
                Button { model.talkToAgent() } label: { Label("Agent", systemImage: "waveform.and.mic") }
                    .help("Ask by voice for new videos of your channels and topics, have one transcribed and talk about it")
            }
            List(model.entries) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).lineLimit(2)
                        Text(status(entry)).font(.caption).foregroundStyle(entry.error == nil ? Color.secondary : Color.orange).lineLimit(2)
                    }
                    Spacer()
                    if let html = entry.html {
                        Button(entry.transcriptHTML == nil ? "Open" : "Digest") { NSWorkspace.shared.open(html) }
                    }
                    if let transcript = entry.transcriptHTML {
                        Button(entry.html == nil ? "Open" : "Transcript") { NSWorkspace.shared.open(transcript) }
                            .help("The full transcript")
                    }
                    if entry.transcriptOnly {
                        Button("Open") { model.openTranscript(entry) }
                            .help("The transcript as it was read, with the conversations about the video")
                    }
                    if entry.canTalk {
                        Button { model.talk(about: entry) } label: { Image(systemName: "waveform.and.mic") }
                            .help("Talk about this video with a voice model that has its transcript and a web search")
                    }
                    if entry.transcriptOnly, model.running == nil {
                        Button("+ Digest") { model.add(.digest, to: entry) }
                            .help("Make the digest of this video")
                        Button("+ Transcript") { model.add(.transcript, to: entry) }
                            .help("Make the full transcript of this video")
                    } else if entry.stage != .done, model.running == nil {
                        Button("Resume") { model.resume(entry) }
                    } else if entry.stage == .done, model.running == nil {
                        if entry.transcriptHTML == nil {
                            Button("+ Transcript") { model.add(.transcript, to: entry) }
                                .help("Make the full transcript of this video")
                        } else if entry.html == nil {
                            Button("+ Digest") { model.add(.digest, to: entry) }
                                .help("Make the digest of this video")
                        }
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([entry.folder])
                    } label: { Image(systemName: "folder") }
                    .help("Show in Finder")
                    Button {
                        deleting = entry
                    } label: { Image(systemName: "trash") }
                    .help("Delete this video (to the Trash)")
                    // The video being made is not finished: it cannot be deleted meanwhile.
                    .disabled(model.running != nil && entry.stage != .done)
                }
                .contextMenu {
                    if entry.canTalk {
                        Button("Talk about it…") { model.talk(about: entry) }
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
                    Button("Delete…", role: .destructive) { deleting = entry }
                        .disabled(model.running != nil && entry.stage != .done)
                }
            }
            .listStyle(.inset)
            .confirmationDialog(
                "Delete “\(deleting?.title ?? "")”?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { entry in
                Button("Move to Trash", role: .destructive) { model.delete(entry) }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text("Its folder goes to the Trash with everything in it (\(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)): audio, transcript, digest, full transcript, screenshots). untype studio no longer lists it.")
            }
            Text("Requests sent from the iPhone (untype → Videos → On my Mac) are done here while untype runs.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 420)
        .onAppear { model.refresh() }
        .sheet(item: $channelsLibrary) { library in
            VideoChannelsView(model: VideoChannelsModel(library: library.url)) { channelsLibrary = nil }
        }
    }

    private func status(_ entry: VideoDigestEntry) -> String {
        let date = entry.updated.formatted(date: .abbreviated, time: .shortened)
        if let error = entry.error {
            return "Stopped: \(error)"
        }
        if entry.transcriptOnly {
            return "Transcript, for talking about it · \(date)"
        }
        return entry.stage == .done ? date : "\(entry.stage.rawValue) · \(date)"
    }
}

/// The library's folder as a sheet's item.
private struct LibraryFolder: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// The followed and muted channels and the topics (FR-91).
struct VideoChannelsView: View {
    @StateObject var model: VideoChannelsModel
    let close: () -> Void
    @State private var address = ""
    @State private var topic = ""
    @State private var text = ""
    @State private var fromText = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Channels and topics").font(.headline)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
            HStack {
                TextField("A channel's address, its handle (@name) or the address of one of its videos", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(follow)
                if model.working { ProgressView().controlSize(.small) }
                Button("Follow", action: follow).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.working)
            }
            DisclosureGroup("From a text with YouTube links", isExpanded: $fromText) {
                VStack(alignment: .leading, spacing: 8) {
                    TextEditor(text: $text)
                        .font(.callout)
                        .frame(height: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                    HStack {
                        Button("Paste") { text = NSPasteboard.general.string(forType: .string) ?? "" }
                        Button("Find the channels") { Task { await model.find(in: text) } }
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.working)
                        Spacer()
                        Text("A newsletter, notes, a list of links: the channels of the videos in it are found.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let found = model.found {
                        // A long list scrolls in its own frame, so the
                        // sheet's header and the Follow button stay visible.
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(found.channels) { item in
                                    let standing = model.standing(item.channel)
                                    Toggle(isOn: Binding(
                                        get: { model.chosen.contains(item.id) },
                                        set: { if $0 { model.chosen.insert(item.id) } else { model.chosen.remove(item.id) } }
                                    )) {
                                        Text(item.channel.name)
                                            + Text("  \(item.mentions) in the text" + (standing == .following ? " · already followed" : standing == .muted ? " · muted" : "")).font(.caption).foregroundColor(.secondary)
                                    }
                                    .disabled(standing == .following)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 180)
                        HStack {
                            if !found.channels.isEmpty {
                                Button("All") {
                                    model.chosen = Set(found.channels.filter { model.standing($0.channel) != .following }.map(\.id))
                                }
                                Button("None") { model.chosen = [] }
                            }
                            Button("Follow the \(model.chosen.count) chosen") {
                                model.followChosen()
                                if model.problem == nil {
                                    model.clearFound()
                                    text = ""
                                }
                            }
                            .disabled(model.chosen.isEmpty)
                            if found.channels.isEmpty { Text("No channel could be read from it.").font(.caption).foregroundStyle(.secondary) }
                            if found.unread > 0 { Text("\(found.unread) could not be read.").font(.caption).foregroundStyle(.orange) }
                            if found.skipped > 0 { Text("\(found.skipped) videos beyond the first \(YouTubeChannels.videoLimit) were not looked at.").font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }
                .padding(.top, 4)
            }
            if let problem = model.problem {
                Text(problem).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            List {
                Section("Following") {
                    if model.channels.following.isEmpty { Text("No channel yet.").foregroundStyle(.secondary) }
                    ForEach(model.channels.following) { channel in
                        row(channel) {
                            Button("Mute") { model.mute(channel) }.help("Its videos are never listed again")
                            Button("Remove") { model.forget(channel) }
                        }
                    }
                }
                Section("Muted") {
                    if model.channels.muted.isEmpty { Text("No channel is muted.").foregroundStyle(.secondary) }
                    ForEach(model.channels.muted) { channel in
                        row(channel) {
                            Button("Follow") { model.follow(channel) }
                            Button("Unmute") { model.forget(channel) }
                        }
                    }
                }
                Section("Topics") {
                    ForEach(model.channels.topics, id: \.self) { topic in
                        HStack {
                            Text(topic)
                            Spacer()
                            Button("Remove") { model.removeTopic(topic) }
                        }
                    }
                    HStack {
                        TextField("A topic to look for, as search terms", text: $topic)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(addTopic)
                        Button("Add", action: addTopic).disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .listStyle(.inset)
            Text("The agent lists the new videos of the followed channels and what the web search finds for the topics, never those of a muted channel. You can also ask it to follow or mute the channel of a video. The lists are in the library, shared with the iPhone.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 600, height: 620)
    }

    private func row<Buttons: View>(_ channel: VideoChannel, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack {
            Text(channel.name)
            Spacer()
            buttons()
        }
        .contextMenu {
            Button("Open on YouTube") { NSWorkspace.shared.open(URL(string: "https://www.youtube.com/channel/\(channel.id)")!) }
        }
    }

    private func follow() {
        let text = address
        Task {
            await model.follow(text)
            if model.problem == nil { address = "" }
        }
    }

    private func addTopic() {
        model.addTopic(topic)
        topic = ""
    }
}

final class VideoDigestWindowController: NSObject {
    private static let frameAutosaveName = "untype.videoDigestWindow.v1"
    private let model: VideoDigestModel
    private var window: NSWindow?

    init(model: VideoDigestModel) {
        self.model = model
    }

    @MainActor
    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        window.showOnActiveDesktop()
    }

    @MainActor
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Video digest"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VideoDigestView(model: model))
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
        return window
    }
}
#endif
