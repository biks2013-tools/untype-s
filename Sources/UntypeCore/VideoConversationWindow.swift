#if os(macOS)
import AppKit
import Combine
import Foundation
import SwiftUI

/// The window where the user talks about one video (FR-90).
@MainActor
final class VideoTalkModel: ObservableObject {
    @Published var entry: VideoDigestEntry?
    /// The video agent's conversation, not about one video (FR-91): the library it works in.
    @Published private(set) var agentLibrary: URL?
    /// The conversations kept for this video (or for the agent), newest first.
    @Published private(set) var earlier: [VideoConversationRecord.Saved] = []
    /// An earlier conversation being read.
    @Published var reading: VideoConversationRecord.Saved?
    /// The host's way to transcribe a video for the agent, and to hear that lists changed.
    /// The documents written from them (FR-92), newest first.
    @Published private(set) var earlierDocuments: [URL] = []
    /// The text model that writes documents (the digest's), and whether a Word file is wanted too.
    var llm: (() throws -> LLMConfig)?
    var wantsDocx: () -> Bool = { false }
    var transcribe: VideoAgentTools.Transcribe?
    var changed: (@Sendable () -> Void)?

    var title: String { agentLibrary != nil ? "Video agent" : entry?.title ?? "" }
    /// nil until the user chooses one (none is assumed).
    @Published var provider: LiveVoiceProvider? {
        didSet {
            guard let provider, provider != oldValue, !loading else { return }
            // Remembered for the next conversation.
            do {
                try DotenvEditor.upsert([VideoConversationSettings.providerKey: provider.rawValue], into: DotenvEditor.userEnvURL())
            } catch {
                problem = "The choice could not be saved: \(error.localizedDescription)"
            }
        }
    }
    @Published private(set) var conversation: VideoConversation?
    @Published var problem: String?
    @Published private(set) var level: Float = 0
    @Published private(set) var removesEcho = true
    @Published var results = 0
    @Published var contents = 0
    @Published var characters = 0
    /// The microphone opens only on "Speak" (kept between conversations).
    @Published var onDemand = UserDefaults.standard.bool(forKey: "untype.videoTalk.onDemand") {
        didSet {
            UserDefaults.standard.set(onDemand, forKey: "untype.videoTalk.onDemand")
            conversation?.onDemand = onDemand
        }
    }

    var onEvent: (String) -> Void = { _ in }
    var dictating = false {
        didSet { conversation?.dictating = dictating }
    }
    private var loading = false
    private var watching: AnyCancellable?

    var isTalking: Bool {
        guard let state = conversation?.state else { return false }
        return state == .connecting || state == .listening
    }

    /// Opens on a video; a conversation about another one ends first.
    func open(_ entry: VideoDigestEntry) {
        if self.entry?.id != entry.id || agentLibrary != nil {
            end()
            conversation = nil
            problem = nil
        }
        self.entry = entry
        agentLibrary = nil
        prepare()
    }

    /// Opens on the video agent.
    func openAgent(library: URL) {
        if agentLibrary == nil {
            end()
            conversation = nil
            problem = nil
        }
        entry = nil
        agentLibrary = library
        prepare()
    }

    private var conversationsFolder: URL? {
        if let agentLibrary { return VideoAgent.conversations(in: agentLibrary) }
        return entry.flatMap { try? VideoDigestFolder(url: $0.folder) }?.conversations
    }

    func loadEarlier() {
        earlier = conversationsFolder.map(VideoConversationRecord.all(in:)) ?? []
        earlierDocuments = conversationsFolder.map(VideoConversationRecord.documents(in:)) ?? []
    }

    private func prepare() {
        reading = nil
        loadEarlier()
        guard let environment = try? MeetingAssistantSettings.environment() else { return }
        loading = true
        if !isTalking {
            provider = VideoConversationSettings.provider(in: environment)
        }
        var missing: [String] = []
        if let search = try? WebSearchSettings.load(environment, missing: &missing), !isTalking {
            (results, contents, characters) = (search.results, search.contents, search.characters)
        }
        loading = false
    }

    /// `continuing`: an earlier conversation to go on from (FR-95).
    func start(continuing: VideoConversationRecord.Saved? = nil) {
        guard entry != nil || agentLibrary != nil, !isTalking else { return }
        problem = nil
        reading = nil
        do {
            var settings = try VideoConversationSettings.load(try MeetingAssistantSettings.environment(), provider: provider)
            settings.search = try WebSearchSettings(results: results, contents: contents, characters: characters)
            let audio = LiveVoiceMacAudio()
            audio.onLevel = { [weak self] level in
                Task { @MainActor in self?.level = level }
            }
            // Without a text model the conversation goes on, without the document tool.
            var documents: VideoConversationDocuments?
            if let config = try? llm?() {
                let docx = wantsDocx()
                documents = VideoConversationDocuments(llm: { config }, docx: { docx }, written: { [weak self] file in
                    Task { @MainActor in
                        NSWorkspace.shared.open(file)
                        self?.loadEarlier()
                    }
                })
            }
            let conversation: VideoConversation
            if let agentLibrary {
                guard let transcribe else {
                    throw VideoDigestError.configuration("The agent cannot transcribe videos here.")
                }
                conversation = VideoAgent.conversation(library: agentLibrary, settings: settings, audio: audio, documents: documents, changed: changed, continuing: continuing, transcribe: transcribe)
            } else if let entry {
                conversation = try VideoConversation(folder: VideoDigestFolder(url: entry.folder), settings: settings, audio: audio, documents: documents, continuing: continuing)
            } else {
                return
            }
            conversation.onEvent = { [weak self] line in self?.onEvent("diagnostic.info: [untype] \(line)") }
            conversation.dictating = dictating
            conversation.onDemand = onDemand
            self.conversation = conversation
            // The buttons follow the conversation's state.
            watching = conversation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            Task {
                await conversation.start()
                removesEcho = audio.removesEcho
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    func end() {
        conversation?.end()
        level = 0
        loadEarlier()
    }

    /// The search's numbers as typed, in force from the next search.
    func applySearch() {
        guard let conversation else { return }
        do {
            conversation.searchSettings = try WebSearchSettings(results: results, contents: contents, characters: characters)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct VideoConversationView: View {
    @ObservedObject var model: VideoTalkModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title).font(.headline).lineLimit(2)
            HStack(spacing: 12) {
                Picker("Model", selection: $model.provider) {
                    if model.provider == nil {
                        Text("Choose…").tag(LiveVoiceProvider?.none)
                    }
                    ForEach(LiveVoiceProvider.allCases, id: \.self) { Text($0.title).tag(LiveVoiceProvider?.some($0)) }
                }
                .frame(maxWidth: 300)
                .disabled(model.isTalking)
                Spacer()
                if model.isTalking {
                    if let conversation = model.conversation {
                        MuteToggle(conversation: conversation)
                    }
                    Button("End") { model.end() }
                } else {
                    Button(model.reading == nil ? "Talk" : "New conversation") { model.start() }
                        .keyboardShortcut(model.reading == nil ? .defaultAction : nil)
                        .disabled(model.provider == nil)
                }
            }
            HStack(spacing: 14) {
                Text("Web search:").foregroundStyle(.secondary)
                number("results", $model.results, width: 44)
                number("with content", $model.contents, width: 44)
                number("characters a page", $model.characters, width: 72)
                Spacer()
            }
            .font(.callout)
            .help("How many results a search lists, for how many of the first ones the page content comes along, and the most characters of one page. Changes apply from the next search.")
            HStack(spacing: 12) {
                Toggle("Open the microphone only when I press Speak", isOn: $model.onDemand)
                    .help("For a room where other people talk: the model hears nothing until you press Speak, and answers when you press it again.")
                Spacer()
                if model.isTalking, model.onDemand, let conversation = model.conversation {
                    SpeakButton(conversation: conversation)
                }
            }
            .font(.callout)
            if let reading = model.reading {
                HStack {
                    Text("Conversation of \(reading.record.started.formatted(date: .abbreviated, time: .shortened)) · \(reading.record.provider.title)").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([reading.file]) }
                    Button("Close") { model.reading = nil }
                    Button("Continue") { model.start(continuing: reading) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.provider == nil)
                        .help("Go on with this conversation: the model is told what was said, and the new turns are added to it.")
                }
                VideoConversationTurnList(turns: reading.record.turns, modelName: reading.record.provider.title)
            } else if let conversation = model.conversation {
                VideoConversationTurns(conversation: conversation, level: model.level, removesEcho: model.removesEcho)
            } else {
                Text(model.agentLibrary != nil
                     ? "Ask for the new videos of the channels you follow and of your topics, have one transcribed and talk about it, or ask to follow or mute a channel. Speak when it says “Listening”; you can talk over it to interrupt. Each minute is charged by the model's provider."
                     : "The model gets this video's whole transcript and a web search. Speak when it says “Listening”; you can talk over it to interrupt. Each minute is charged by the model's provider.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if !model.isTalking, model.reading == nil, !(model.earlier.isEmpty && model.earlierDocuments.isEmpty) {
                HStack {
                    if !model.earlier.isEmpty {
                        Menu("Earlier conversations (\(model.earlier.count))") {
                            ForEach(model.earlier) { saved in
                                Button("\(saved.record.started.formatted(date: .abbreviated, time: .shortened)) · \(saved.record.turns.count) turns") { model.reading = saved }
                                    .help("Read it; Continue goes on with it")
                            }
                        }
                        .frame(maxWidth: 260)
                    }
                    if !model.earlierDocuments.isEmpty {
                        Menu("Documents (\(model.earlierDocuments.count))") {
                            ForEach(model.earlierDocuments, id: \.self) { file in
                                Button(file.deletingPathExtension().lastPathComponent) { NSWorkspace.shared.open(file) }
                            }
                        }
                        .frame(maxWidth: 200)
                        .help("Documents written from conversations; ask for one while talking (“write a document of what we said”)")
                    }
                }
            }
            if let problem = model.problem {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem).font(.callout).textSelection(.enabled)
                    Spacer()
                }
                .padding(8)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 440)
    }

    private func number(_ label: String, _ value: Binding<Int>, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            TextField("", value: value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
                .multilineTextAlignment(.trailing)
                .onSubmit { model.applySearch() }
                .onChange(of: value.wrappedValue) { model.applySearch() }
            Text(label)
        }
    }
}

/// Opens the microphone for one question and closes it to send it.
private struct SpeakButton: View {
    @ObservedObject var conversation: VideoConversation

    var body: some View {
        Button {
            conversation.speaking.toggle()
        } label: {
            Label(conversation.speaking ? "Send (Space)" : "Speak (Space)", systemImage: conversation.speaking ? "mic.fill" : "mic")
                .frame(minWidth: 130)
        }
        .keyboardShortcut(.space, modifiers: [])
        .tint(conversation.speaking ? .red : .accentColor)
        .buttonStyle(.borderedProminent)
        .disabled(conversation.state != .listening)
    }
}

private struct MuteToggle: View {
    @ObservedObject var conversation: VideoConversation

    var body: some View {
        Toggle(isOn: $conversation.muted) {
            Label("Mute", systemImage: conversation.muted ? "mic.slash.fill" : "mic.fill")
        }
        .toggleStyle(.button)
        .help("The model hears nothing while this is on")
    }
}

private struct VideoConversationTurns: View {
    @ObservedObject var conversation: VideoConversation
    let level: Float
    let removesEcho: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(status).font(.callout)
                if conversation.state == .listening, !conversation.muted {
                    ProgressView(value: Double(min(1, level * 1.6))).frame(width: 90)
                }
                Spacer()
            }
            if !removesEcho, conversation.state == .listening {
                Text("The loudspeaker's sound cannot be removed from the microphone here: use headphones.").font(.caption).foregroundStyle(.orange)
            }
            if let notice = conversation.notice {
                Text(notice).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
            VideoConversationTurnList(turns: conversation.turns, modelName: conversation.settings.provider.title)
        }
    }

    private var status: String {
        switch conversation.state {
        case .idle: return ""
        case .connecting: return "Connecting…"
        case .listening:
            if conversation.muted { return "Muted" }
            if conversation.onDemand { return conversation.speaking ? "Listening to you: press Send when done" : "Microphone closed: press Speak" }
            return "Listening"
        case .ended(let reason): return reason.map { "Ended: \($0)" } ?? "Ended. The conversation is saved in the video's folder."
        }
    }

    private var color: Color {
        switch conversation.state {
        case .listening: return conversation.muted ? .orange : .green
        case .connecting: return .yellow
        default: return .secondary
        }
    }

}

/// The turns of a conversation, in progress or saved.
private struct VideoConversationTurnList: View {
    let turns: [VideoConversationTurn]
    let modelName: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(turns.filter { !$0.text.isEmpty }) { turn in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(label(turn.role)).font(.caption).foregroundStyle(.secondary)
                            Text(turn.text)
                                .font(turn.role == .tool ? .caption : .body)
                                .foregroundStyle(turn.role == .tool ? .secondary : .primary)
                                .textSelection(.enabled)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(turn.role == .user ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(turn.role == .tool ? 0.04 : 0.08), in: RoundedRectangle(cornerRadius: 8))
                        .id(turn.id)
                    }
                }
            }
            .onChange(of: turns) {
                if let last = turns.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    private func label(_ role: VideoConversationTurn.Role) -> String {
        switch role {
        case .user: return "You"
        case .model: return modelName
        case .tool: return "Tool"
        }
    }
}

final class VideoConversationWindowController: NSObject, NSWindowDelegate {
    private static let frameAutosaveName = "untype.videoConversationWindow.v1"
    let model: VideoTalkModel
    private var window: NSWindow?

    @MainActor
    override init() {
        model = VideoTalkModel()
    }

    @MainActor
    func show(_ entry: VideoDigestEntry) {
        model.open(entry)
        present("Talk about a video")
    }

    @MainActor
    func showAgent(library: URL) {
        model.openAgent(library: library)
        present("Video agent")
    }

    @MainActor
    private func present(_ title: String) {
        let window = self.window ?? makeWindow()
        self.window = window
        window.title = title
        window.showOnActiveDesktop()
    }

    /// A closed window must not leave the microphone open to a paid service.
    func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { model.end() }
    }

    @MainActor
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: VideoConversationView(model: model))
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
        return window
    }
}
#endif
