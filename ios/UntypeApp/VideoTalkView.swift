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

    /// The conversation in progress is written (FR-101): no microphone, no sound.
    @Published private(set) var typed = false
    /// Time to finish what is on its way when a written conversation leaves the screen.
    private var away: UIBackgroundTaskIdentifier = .invalid

    private var library: URL?
    private var access = false
    private var watching: AnyCancellable?
    private var interruptions: NSObjectProtocol?

    var isTalking: Bool {
        guard let state = conversation?.state else { return false }
        return state == .connecting || state == .listening
    }

    /// Connected: a message can be sent.
    var isReady: Bool { conversation?.state == .listening }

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

    /// Starts the agent's conversation again, as the last one was started.
    private var restart: ((VideoConversationRecord.Saved?) -> Void)?

    /// The agent asked for another conversation (FR-113): this one ends and
    /// is kept, and a new one, or an earlier one continued, starts.
    func switchTo(_ saved: VideoConversationRecord.Saved?) {
        guard isTalking, let restart else { return }
        DictationEngine.log.notice("video talk: the agent \(saved == nil ? "starts a new conversation" : "goes on with an earlier conversation", privacy: .public)")
        Task {
            // The tool's answer goes to the model first; then the microphone
            // and the loudspeaker are let go before they are taken again.
            try? await Task.sleep(for: .milliseconds(300))
            end()
            try? await Task.sleep(for: .milliseconds(700))
            guard !isTalking else { return }
            restart(saved)
        }
    }

    /// The most earlier conversations given a title in one go.
    private static let titlesAtOnce = 15
    private var titling = false

    /// Gives a title to the earlier conversations that have none (those kept
    /// before FR-112, or ended while the model could not be reached), the
    /// newest first, with the model of Refine. Without that model they stay
    /// under their date.
    func titleEarlier(_ entry: VideoDigestEntry?, library: URL?, settings: AppSettings) {
        guard !titling, let config = try? settings.modelConfig(systemPrompt: "") else { return }
        let untitled = earlier.filter { ($0.record.title ?? "").isEmpty && VideoConversationTitler.canTitle($0.record.turns) }.prefix(Self.titlesAtOnce)
        guard !untitled.isEmpty else { return }
        titling = true
        Task {
            let titler = VideoConversationTitler(llm: config)
            var given = 0
            for saved in untitled {
                guard let title = try? await titler.title(for: saved.record.turns) else { continue }
                let access = library?.startAccessingSecurityScopedResource() ?? false
                if (try? VideoConversationRecord.setTitle(title, of: saved)) != nil { given += 1 }
                if access { library?.stopAccessingSecurityScopedResource() }
            }
            DictationEngine.log.notice("video talk: \(given) of \(untitled.count) earlier conversations got a title")
            titling = false
            if given > 0 { loadEarlier(entry, library: library) }
        }
    }

    /// Deletes a saved conversation (the agent's: also the copies kept with
    /// the videos it opened). The documents written from it stay.
    func delete(_ saved: VideoConversationRecord.Saved, entry: VideoDigestEntry?, library: URL?) {
        let access = library?.startAccessingSecurityScopedResource() ?? false
        defer { if access { library?.stopAccessingSecurityScopedResource() } }
        do {
            let removed = try VideoConversationRecord.delete(saved, copiesIn: entry == nil ? library : nil)
            DictationEngine.log.notice("video talk: a saved conversation was deleted, \(removed) files")
            problem = nil
        } catch {
            problem = "The conversation could not be deleted: \(error.localizedDescription)"
        }
        loadEarlier(entry, library: library)
    }

    /// Deletes a written document (FR-103): the agent's also loses its
    /// copies kept with the videos. The conversation stays.
    func deleteDocument(_ file: URL, entry: VideoDigestEntry?, library: URL?) {
        let access = library?.startAccessingSecurityScopedResource() ?? false
        defer { if access { library?.stopAccessingSecurityScopedResource() } }
        do {
            let removed = try VideoConversationRecord.deleteDocument(file, copiesIn: entry == nil ? library : nil)
            DictationEngine.log.notice("video talk: a document was deleted, \(removed) files")
            problem = nil
        } catch {
            problem = "The document could not be deleted: \(error.localizedDescription)"
        }
        document = nil
        loadEarlier(entry, library: library)
    }

    /// `entry` nil: the video agent (FR-91), which transcribes through `videos`.
    /// `continuing`: an earlier conversation to go on from (FR-95).
    /// `screen`: the phone's contacts and screen, for the agent (plan-088).
    func start(_ entry: VideoDigestEntry?, library: URL?, settings: AppSettings, videos: VideoDigestPhone, continuing: VideoConversationRecord.Saved? = nil, screen: PhoneScreen? = nil, typed: Bool = false) {
        guard !isTalking else { return }
        problem = nil
        // What the agent needs to start another conversation itself (FR-113).
        restart = entry == nil ? { [weak self] saved in
            self?.start(nil, library: library, settings: settings, videos: videos, continuing: saved, screen: screen, typed: typed)
        } : nil
        // During a call iOS gives the microphone to the call alone.
        guard typed || !PhoneCall.isActive else {
            problem = "A call is in progress: the microphone belongs to it."
            return
        }
        // The assistant's tab and a video's sheet can both be open (FR-114).
        guard typed || !Self.isActive else {
            problem = "Another conversation has the microphone: end it first."
            return
        }
        do {
            let talk = try settings.talkSettings()
            release()
            self.library = library
            access = library?.startAccessingSecurityScopedResource() ?? false
            let audio: LiveVoiceAudio
            if typed {
                audio = LiveVoiceNoAudio()
            } else {
                let phone = LiveVoicePhoneAudio()
                phone.onLevel = { [weak self] level in
                    Task { @MainActor in self?.level = level }
                }
                phone.onFilter = { line in DictationEngine.log.notice("\(line, privacy: .public)") }
                phone.onNote = { line in DictationEngine.log.notice("\(line, privacy: .public)") }
                audio = phone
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
                conversation = try VideoConversation(folder: VideoDigestFolder(url: entry.folder), settings: talk, audio: audio, documents: documents, continuing: continuing, typed: typed)
            } else {
                guard let library else {
                    throw AppError("Choose the videos folder first.")
                }
                conversation = VideoAgent.conversation(library: library, settings: talk, audio: audio, documents: documents, changed: {
                    Task { @MainActor in
                        videos.refresh()
                        NotificationCenter.default.post(name: .untypeFollowedChanged, object: nil)
                    }
                }, continuing: continuing, phone: screen.map { PhoneTools(host: PhoneScreenHost(screen: $0)) }, mail: settings.talkWorkMail ? WorkMail.tools() : nil, switcher: PhoneConversationSwitch(talk: self), typed: typed, transcribe: { url in
                    try await videos.transcribe(url, settings: settings)
                })
            }
            conversation.onDemand = settings.talkOnDemand
            // Its title, from what was said, when it ends (FR-112): with the model of Refine.
            if let config = try? settings.modelConfig(systemPrompt: "") {
                let titler = VideoConversationTitler(llm: config)
                conversation.titler = { turns in try await titler.title(for: turns) }
                conversation.onTitled = { [weak self] in self?.loadEarlier(entry, library: library) }
            }
            // Counts and times only (the core never logs what is said or searched).
            conversation.onEvent = { line in DictationEngine.log.notice("\(line, privacy: .public)") }
            self.conversation = conversation
            self.typed = typed
            // The buttons follow the conversation's state.
            watching = conversation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            // A written conversation takes no microphone: a call does not end it,
            // and dictation and meetings stay free.
            if !typed {
                Self.isActive = true
                UIApplication.shared.isIdleTimerDisabled = true
                interruptions = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] notification in
                    let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                    // A call or another app took the microphone.
                    Task { @MainActor in self?.end() }
                }
            }
            Task {
                // The permission questions come first: iOS asks them only of the app in front.
                if entry == nil {
                    await screen?.prepare()
                }
                await conversation.start()
            }
        } catch {
            release()
            problem = error.localizedDescription
        }
    }

    /// A written conversation has no sound to keep untype running in the
    /// background: iOS gives about half a minute, enough for a tool's result
    /// and the answer on their way. After that the connection is lost and
    /// the conversation goes on in a new one at the return (the core's doing).
    func left() {
        guard typed, isTalking, away == .invalid else { return }
        away = UIApplication.shared.beginBackgroundTask(withName: "written conversation") { [weak self] in
            // Called on the main thread; the task must be ended before it returns.
            MainActor.assumeIsolated { self?.returned() }
        }
    }

    /// untype is on the screen again.
    func back() {
        returned()
        if typed, isTalking {
            // The connection may have died without a word while untype was suspended.
            conversation?.checkConnection()
        }
    }

    private func returned() {
        guard away != .invalid else { return }
        UIApplication.shared.endBackgroundTask(away)
        away = .invalid
    }

    func end() {
        conversation?.end()
        returned()
        level = 0
        // A written conversation took neither (a meeting may be keeping the screen on).
        if !typed {
            Self.isActive = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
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

/// The agent's way to end the conversation going on and start another (FR-113).
struct PhoneConversationSwitch: ConversationSwitch {
    weak var talk: VideoTalkPhone?

    func switchTo(_ saved: VideoConversationRecord.Saved?) async {
        await talk?.switchTo(saved)
    }
}

/// A document written from a conversation, as a sheet's item.
struct WrittenDocument: Identifiable {
    let file: URL
    var id: String { file.path }
}

/// Reads a written document, with Share for it and its Word file.
struct WrittenDocumentView: View {
    let document: WrittenDocument
    let library: URL?
    /// Deletes it (FR-103).
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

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
                    ToolbarItem(placement: .bottomBar) {
                        Button(role: .destructive) { deleting = true } label: { Label("Delete", systemImage: "trash") }
                    }
                }
                .confirmationDialog("Delete this document?", isPresented: $deleting, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { delete() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Its Word file goes too. It cannot be brought back; the conversation it was written from stays.")
                }
        }
    }
}

extension Notification.Name {
    /// The agent changed the followed channels, topics or sites.
    static let untypeFollowedChanged = Notification.Name("untype.followed-changed")
}

struct VideoTalkView: View {
    /// nil: the video agent.
    let entry: VideoDigestEntry?
    let library: URL?
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var videos: VideoDigestPhone
    @State private var reading: VideoConversationRecord.Saved?
    @State private var deleting: VideoConversationRecord.Saved?
    @EnvironmentObject private var meetings: MeetingSession
    @EnvironmentObject private var engine: DictationEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var talk = VideoTalkPhone()
    @StateObject private var screen = PhoneScreen()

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

                Picker("How", selection: $settings.talkTyped) {
                    Label("Speak", systemImage: "waveform").tag(false)
                    Label("Write", systemImage: "keyboard").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(talk.isTalking)

                HStack(spacing: 12) {
                    if talk.isTalking {
                        Button(role: .destructive) { talk.end() } label: {
                            Label("End", systemImage: "stop.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        if !talk.typed, let conversation = talk.conversation {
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
                                Label("New", systemImage: settings.talkTyped ? "keyboard" : "waveform.and.mic")
                            }
                            .buttonStyle(.bordered)
                            .disabled(settings.talkProvider == nil)
                        } else {
                            // Talk goes on with the latest conversation, until New is asked for (FR-112).
                            Button {
                                begin(continuing: talk.earlier.first)
                            } label: {
                                Label(settings.talkTyped ? "Chat" : "Talk", systemImage: settings.talkTyped ? "keyboard" : "waveform.and.mic").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(settings.talkProvider == nil)
                            if !talk.earlier.isEmpty {
                                Button {
                                    begin(continuing: nil)
                                } label: {
                                    Label("New", systemImage: "plus")
                                }
                                .buttonStyle(.bordered)
                                .disabled(settings.talkProvider == nil)
                            }
                        }
                    }
                }

                if !talk.isTalking, reading == nil, let latest = talk.earlier.first {
                    Text("\(settings.talkTyped ? "Chat" : "Talk") goes on with: \(Self.name(latest)). New starts another conversation.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if !(talk.isTalking ? talk.typed : settings.talkTyped) {
                    Toggle("Open the microphone only when I tap Speak", isOn: $settings.talkOnDemand)
                        .font(.footnote)
                        .onChange(of: settings.talkOnDemand) { _, on in talk.conversation?.onDemand = on }
                    if talk.isTalking, settings.talkOnDemand, let conversation = talk.conversation {
                        SpeakButton(conversation: conversation)
                    }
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
                    if let title = reading.record.title, !title.isEmpty {
                        Text(title).font(.subheadline.weight(.semibold))
                    }
                    HStack {
                        Text("\(reading.record.lastActive.formatted(date: .abbreviated, time: .shortened)) · \(reading.record.provider.title)").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Delete", role: .destructive) { deleting = reading }.font(.footnote)
                        Button("Close") { self.reading = nil }.font(.footnote)
                    }
                    TurnList(turns: reading.record.turns, modelName: reading.record.provider.title)
                } else if let conversation = talk.conversation {
                    TalkTurns(conversation: conversation, level: talk.level)
                    if talk.isTalking {
                        MessageField(conversation: conversation)
                    }
                } else {
                    Text(entry == nil
                         ? "Ask for the new videos of the channels you follow and of your topics, have one transcribed and talk about it, or ask to follow or mute a channel. You can also ask it to find a contact and show the card, to call a contact, or to open your conversation with a contact in Messages, WhatsApp or Teams (it cannot read your messages), and what is in your calendar. Speak when it says “Listening”, or choose Write to type your messages and read the answers, with no microphone and no sound. A spoken conversation goes on when you leave untype for another app, until you tap End; a written one waits and goes on when you come back. The model's provider charges for it."
                         : "The model gets this video's whole transcript and a web search. Speak when it says “Listening”; you can talk over it to interrupt. Or choose Write to type your messages and read the answers, with no microphone and no sound. A spoken conversation goes on when you leave untype for another app, until you tap End; a written one waits and goes on when you come back. The model's provider charges for it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                if !talk.isTalking, reading == nil, !(talk.earlier.isEmpty && talk.earlierDocuments.isEmpty) {
                    HStack(spacing: 16) {
                        if !talk.earlier.isEmpty {
                            Menu("Earlier conversations (\(talk.earlier.count))") {
                                ForEach(talk.earlier) { saved in
                                    Button { reading = saved } label: {
                                        Text(Self.name(saved))
                                        if let title = saved.record.title, !title.isEmpty {
                                            Text("\(saved.record.lastActive.formatted(date: .abbreviated, time: .shortened)) · \(saved.record.turns.count) turns")
                                        }
                                    }
                                }
                            }
                            // As listed, the latest on top: a menu that opens upwards would turn the order over.
                            .menuOrder(.fixed)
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
        // No open microphone to a paid service once the sheet is left. In
        // another app the conversation goes on (plan-088), until End.
        .onDisappear { talk.end() }
        .onAppear {
            talk.loadEarlier(entry, library: library)
            talk.titleEarlier(entry, library: library, settings: settings)
        }
        .sheet(item: $talk.document) { document in
            WrittenDocumentView(document: document, library: library) {
                talk.deleteDocument(document.file, entry: entry, library: library)
            }
        }
        .confirmationDialog("Delete this conversation?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let deleting {
                    talk.delete(deleting, entry: entry, library: library)
                    reading = nil
                }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("It cannot be brought back. Documents written from it are kept.")
        }
        .sheet(item: $screen.eventCard) { card in
            EventCardView(event: card.event) { screen.eventCard = nil }
                .ignoresSafeArea()
        }
        .sheet(item: $screen.card) { card in
            ContactCardView(contact: card.contact) { screen.card = nil }
                .ignoresSafeArea()
        }
        // The agent brought the followed channels, topics and sites (FR-102).
        .sheet(isPresented: $screen.followedShown) {
            if let library {
                ChannelsView(model: VideoChannelsModel(library: library) {
                    let access = library.startAccessingSecurityScopedResource()
                    return { if access { library.stopAccessingSecurityScopedResource() } }
                })
            }
        }
        .onChange(of: talk.isTalking) { _, talking in
            if !talking {
                talk.loadEarlier(entry, library: library)
                screen.clear()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard talk.isTalking else { return }
            if phase == .background {
                DictationEngine.log.notice("video talk: untype left the screen, the \(talk.typed ? "written conversation waits for the return" : "conversation goes on", privacy: .public)")
                talk.left()
            } else if phase == .active {
                DictationEngine.log.notice("video talk: untype is on the screen")
                talk.back()
                // What the agent was asked to show while untype was away.
                screen.resume()
            }
        }
        .interactiveDismissDisabled(talk.isTalking)
    }

    /// A saved conversation in a list: its title, or its date while it has none.
    private static func name(_ saved: VideoConversationRecord.Saved) -> String {
        if let title = saved.record.title, !title.isEmpty {
            return title
        }
        return "\(saved.record.lastActive.formatted(date: .abbreviated, time: .shortened)) · \(saved.record.turns.count) turns"
    }

    /// Starts a conversation: a new one, or the one being read, continued.
    private func begin(continuing: VideoConversationRecord.Saved?) {
        if !settings.talkTyped, meetings.isActive || engine.isBusy {
            talk.problem = "Finish the dictation or the meeting first: they use the microphone."
        } else {
            reading = nil
            talk.start(entry, library: library, settings: settings, videos: videos, continuing: continuing, screen: screen, typed: settings.talkTyped)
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

/// A typed message to the model, in a written or a spoken conversation.
private struct MessageField: View {
    @ObservedObject var conversation: VideoConversation
    @State private var text = ""
    @FocusState private var focused: Bool

    private var ready: Bool {
        conversation.state == .listening && !conversation.busy
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            Button {
                conversation.send(text)
                text = ""
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title)
            }
            .disabled(!ready || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send")
        }
        .onAppear { focused = conversation.typed }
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
                if conversation.state == .listening, !conversation.muted, !conversation.typed {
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
            if conversation.typed { return conversation.busy ? "Answering…" : "Write your message" }
            if conversation.muted { return "Muted" }
            if conversation.onDemand { return conversation.speaking ? "Listening to you: tap Send when done" : "Microphone closed: tap Speak" }
            return "Listening"
        case .ended(let reason): return reason.map { "Ended: \($0)" } ?? "Ended. The conversation is saved with the video."
        }
    }

    private var color: Color {
        switch conversation.state {
        case .listening: return conversation.muted && !conversation.typed ? .orange : .green
        case .connecting: return .yellow
        default: return .secondary
        }
    }

}

/// The turns of a conversation, in progress or saved.
struct TurnList: View {
    let turns: [VideoConversationTurn]
    let modelName: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(turns.filter { !$0.text.isEmpty }) { turn in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(label(turn.role)).font(.caption).foregroundStyle(.secondary)
                            Text(Self.linked(turn.text))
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

    /// The text with its web addresses as links to tap (a video's address, FR-108).
    static func linked(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return attributed }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, ["http", "https"].contains(url.scheme ?? ""),
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].link = url
            attributed[lower..<upper].underlineStyle = .single
        }
        return attributed
    }

    private func label(_ role: VideoConversationTurn.Role) -> String {
        switch role {
        case .user: return "You"
        case .model: return modelName
        case .tool: return "Tool"
        }
    }
}
