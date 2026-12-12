import SwiftUI
import UntypeCore

/// The assistant (the video agent), as the app's first screen (FR-114): one
/// thread with a composer under it, as in a chat app. The thread is the
/// latest conversation; Talk and a typed message go on with it, New starts
/// another, and the earlier ones are a list behind the history button.
/// Voice lives in the thread: while talking, the bar at the bottom shows who
/// has the turn and the transcript goes on above it.
struct AssistantView: View {
    @ObservedObject var talk: VideoTalkPhone
    /// Opens the Videos tab, to choose the library the conversations are kept in.
    let openVideos: () -> Void
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var videos: VideoDigestPhone
    @EnvironmentObject private var meetings: MeetingSession
    @EnvironmentObject private var engine: DictationEngine
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var screen = PhoneScreen()

    /// A conversation chosen from the history; nil: the latest one.
    @State private var selected: VideoConversationRecord.Saved?
    /// New was asked for: nothing is shown and the next message starts a conversation.
    @State private var fresh = false
    @State private var history = false
    @State private var deleting: VideoConversationRecord.Saved?
    @State private var draft = ""
    /// A message typed before the conversation was connected.
    @State private var pending: String?
    /// Why the last conversation ended, when the service ended it.
    @State private var ended: String?
    @FocusState private var writing: Bool

    private var library: URL? {
        #if DEBUG
        if Self.demo != nil { return FileManager.default.temporaryDirectory }
        #endif
        return videos.library
    }

    #if DEBUG
    /// Debug builds only: `-assistant-demo welcome|thread` shows the screen
    /// with nothing or with a made-up thread, for a look in the simulator.
    static let demo: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: "-assistant-demo").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }()
    static let demoTurns: [VideoConversationTurn] = ([
        (.user, "What is new on my channels?"),
        (.tool, "new_videos {}\n3 videos"),
        (.model, "Three new videos since yesterday. An hour's talk on building agents from Example Labs, a short one on voice models from Anna Example, and a weekly news round-up. Shall I transcribe one?"),
        (.user, "The one on voice models. And what do I have tomorrow morning?"),
        (.tool, "calendar_events {\"start\":\"2026-12-13\",\"days\":1}\n2 events, 1 days from 2026-12-13"),
        (.model, "Tomorrow morning you have a planning call at ten and lunch with Nikos at one. The video is being transcribed; I will tell you when it is ready.")
    ] as [(VideoConversationTurn.Role, String)]).enumerated().map { VideoConversationTurn(id: $0.offset, role: $0.element.0, text: $0.element.1, at: Date()) }
    #endif

    /// The saved conversation on the screen while none is going on.
    private var shown: VideoConversationRecord.Saved? {
        fresh ? nil : (selected ?? talk.earlier.first)
    }

    private var turns: [VideoConversationTurn] {
        #if DEBUG
        if Self.demo == "thread" { return Self.demoTurns }
        #endif
        if talk.isTalking, let conversation = talk.conversation {
            return conversation.turns
        }
        return shown?.record.turns ?? []
    }

    private var title: String {
        if talk.isTalking, fresh || shown == nil {
            return "New conversation"
        }
        return shown.map { ($0.record.title ?? "").isEmpty ? "Assistant" : $0.record.title! } ?? "Assistant"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if library == nil {
                    AssistantSetup(openVideos: openVideos)
                } else if turns.filter({ !$0.text.isEmpty }).isEmpty, !talk.isTalking {
                    AssistantWelcome(suggestions: suggestions, talk: settings.talkProvider == nil ? nil : { begin(typed: false) }) { send($0) }
                } else {
                    AssistantThread(turns: turns, answering: talk.isTalking && (talk.conversation?.busy ?? false))
                }
                if library != nil {
                    bottom
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { history = true } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("Earlier conversations")
                        .disabled(library == nil || talk.isTalking)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    options
                    Button { startNew() } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New conversation")
                        .disabled(library == nil || (turns.isEmpty && !talk.isTalking))
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: library) { reload() }
        .onChange(of: talk.isTalking) { _, talking in
            if talking {
                ended = nil
            } else {
                if case .ended(let reason?) = talk.conversation?.state {
                    ended = reason
                }
                // What was just said is the latest conversation now.
                selected = nil
                fresh = false
                // A message that never left (the connection failed) goes back into the box.
                if let unsent = pending {
                    draft = unsent
                }
                pending = nil
                screen.clear()
                talk.loadEarlier(nil, library: library)
            }
        }
        .onChange(of: talk.isReady) { _, ready in
            if ready, let text = pending {
                pending = nil
                talk.conversation?.send(text)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard talk.isTalking else {
                if phase == .active { reload() }
                return
            }
            if phase == .background {
                DictationEngine.log.notice("video talk: untype left the screen, the \(talk.typed ? "written conversation waits for the return" : "conversation goes on", privacy: .public)")
                talk.left()
            } else if phase == .active {
                DictationEngine.log.notice("video talk: untype is on the screen")
                talk.back()
                screen.resume()
            }
        }
        .sheet(isPresented: $history) {
            AssistantHistory(talk: talk, current: shown, choose: { saved in
                selected = saved
                fresh = false
                ended = nil
                history = false
            }, delete: { deleting = $0 })
        }
        .sheet(item: $talk.document) { document in
            WrittenDocumentView(document: document, library: library) {
                talk.deleteDocument(document.file, entry: nil, library: library)
            }
        }
        .confirmationDialog("Delete this conversation?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let deleting {
                    if deleting.id == selected?.id { selected = nil }
                    talk.delete(deleting, entry: nil, library: library)
                }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("It cannot be brought back. Documents written from it are kept.")
        }
        .sheet(item: $screen.eventCard) { card in
            EventCardView(event: card.event) { screen.eventCard = nil }.ignoresSafeArea()
        }
        .sheet(item: $screen.card) { card in
            ContactCardView(contact: card.contact) { screen.card = nil }.ignoresSafeArea()
        }
        .sheet(isPresented: $screen.followedShown) {
            if let library {
                ChannelsView(model: VideoChannelsModel(library: library) {
                    let access = library.startAccessingSecurityScopedResource()
                    return { if access { library.stopAccessingSecurityScopedResource() } }
                })
            }
        }
    }

    // MARK: The bar at the bottom

    @ViewBuilder private var bottom: some View {
        VStack(spacing: 10) {
            if let problem = talk.problem ?? ended.map({ "The conversation ended: \($0)" }) {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if talk.isTalking, let conversation = talk.conversation {
                AssistantVoiceBar(conversation: conversation, level: talk.level) { talk.end() }
            }
            AssistantComposer(
                text: $draft,
                focused: $writing,
                canTalk: !talk.isTalking && settings.talkProvider != nil,
                canSend: settings.talkProvider != nil && (!talk.isTalking || talk.isReady),
                talk: { begin(typed: false) },
                send: {
                    let text = draft
                    draft = ""
                    send(text)
                }
            )
            if settings.talkProvider == nil {
                Text("Choose a voice model in ⋯ first; its key is set in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private var options: some View {
        Menu {
            Picker("Voice model", selection: $settings.talkProviderRaw) {
                ForEach(LiveVoiceProvider.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            .disabled(talk.isTalking)
            Toggle("Microphone only when I tap Speak", isOn: $settings.talkOnDemand)
            if !talk.earlierDocuments.isEmpty {
                Menu("Documents (\(talk.earlierDocuments.count))") {
                    ForEach(talk.earlierDocuments, id: \.self) { file in
                        Button(file.deletingPathExtension().lastPathComponent) { talk.document = WrittenDocument(file: file) }
                    }
                }
                .menuOrder(.fixed)
            }
            if let shown, !talk.isTalking {
                Divider()
                Button("Delete this conversation", systemImage: "trash", role: .destructive) { deleting = shown }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Options")
        .onChange(of: settings.talkOnDemand) { _, on in talk.conversation?.onDemand = on }
    }

    // MARK: Actions

    private var suggestions: [String] {
        let greek = Locale.preferredLanguages.first?.hasPrefix("el") == true
        var all = greek
            ? ["Τι καινούργιο έχουν τα κανάλια μου;", "Τι έχω σήμερα στο ημερολόγιο;", "Τι λέγαμε την τελευταία φορά;"]
            : ["What is new on my channels?", "What do I have today?", "What did we talk about last time?"]
        if settings.talkWorkMail, WorkMail.isBuilt {
            all.insert(greek ? "Έχω καινούργια mail;" : "Do I have new mail?", at: 2)
        }
        return all
    }

    private func reload() {
        guard !talk.isTalking else { return }
        talk.loadEarlier(nil, library: library)
        talk.titleEarlier(nil, library: library, settings: settings)
    }

    private func startNew() {
        if talk.isTalking {
            // The conversation going on ends and is kept; the next one is new.
            talk.end()
        }
        selected = nil
        fresh = true
        ended = nil
        draft = ""
    }

    /// Starts a conversation that goes on with the one on the screen (a new one after New).
    private func begin(typed: Bool) {
        if !typed, meetings.isActive || engine.isBusy {
            talk.problem = "Finish the dictation or the meeting first: they use the microphone."
            return
        }
        writing = false
        talk.start(nil, library: library, settings: settings, videos: videos, continuing: shown, screen: screen, typed: typed)
    }

    /// A typed message: into the conversation going on, or it starts a written one.
    private func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if talk.isTalking {
            talk.conversation?.send(text)
        } else {
            pending = text
            begin(typed: true)
            if talk.problem != nil {
                // It did not start: the message goes back into the box.
                pending = nil
                draft = text
            }
        }
    }
}

// MARK: - Pieces

/// No library yet: the conversations have nowhere to be kept.
private struct AssistantSetup: View {
    let openVideos: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            AssistantOrb(mode: .idle, level: 0, size: 96)
            Text("Choose the videos folder first").font(.title3.weight(.semibold))
            Text("The assistant keeps its conversations, and the videos it transcribes, in the folder you choose in Videos.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Videos", action: openVideos).buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding(.horizontal, 32)
    }
}

/// Nothing said yet: what the assistant is for, and a few things to ask.
private struct AssistantWelcome: View {
    let suggestions: [String]
    /// Starts a spoken conversation; nil while no voice model is chosen.
    let talk: (() -> Void)?
    let ask: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // The sphere is the biggest thing on the screen: tapping it starts talking.
                Button { talk?() } label: {
                    AssistantOrb(mode: talk == nil ? .muted : .idle, level: 0, size: 150)
                        .padding(12)
                        .contentShape(Circle())
                }
                .buttonStyle(AssistantOrbPress())
                .disabled(talk == nil)
                .accessibilityLabel("Talk")
                .accessibilityHint("Starts a spoken conversation")
                .padding(.top, 24)
                Text("What can I do for you?")
                    .font(.title2.weight(.semibold))
                Text("Tap the sphere and speak, or write. I follow your channels and sites, transcribe a video and talk about it, find a contact, and read your calendar.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button { ask(suggestion) } label: {
                            HStack {
                                Text(suggestion).font(.subheadline).multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 6)
                Text("The provider of the voice model charges for a conversation.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 24)
        }
    }
}

/// The sphere gives a little under the finger.
private struct AssistantOrbPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The thread: what the user said on the right, the answers as plain text,
/// what a tool did as a small line that opens.
private struct AssistantThread: View {
    let turns: [VideoConversationTurn]
    let answering: Bool
    @State private var opened: Set<Int> = []

    var body: some View {
        let said = turns.filter { !$0.text.isEmpty }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(said) { turn in
                        row(turn).id(turn.id)
                    }
                    if answering {
                        AssistantDots().id(-1)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: turns) { scroll(proxy, said.last?.id) }
            .onChange(of: answering) { scroll(proxy, answering ? -1 : said.last?.id) }
            .onAppear { proxy.scrollTo(said.last?.id, anchor: .bottom) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, _ id: Int?) {
        guard let id else { return }
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) }
    }

    @ViewBuilder private func row(_ turn: VideoConversationTurn) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(turn.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 18))
            }
        case .model:
            Text(TurnList.linked(turn.text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            let lines = turn.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let name = lines.first.map { String($0.split(separator: " ").first ?? "") } ?? ""
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if !opened.insert(turn.id).inserted { opened.remove(turn.id) }
                } label: {
                    Label(name.replacingOccurrences(of: "_", with: " "), systemImage: "wrench.and.screwdriver")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                if opened.contains(turn.id) {
                    Text(TurnList.linked(turn.text))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.leading, 10)
                }
            }
        }
    }
}

/// The answer is on its way.
private struct AssistantDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 3
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle().fill(Color.secondary.opacity(index == step ? 0.9 : 0.35)).frame(width: 7, height: 7)
                }
            }
            .padding(.vertical, 6)
        }
        .accessibilityLabel("Answering")
    }
}

/// While talking: who has the turn, and the microphone's buttons.
private struct AssistantVoiceBar: View {
    @ObservedObject var conversation: VideoConversation
    let level: Float
    let end: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                AssistantOrb(mode: mode, level: Double(min(1, level * 1.6)), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status).font(.subheadline.weight(.semibold))
                    if let notice = conversation.notice {
                        Text(notice).font(.caption).foregroundStyle(.orange).lineLimit(2)
                    }
                }
                Spacer()
                if !conversation.typed {
                    Button { conversation.muted.toggle() } label: {
                        Image(systemName: conversation.muted ? "mic.slash.fill" : "mic.fill")
                            .frame(width: 40, height: 40)
                            .background(Color(.tertiarySystemFill), in: Circle())
                            .foregroundStyle(conversation.muted ? .orange : .primary)
                    }
                    .accessibilityLabel(conversation.muted ? "Unmute" : "Mute")
                }
                Button(action: end) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.bold))
                        .frame(width: 40, height: 40)
                        .background(.red, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("End the conversation")
            }
            if !conversation.typed, conversation.onDemand {
                Button { conversation.speaking.toggle() } label: {
                    Label(conversation.speaking ? "Send" : "Speak", systemImage: conversation.speaking ? "arrow.up" : "mic")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .tint(conversation.speaking ? .red : .accentColor)
                .disabled(conversation.state != .listening)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var mode: AssistantOrb.Mode {
        switch conversation.state {
        case .connecting: return .connecting
        case .listening:
            if conversation.busy { return .answering }
            if conversation.typed { return .idle }
            if conversation.muted || (conversation.onDemand && !conversation.speaking) { return .muted }
            return .listening
        default: return .idle
        }
    }

    private var status: String {
        switch conversation.state {
        case .idle: return ""
        case .connecting: return "Connecting…"
        case .listening:
            if conversation.busy { return "Answering…" }
            if conversation.typed { return "Written conversation" }
            if conversation.muted { return "Muted" }
            if conversation.onDemand { return conversation.speaking ? "Listening: tap Send when done" : "Microphone closed" }
            return "Listening"
        case .ended(let reason): return reason.map { "Ended: \($0)" } ?? "Ended"
        }
    }
}

/// The message box with one button: the microphone while it is empty, Send once something is typed.
private struct AssistantComposer: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let canTalk: Bool
    let canSend: Bool
    let talk: () -> Void
    let send: () -> Void

    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .focused(focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
            if empty, canTalk {
                Button(action: talk) {
                    Image(systemName: "waveform")
                        .font(.title3.weight(.semibold))
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Talk")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.title3.weight(.semibold))
                        .frame(width: 42, height: 42)
                        .background(empty || !canSend ? Color(.tertiarySystemFill) : Color.accentColor, in: Circle())
                        .foregroundStyle(empty || !canSend ? Color.secondary : Color.white)
                }
                .disabled(empty || !canSend)
                .accessibilityLabel("Send")
            }
        }
    }
}

/// The assistant's presence: a soft sphere that breathes while idle, follows
/// the user's voice while listening and turns faster while answering.
struct AssistantOrb: View {
    enum Mode { case idle, connecting, listening, answering, muted }

    let mode: Mode
    /// How loud the microphone is, 0…1 (listening).
    let level: Double
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { context in
            let time = still ? 0 : context.date.timeIntervalSinceReferenceDate
            let turn = time * speed
            let breath = 0.5 + 0.5 * sin(time * (mode == .connecting ? 4 : 1.4))
            let scale = mode == .listening ? 0.88 + 0.12 * level + 0.02 * breath : 0.94 + 0.06 * breath
            ZStack {
                Circle()
                    .fill(AngularGradient(colors: colors + [colors[0]], center: .center, angle: .degrees(turn * 57.3)))
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.55), .white.opacity(0)], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.55))
                Circle()
                    .strokeBorder(.white.opacity(0.25), lineWidth: max(1, size * 0.015))
            }
            .frame(width: size, height: size)
            .blur(radius: size * 0.02)
            .scaleEffect(scale)
            .opacity(mode == .connecting ? 0.6 + 0.4 * breath : 1)
            .shadow(color: colors[1].opacity(mode == .muted ? 0 : 0.35), radius: size * 0.18)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var speed: Double {
        switch mode {
        case .answering: return 2.2
        case .listening: return 0.9
        case .connecting: return 1.4
        case .idle: return 0.35
        case .muted: return 0
        }
    }

    private var colors: [Color] {
        switch mode {
        case .muted: return [Color(.systemGray3), Color(.systemGray), Color(.systemGray4)]
        case .answering: return [.teal, .blue, .indigo]
        default: return [.cyan, .blue, .teal]
        }
    }
}

/// The earlier conversations, the latest on top, and the documents written from them.
private struct AssistantHistory: View {
    @ObservedObject var talk: VideoTalkPhone
    let current: VideoConversationRecord.Saved?
    let choose: (VideoConversationRecord.Saved) -> Void
    let delete: (VideoConversationRecord.Saved) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var found: [VideoConversationRecord.Saved] {
        let words = search.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().split(separator: " ")
        guard !words.isEmpty else { return talk.earlier }
        return talk.earlier.filter { saved in
            let text = ([saved.record.title ?? ""] + saved.record.turns.filter { $0.role != .tool }.map(\.text)).joined(separator: "\n")
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if talk.earlier.isEmpty {
                    Text("No conversations yet.").foregroundStyle(.secondary)
                }
                ForEach(found) { saved in
                    Button { choose(saved) } label: {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(name(saved)).font(.body).foregroundStyle(.primary).lineLimit(2)
                                Text("\(saved.record.lastActive.formatted(.relative(presentation: .named))) · \(saved.record.turns.filter { $0.role != .tool }.count) turns")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if saved.id == current?.id {
                                Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            dismiss()
                            delete(saved)
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search what was said")
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func name(_ saved: VideoConversationRecord.Saved) -> String {
        if let title = saved.record.title, !title.isEmpty {
            return title
        }
        let first = saved.record.turns.first { $0.role == .user && !$0.text.isEmpty }?.text
        return first.map { String($0.prefix(80)) } ?? saved.record.lastActive.formatted(date: .abbreviated, time: .shortened)
    }
}
