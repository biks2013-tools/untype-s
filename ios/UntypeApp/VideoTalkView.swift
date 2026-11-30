import AVFoundation
import Combine
import SwiftUI
import UIKit
import UntypeCore

/// One spoken conversation about a video on the iPhone (FR-90).
@MainActor
final class VideoTalkPhone: ObservableObject {
    @Published private(set) var conversation: VideoConversation?
    @Published var problem: String?
    @Published private(set) var level: Float = 0

    /// A conversation is going on somewhere in the app (the microphone is taken).
    static private(set) var isActive = false

    private var library: URL?
    private var access = false
    private var watching: AnyCancellable?
    private var interruptions: NSObjectProtocol?

    var isTalking: Bool {
        guard let state = conversation?.state else { return false }
        return state == .connecting || state == .listening
    }

    /// The conversations kept for the video (or for the agent), newest first.
    @Published private(set) var earlier: [VideoConversationRecord.Saved] = []
    /// The documents written from them (FR-92), newest first.
    @Published private(set) var earlierDocuments: [URL] = []
    /// A document to read: just written, or chosen from the earlier ones.
    @Published var document: WrittenDocument?

    func loadEarlier(_ entry: VideoDigestEntry?, library: URL?) {
        let access = library?.startAccessingSecurityScopedResource() ?? false
        defer { if access { library?.stopAccessingSecurityScopedResource() } }
        let folder = entry.map { (try? VideoDigestFolder(url: $0.folder))?.conversations } ?? library.map(VideoAgent.conversations(in:))
        earlier = folder.map(VideoConversationRecord.all(in:)) ?? []
        earlierDocuments = folder.map(VideoConversationRecord.documents(in:)) ?? []
    }

    /// `entry` nil: the video agent (FR-91), which transcribes through `videos`.
    /// `continuing`: an earlier conversation to go on from (FR-95).
    func start(_ entry: VideoDigestEntry?, library: URL?, settings: AppSettings, videos: VideoDigestPhone, continuing: VideoConversationRecord.Saved? = nil) {
        guard !isTalking else { return }
        problem = nil
        // During a call iOS gives the microphone to the call alone.
        guard !PhoneCall.isActive else {
            problem = "A call is in progress: the microphone belongs to it."
            return
        }
        do {
            let talk = try settings.talkSettings()
            release()
            self.library = library
            access = library?.startAccessingSecurityScopedResource() ?? false
            let audio = LiveVoicePhoneAudio()
            audio.onLevel = { [weak self] level in
                Task { @MainActor in self?.level = level }
            }
            // Without the model of Refine the conversation goes on, without the document tool.
            var documents: VideoConversationDocuments?
            if let config = try? settings.modelConfig(systemPrompt: "") {
                let docx = videos.docx
                documents = VideoConversationDocuments(llm: { config }, docx: { docx }, written: { [weak self] file in
                    Task { @MainActor in self?.document = WrittenDocument(file: file) }
                })
            }
            let conversation: VideoConversation
            if let entry {
                conversation = try VideoConversation(folder: VideoDigestFolder(url: entry.folder), settings: talk, audio: audio, documents: documents, continuing: continuing)
            } else {
                guard let library else {
                    throw AppError("Choose the videos folder first.")
                }
                conversation = VideoAgent.conversation(library: library, settings: talk, audio: audio, documents: documents, changed: {
                    Task { @MainActor in videos.refresh() }
                }, continuing: continuing, transcribe: { url in
                    try await videos.transcribe(url, settings: settings)
                })
            }
            conversation.onDemand = settings.talkOnDemand
            // Counts and times only (the core never logs what is said or searched).
            conversation.onEvent = { line in DictationEngine.log.notice("\(line, privacy: .public)") }
            audio.onFilter = { line in DictationEngine.log.notice("\(line, privacy: .public)") }
            audio.onNote = { line in DictationEngine.log.notice("\(line, privacy: .public)") }
            self.conversation = conversation
            // The buttons follow the conversation's state.
            watching = conversation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            Self.isActive = true
            UIApplication.shared.isIdleTimerDisabled = true
            interruptions = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] notification in
                let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                // A call or another app took the microphone.
                Task { @MainActor in self?.end() }
            }
            Task { await conversation.start() }
        } catch {
            release()
            problem = error.localizedDescription
        }
    }

    func end() {
        conversation?.end()
        level = 0
        Self.isActive = false
        UIApplication.shared.isIdleTimerDisabled = false
        if let interruptions {
            NotificationCenter.default.removeObserver(interruptions)
            self.interruptions = nil
        }
        // The conversation is saved by now; the folder is no longer needed.
        release()
    }

    private func release() {
        if access {
            library?.stopAccessingSecurityScopedResource()
        }
        access = false
        library = nil
    }

    /// The search's numbers as typed, in force from the next search.
    func applySearch(_ settings: AppSettings) {
        guard let conversation, isTalking, let search = try? settings.searchSettings() else { return }
        conversation.searchSettings = search
    }
}

/// A document written from a conversation, as a sheet's item.
struct WrittenDocument: Identifiable {
    let file: URL
    var id: String { file.path }
}

/// Reads a written document, with Share for it and its Word file.
private struct WrittenDocumentView: View {
    let document: WrittenDocument
    let library: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebPage(file: document.file, root: library)
                .navigationTitle("Document")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        let docx = document.file.deletingPathExtension().appendingPathExtension("docx")
                        ShareLink(items: FileManager.default.fileExists(atPath: docx.path) ? [document.file, docx] : [document.file]) { Image(systemName: "square.and.arrow.up") }
                    }
                }
        }
    }
}

struct VideoTalkView: View {
    /// nil: the video agent.
    let entry: VideoDigestEntry?
    let library: URL?
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var videos: VideoDigestPhone
    @State private var reading: VideoConversationRecord.Saved?
    @EnvironmentObject private var meetings: MeetingSession
    @EnvironmentObject private var engine: DictationEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var talk = VideoTalkPhone()

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Voice model", selection: $settings.talkProviderRaw) {
                    if settings.talkProvider == nil {
                        Text("Choose…").tag("")
                    }
                    ForEach(LiveVoiceProvider.allCases, id: \.rawValue) { Text($0.shortTitle).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .disabled(talk.isTalking)

                HStack(spacing: 12) {
                    if talk.isTalking {
                        Button(role: .destructive) { talk.end() } label: {
                            Label("End", systemImage: "stop.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        if let conversation = talk.conversation {
                            MuteButton(conversation: conversation)
                        }
                    } else {
                        if let reading {
                            Button {
                                begin(continuing: reading)
                            } label: {
                                Label("Continue", systemImage: "arrow.uturn.forward").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(settings.talkProvider == nil)
                            Button {
                                begin(continuing: nil)
                            } label: {
                                Label("New", systemImage: "waveform.and.mic")
                            }
                            .buttonStyle(.bordered)
                            .disabled(settings.talkProvider == nil)
                        } else {
                            Button {
                                begin(continuing: nil)
                            } label: {
                                Label("Talk", systemImage: "waveform.and.mic").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(settings.talkProvider == nil)
                        }
                    }
                }

                Toggle("Open the microphone only when I tap Speak", isOn: $settings.talkOnDemand)
                    .font(.footnote)
                    .onChange(of: settings.talkOnDemand) { _, on in talk.conversation?.onDemand = on }
                if talk.isTalking, settings.talkOnDemand, let conversation = talk.conversation {
                    SpeakButton(conversation: conversation)
                }

                DisclosureGroup("Web search") {
                    number("Results of a search", $settings.searchResults)
                    number("Results with their content", $settings.searchContents)
                    number("Characters of a page, at most", $settings.searchCharacters)
                }
                .font(.footnote)

                if let problem = talk.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let reading {
                    HStack {
                        Text("\(reading.record.started.formatted(date: .abbreviated, time: .shortened)) · \(reading.record.provider.title)").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Close") { self.reading = nil }.font(.footnote)
                    }
                    TurnList(turns: reading.record.turns, modelName: reading.record.provider.title)
                } else if let conversation = talk.conversation {
                    TalkTurns(conversation: conversation, level: talk.level)
                } else {
                    Text(entry == nil
                         ? "Ask for the new videos of the channels you follow and of your topics, have one transcribed and talk about it, or ask to follow or mute a channel. Speak when it says “Listening”. The conversation ends when you leave untype. Each minute is charged by the model's provider."
                         : "The model gets this video's whole transcript and a web search. Speak when it says “Listening”; you can talk over it to interrupt. The conversation ends when you leave untype. Each minute is charged by the model's provider.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                if !talk.isTalking, reading == nil, !(talk.earlier.isEmpty && talk.earlierDocuments.isEmpty) {
                    HStack(spacing: 16) {
                        if !talk.earlier.isEmpty {
                            Menu("Earlier conversations (\(talk.earlier.count))") {
                                ForEach(talk.earlier) { saved in
                                    Button("\(saved.record.started.formatted(date: .abbreviated, time: .shortened)) · \(saved.record.turns.count) turns") { reading = saved }
                                }
                            }
                        }
                        if !talk.earlierDocuments.isEmpty {
                            Menu("Documents (\(talk.earlierDocuments.count))") {
                                ForEach(talk.earlierDocuments, id: \.self) { file in
                                    Button(file.deletingPathExtension().lastPathComponent) { talk.document = WrittenDocument(file: file) }
                                }
                            }
                        }
                    }
                    .font(.footnote)
                }
            }
            .padding()
            .navigationTitle(entry?.title ?? "Video agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        // No open microphone to a paid service once the sheet or the app is left.
        .onDisappear { talk.end() }
        .onAppear { talk.loadEarlier(entry, library: library) }
        .sheet(item: $talk.document) { document in
            WrittenDocumentView(document: document, library: library)
        }
        .onChange(of: talk.isTalking) { _, talking in
            if !talking { talk.loadEarlier(entry, library: library) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                talk.end()
            }
        }
        .interactiveDismissDisabled(talk.isTalking)
    }

    /// Starts a conversation: a new one, or the one being read, continued.
    private func begin(continuing: VideoConversationRecord.Saved?) {
        if meetings.isActive || engine.isBusy {
            talk.problem = "Finish the dictation or the meeting first: they use the microphone."
        } else {
            reading = nil
            talk.start(entry, library: library, settings: settings, videos: videos, continuing: continuing)
        }
    }

    private func number(_ label: String, _ text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField("", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 90)
                .onChange(of: text.wrappedValue) { talk.applySearch(settings) }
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
            Label(conversation.speaking ? "Send" : "Speak", systemImage: conversation.speaking ? "mic.fill" : "mic")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(conversation.speaking ? .red : .accentColor)
        .disabled(conversation.state != .listening)
    }
}

private struct MuteButton: View {
    @ObservedObject var conversation: VideoConversation

    var body: some View {
        Toggle(isOn: $conversation.muted) {
            Label("Mute", systemImage: conversation.muted ? "mic.slash.fill" : "mic.fill")
        }
        .toggleStyle(.button)
        .buttonStyle(.bordered)
    }
}

private struct TalkTurns: View {
    @ObservedObject var conversation: VideoConversation
    let level: Float

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(status).font(.footnote)
                if conversation.state == .listening, !conversation.muted {
                    ProgressView(value: Double(min(1, level * 1.6))).frame(width: 80)
                }
                Spacer()
            }
            if let notice = conversation.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            TurnList(turns: conversation.turns, modelName: conversation.settings.provider.title)
        }
    }

    private var status: String {
        switch conversation.state {
        case .idle: return ""
        case .connecting: return "Connecting…"
        case .listening:
            if conversation.muted { return "Muted" }
            if conversation.onDemand { return conversation.speaking ? "Listening to you: tap Send when done" : "Microphone closed: tap Speak" }
            return "Listening"
        case .ended(let reason): return reason.map { "Ended: \($0)" } ?? "Ended. The conversation is saved with the video."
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
private struct TurnList: View {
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
                        .background(turn.role == .user ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(turn.role == .tool ? 0.05 : 0.10), in: RoundedRectangle(cornerRadius: 8))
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
