import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UntypeCore
import WebKit

/// Video digests on the iPhone (plan-080). The library is the folder the
/// user picks once (iCloud Drive/untype/Videos, shared with the Mac). A
/// digest is made here from the video's captions (no screenshots: YouTube
/// refuses video downloads on the phone), or asked of the Mac through the
/// library's `Requests` folder.
@MainActor
final class VideoDigestPhone: ObservableObject {
    enum Place: String, CaseIterable, Identifiable {
        case phone, mac
        var id: String { rawValue }
        var title: String { self == .phone ? "This iPhone" : "My Mac" }
    }

    /// Kept in the App Group, so the share extension reaches the same folder.
    @AppStorage("videos.place", store: SharedVideoQueue.defaults) var placeRaw = Place.phone.rawValue

    private var bookmark: Data {
        get {
            if let shared = SharedVideoQueue.defaults?.data(forKey: SharedVideoQueue.bookmarkKey) {
                return shared
            }
            // Chosen before the share extension (build 4): move it to the group.
            if let old = UserDefaults.standard.data(forKey: SharedVideoQueue.bookmarkKey) {
                SharedVideoQueue.defaults?.set(old, forKey: SharedVideoQueue.bookmarkKey)
                return old
            }
            return Data()
        }
        set {
            SharedVideoQueue.defaults?.set(newValue, forKey: SharedVideoQueue.bookmarkKey)
            objectWillChange.send()
        }
    }
    @Published var address = ""
    /// "" = the language spoken in the video.
    @Published var language = ""
    @Published var docx = false
    /// What a request makes (FR-88).
    @Published var output: VideoDigestOutput = .digest
    @Published private(set) var running: String?
    @Published private(set) var progress = ""
    @Published var problem: String?
    @Published private(set) var entries: [VideoDigestEntry] = []
    /// The videos whose transcript is here to talk about (FR-90).
    @Published private(set) var talkable: Set<String> = []
    @Published private(set) var requests: [VideoDigestInboxRequest] = []
    /// A text shared to untype to find channels in (FR-93): shown in Channels.
    @Published var sharedChannelsText: String?

    /// Takes the text the share extension left, when there is one.
    func takeSharedChannelsText() -> Bool {
        guard let text = SharedVideoQueue.defaults?.string(forKey: SharedVideoQueue.channelsTextKey), !text.isEmpty else { return false }
        SharedVideoQueue.defaults?.removeObject(forKey: SharedVideoQueue.channelsTextKey)
        sharedChannelsText = text
        return true
    }

    var place: Place { Place(rawValue: placeRaw) ?? .phone }

    var libraryName: String? { library?.lastPathComponent }

    /// The chosen folder, with access for this app (a security-scoped bookmark).
    var library: URL? {
        guard !bookmark.isEmpty else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData() {
            bookmark = fresh
        }
        return url
    }

    func choose(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            bookmark = try url.bookmarkData()
            problem = nil
            refresh()
        } catch {
            problem = "The folder could not be kept: \(error.localizedDescription)"
        }
    }

    private func withLibrary<T>(_ work: (URL) throws -> T) rethrows -> T? {
        guard let library else { return nil }
        let access = library.startAccessingSecurityScopedResource()
        defer { if access { library.stopAccessingSecurityScopedResource() } }
        return try work(library)
    }

    func refresh() {
        withLibrary { library in
            entries = VideoDigestEntry.all(in: library)
            // A finished video has a transcript; one made on the Mac may not be
            // downloaded here yet (asking to talk about it starts the download).
            talkable = Set(entries.filter { $0.stage == .done || $0.canTalk }.map(\.id))
            let inbox = VideoDigestInbox.folder(library)
            var found: [VideoDigestInboxRequest] = []
            for sub in ["", "claimed", "done", "failed"] {
                let folder = sub.isEmpty ? inbox : inbox.appendingPathComponent(sub)
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".json") && !name.hasPrefix(".") {
                    guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                          var request = try? VideoDigestInbox.decoder.decode(VideoDigestInboxRequest.self, from: data),
                          request.from == "iphone" else { continue }
                    if sub == "claimed" { request.error = nil; request.folder = "…" }
                    found.append(request)
                }
            }
            requests = found.sorted { $0.requestedAt > $1.requestedAt }.prefix(10).map { $0 }
        }
    }

    var canStart: Bool { YouTubeVideo.videoID(from: address) != nil && running == nil && library != nil }

    func start(settings: AppSettings) {
        guard let id = YouTubeVideo.videoID(from: address) else {
            problem = "This is not a YouTube address."
            return
        }
        problem = nil
        let request = VideoDigestRequest(url: YouTubeVideo.watchURL(id), language: language.isEmpty ? nil : language, docx: docx, output: output)
        address = ""
        switch place {
        case .mac:
            do {
                try withLibrary { library in
                    try VideoDigestInbox.send(VideoDigestInboxRequest(url: request.url, language: request.language, docx: request.docx, output: request.output, from: "iphone"), library: library)
                }
                refresh()
            } catch {
                problem = "The request could not be written to iCloud: \(error.localizedDescription)"
            }
        case .phone:
            Task { await runHere(request, settings: settings) }
        }
    }

    /// Requests the share extension queued: sent to the Mac, or the first
    /// one for here started (the rest wait for it).
    func processPending(settings: AppSettings) -> Bool {
        var startedHere = false
        for pending in SharedVideoQueue.all() {
            switch pending.place {
            case .mac:
                do {
                    try SharedVideoQueue.sendToMac(url: pending.url, language: pending.language, docx: pending.docx, output: pending.output ?? .digest)
                    SharedVideoQueue.remove(pending)
                } catch {
                    problem = "A shared video could not be sent to the Mac: \(error.localizedDescription)"
                }
            case .phone:
                guard running == nil, !startedHere else { continue }
                SharedVideoQueue.remove(pending)
                startedHere = true
                let request = VideoDigestRequest(url: pending.url, language: pending.language, docx: pending.docx, output: pending.output ?? .digest)
                Task { await runHere(request, settings: settings) }
            }
        }
        refresh()
        return startedHere || !SharedVideoQueue.all().isEmpty
    }

    func resume(_ entry: VideoDigestEntry, settings: AppSettings) {
        Task { await runHere(nil, resume: entry.folder, settings: settings) }
    }

    /// Removes a video from the library (deleted from iCloud Drive).
    func delete(_ entry: VideoDigestEntry) {
        do {
            try withLibrary { _ in try entry.delete() }
        } catch {
            problem = error.localizedDescription
        }
        refresh()
    }

    /// The folder's size, with access to the library.
    func size(_ entry: VideoDigestEntry) -> Int64 {
        withLibrary { _ in entry.size } ?? 0
    }

    /// The page of a video that has only its transcript, made anew (FR-91).
    func transcriptPage(_ entry: VideoDigestEntry) -> TranscriptPage? {
        do {
            return try withLibrary { _ in
                TranscriptPage(file: try VideoTranscriptPage.write(for: entry.folder, linkDocuments: false), title: entry.title)
            }
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    /// Makes the full transcript of a digested video, or the digest of a
    /// transcribed one, here (the transcript is already in the folder).
    func add(_ output: VideoDigestOutput, to entry: VideoDigestEntry, settings: AppSettings) {
        Task { await runHere(nil, resume: entry.folder, adding: output, settings: settings) }
    }

    /// Only a video's transcript, from its captions, for the agent (FR-91):
    /// through this model, so the list shows it and nothing else starts meanwhile.
    func transcribe(_ url: String, settings: AppSettings) async throws -> URL {
        guard let library else {
            throw AppError("Choose the videos folder first.")
        }
        guard running == nil else {
            throw AppError("untype is making another video now. Try again when it is done.")
        }
        let llm: LLMConfig
        do {
            llm = try settings.modelConfig(systemPrompt: "")
        } catch {
            throw AppError("Videos use the model of Refine and Translate: \(error.localizedDescription)")
        }
        running = url
        progress = "Reading the captions"
        let access = library.startAccessingSecurityScopedResource()
        defer {
            if access { library.stopAccessingSecurityScopedResource() }
            running = nil
            progress = ""
            refresh()
        }
        let pipeline = VideoDigestPipeline(
            media: CaptionsOnlyMediaSource(),
            analyzer: VideoDigestAnalyzer(llm: llm),
            transcriber: nil,
            device: "iphone",
            onEvent: { line in DictationEngine.log.info("\(line, privacy: .public)") }
        )
        return try await pipeline.transcribe(VideoDigestRequest(url: url, language: language.isEmpty ? nil : language, docx: docx, output: output), library: library, progress: { _ in }).url
    }

    /// Here, from the captions; the app is kept awake and in front meanwhile.
    private func runHere(_ request: VideoDigestRequest?, resume: URL? = nil, adding: VideoDigestOutput? = nil, settings: AppSettings) async {
        guard let library else {
            problem = "Choose the videos folder first."
            return
        }
        let llm: LLMConfig
        do {
            llm = try settings.modelConfig(systemPrompt: "")
        } catch {
            problem = "The digest uses the model of Refine and Translate: \(error.localizedDescription)"
            return
        }
        running = request?.url ?? resume?.lastPathComponent ?? ""
        progress = "Starting"
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask(withName: "video digest")
        let access = library.startAccessingSecurityScopedResource()
        defer {
            if access { library.stopAccessingSecurityScopedResource() }
            UIApplication.shared.endBackgroundTask(background)
            UIApplication.shared.isIdleTimerDisabled = false
            running = nil
            progress = ""
            refresh()
            if SharedVideoQueue.all().contains(where: { $0.place == .phone }) {
                _ = processPending(settings: settings)
            }
        }
        let pipeline = VideoDigestPipeline(
            media: CaptionsOnlyMediaSource(),
            analyzer: VideoDigestAnalyzer(llm: llm),
            transcriber: nil,
            device: "iphone",
            onEvent: { line in DictationEngine.log.info("\(line, privacy: .public)") }
        )
        let report: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor in self?.progress = line }
        }
        do {
            if let resume, let adding {
                _ = try await pipeline.add(adding, to: VideoDigestFolder(url: resume), docx: docx, progress: report)
            } else if let resume {
                _ = try await pipeline.resume(VideoDigestFolder(url: resume), progress: report)
            } else if let request {
                _ = try await pipeline.run(request, library: library, progress: report)
            }
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct VideosView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var model: VideoDigestPhone
    @State private var picking = false
    @State private var showing: VideoDigestEntry?
    @State private var deleting: VideoDigestEntry?
    @State private var talking: VideoDigestEntry?
    @State private var transcriptPage: TranscriptPage?
    @State private var agent = false
    @State private var channels = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("YouTube address", text: $model.address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button {
                        model.address = UIPasteboard.general.string ?? ""
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    Picker("Language", selection: $model.language) {
                        Text("As spoken in the video").tag("")
                        ForEach(VideoDigestModelLanguages.all, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Make", selection: $model.output) {
                        ForEach(VideoDigestOutput.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle("Also a Word document", isOn: $model.docx)
                    Picker("Make it on", selection: $model.placeRaw) {
                        ForEach(VideoDigestPhone.Place.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    Button {
                        model.start(settings: settings)
                    } label: {
                        Label(model.place == .phone ? (model.output == .transcript ? "Transcribe" : "Digest") : "Send to my Mac", systemImage: model.place == .phone ? "sparkles" : "desktopcomputer")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStart)
                } footer: {
                    Text((model.output == .digest ? "" : "The full transcript has every word said, punctuated and in sections with notes. ") + (model.place == .phone
                         ? "Made here from the video's captions, without screenshots; keep untype open until it is done. A video without captions needs the Mac."
                         : "untype on your Mac makes it, with screenshots, while it runs; it appears below."))
                }

                if let running = model.running {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            VStack(alignment: .leading) {
                                Text(running).font(.footnote).lineLimit(1).truncationMode(.middle)
                                Text(model.progress).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } footer: {
                        Text("Keep untype open: iOS stops it in the background.")
                    }
                }
                if let problem = model.problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                if !model.requests.isEmpty {
                    Section("Sent to the Mac") {
                        ForEach(model.requests, id: \.id) { request in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(request.url).font(.footnote).lineLimit(1).truncationMode(.middle)
                                Text(requestStatus(request)).font(.caption).foregroundStyle(request.error == nil ? Color.secondary : Color.orange)
                            }
                        }
                    }
                }

                Section {
                    if model.library == nil {
                        Button("Choose the videos folder…") { picking = true }
                    }
                    ForEach(model.entries) { entry in
                        Button {
                            if entry.page != nil {
                                showing = entry
                            } else if entry.transcriptOnly {
                                transcriptPage = model.transcriptPage(entry)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).foregroundStyle(.primary).lineLimit(2)
                                Text(entryStatus(entry)).font(.caption).foregroundStyle(entry.error == nil ? Color.secondary : Color.orange).lineLimit(2)
                            }
                        }
                        .swipeActions(edge: .leading) {
                            if model.talkable.contains(entry.id) {
                                Button { talking = entry } label: { Label("Talk", systemImage: "waveform.and.mic") }.tint(.green)
                            }
                        }
                        .swipeActions {
                            if !(model.running != nil && entry.stage != .done) {
                                Button("Delete", role: .destructive) { deleting = entry }
                            }
                            if entry.transcriptOnly, model.running == nil {
                                Button("+ Transcript") { model.add(.transcript, to: entry, settings: settings) }.tint(.indigo)
                                Button("+ Digest") { model.add(.digest, to: entry, settings: settings) }.tint(.blue)
                            } else if entry.stage != .done, model.running == nil {
                                Button("Resume") { model.resume(entry, settings: settings) }.tint(.blue)
                            } else if entry.stage == .done, model.running == nil {
                                if entry.transcriptHTML == nil {
                                    Button("+ Transcript") { model.add(.transcript, to: entry, settings: settings) }.tint(.indigo)
                                } else if entry.html == nil {
                                    Button("+ Digest") { model.add(.digest, to: entry, settings: settings) }.tint(.indigo)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Videos")
                } footer: {
                    if let name = model.libraryName {
                        Text("In the folder \(name) (iCloud Drive, shared with the Mac). ") + Text("Change").foregroundColor(.accentColor)
                    }
                }
            }
            .navigationTitle("Videos")
            .refreshable { model.refresh() }
            .onAppear { model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { picking = true } label: { Image(systemName: "folder") }
                        .accessibilityLabel("Choose the videos folder")
                }
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button { agent = true } label: { Label("Agent", systemImage: "waveform.and.mic") }
                        .disabled(model.library == nil)
                    Button { channels = true } label: { Label("Channels", systemImage: "list.star") }
                        .disabled(model.library == nil)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.choose(url)
                }
            }
            .confirmationDialog(
                "Delete “\(deleting?.title ?? "")”?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible,
                presenting: deleting
            ) { entry in
                Button("Delete", role: .destructive) { model.delete(entry) }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text("Its folder is deleted from iCloud Drive on all your devices, with everything in it (\(ByteCountFormatter.string(fromByteCount: model.size(entry), countStyle: .file))). iCloud Drive keeps it in Recently Deleted for 30 days.")
            }
            .sheet(item: $showing) { entry in
                DigestReader(entry: entry, library: model.library)
            }
            .sheet(item: $transcriptPage) { page in
                NavigationStack {
                    WebPage(file: page.file, root: model.library)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(page.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Done") { transcriptPage = nil } }
                        }
                }
            }
            .sheet(item: $talking) { entry in
                VideoTalkView(entry: entry, library: model.library)
            }
            .sheet(isPresented: $agent) {
                VideoTalkView(entry: nil, library: model.library)
            }
            .sheet(isPresented: $channels) {
                if let library = model.library {
                    ChannelsView(model: VideoChannelsModel(library: library) {
                        let access = library.startAccessingSecurityScopedResource()
                        return { if access { library.stopAccessingSecurityScopedResource() } }
                    }, shared: model.sharedChannelsText)
                }
            }
            // A text shared to untype for its channels opens Channels on it.
            .onChange(of: model.sharedChannelsText, initial: true) { _, text in
                if text != nil, model.library != nil {
                    channels = true
                }
            }
            .onChange(of: channels) { _, shown in
                if !shown { model.sharedChannelsText = nil }
            }
        }
    }

    private func requestStatus(_ request: VideoDigestInboxRequest) -> String {
        if let error = request.error { return "Failed: \(error)" }
        if request.folder == "…" { return "The Mac is making it" }
        if request.folder != nil { return "Done: below" }
        return "Waiting for the Mac (untype must be running there)"
    }

    private func entryStatus(_ entry: VideoDigestEntry) -> String {
        let date = entry.updated.formatted(date: .abbreviated, time: .shortened)
        if let error = entry.error { return "Stopped: \(error) · swipe to resume" }
        if entry.transcriptOnly { return "Transcript, for talking about it · \(date)" }
        let made = [entry.html.map { _ in "Digest" }, entry.transcriptHTML.map { _ in "Full transcript" }].compactMap { $0 }.joined(separator: " + ")
        return entry.stage == .done ? (made.isEmpty ? date : "\(made) · \(date)") : "\(entry.stage.rawValue) · \(date)"
    }
}

/// A transcript page to show (a video that has only its transcript).
struct TranscriptPage: Identifiable {
    let file: URL
    let title: String
    var id: String { file.path }
}

enum VideoDigestModelLanguages {
    static let all = ["English", "Greek", "French", "German", "Spanish", "Italian"]
}

/// The digest's or the full transcript's HTML, with Share for the HTML and
/// the Word file.
private struct DigestReader: View {
    let entry: VideoDigestEntry
    let library: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var transcript = false

    private var shown: URL? { transcript ? entry.transcriptHTML : (entry.html ?? entry.transcriptHTML) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if entry.html != nil, entry.transcriptHTML != nil {
                    Picker("Show", selection: $transcript) {
                        Text("Digest").tag(false)
                        Text("Full transcript").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                if let html = shown {
                    WebPage(file: html, root: library).id(html)
                } else {
                    Text("Not ready yet.")
                }
            }
            .navigationTitle(entry.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if let html = shown {
                        let docx = html.deletingPathExtension().appendingPathExtension("docx")
                        let items = FileManager.default.fileExists(atPath: docx.path) ? [html, docx] : [html]
                        ShareLink(items: items) { Image(systemName: "square.and.arrow.up") }
                    }
                }
            }
        }
    }
}

struct WebPage: UIViewRepresentable {
    let file: URL
    let root: URL?

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        let access = root?.startAccessingSecurityScopedResource() ?? false
        if let data = try? Data(contentsOf: file), let html = String(data: data, encoding: .utf8) {
            // Images are embedded, so the page needs nothing else from the folder.
            view.loadHTMLString(html, baseURL: nil)
        }
        if access { root?.stopAccessingSecurityScopedResource() }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// The followed and muted channels and the topics (FR-91).
struct ChannelsView: View {
    @StateObject var model: VideoChannelsModel
    /// A text shared to untype: its channels are looked for at once.
    var shared: String?
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var topic = ""
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("A text with YouTube links", text: $text, axis: .vertical)
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        text = UIPasteboard.general.string ?? ""
                    } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    Button {
                        Task { await model.find(in: text) }
                    } label: {
                        HStack {
                            Text("Find the channels")
                            if model.working { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.working)
                    if let found = model.found {
                        if !found.channels.isEmpty {
                            // Borderless, so a tap in the row hits one button, not both.
                            HStack(spacing: 24) {
                                Button("All") {
                                    model.chosen = Set(found.channels.filter { model.standing($0.channel) != .following }.map(\.id))
                                }
                                Button("None") { model.chosen = [] }
                            }
                            .buttonStyle(.borderless)
                        }
                        ForEach(found.channels) { item in
                            let standing = model.standing(item.channel)
                            Toggle(isOn: Binding(
                                get: { model.chosen.contains(item.id) },
                                set: { if $0 { model.chosen.insert(item.id) } else { model.chosen.remove(item.id) } }
                            )) {
                                VStack(alignment: .leading) {
                                    Text(item.channel.name)
                                    Text("\(item.mentions) in the text" + (standing == .following ? " · already followed" : standing == .muted ? " · muted" : "")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(standing == .following)
                        }
                        Button("Follow the \(model.chosen.count) chosen") {
                            model.followChosen()
                            if model.problem == nil {
                                model.clearFound()
                                text = ""
                            }
                        }
                        .disabled(model.chosen.isEmpty)
                        if found.channels.isEmpty { Text("No channel could be read from it.").font(.footnote).foregroundStyle(.secondary) }
                        if found.unread > 0 { Text("\(found.unread) could not be read.").font(.footnote).foregroundStyle(.orange) }
                        if found.skipped > 0 { Text("\(found.skipped) videos beyond the first \(YouTubeChannels.videoLimit) were not looked at.").font(.footnote).foregroundStyle(.orange) }
                    }
                } header: {
                    Text("From a text")
                } footer: {
                    Text("A newsletter, notes, a list of links: the channels of the videos in it are found, and you choose which to follow. You can also share a text to untype from another app.")
                }
                Section {
                    TextField("Channel address, @handle or a video's address", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(follow)
                    Button {
                        address = UIPasteboard.general.string ?? ""
                    } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    Button(action: follow) {
                        HStack {
                            Text("Follow")
                            if model.working { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.working)
                    if let problem = model.problem {
                        Text(problem).font(.footnote).foregroundStyle(.orange)
                    }
                }
                Section("Following") {
                    if model.channels.following.isEmpty { Text("No channel yet.").foregroundStyle(.secondary) }
                    ForEach(model.channels.following) { channel in
                        Text(channel.name)
                            .swipeActions {
                                Button("Remove", role: .destructive) { model.forget(channel) }
                                Button("Mute") { model.mute(channel) }.tint(.orange)
                            }
                    }
                }
                Section("Muted") {
                    if model.channels.muted.isEmpty { Text("No channel is muted.").foregroundStyle(.secondary) }
                    ForEach(model.channels.muted) { channel in
                        Text(channel.name)
                            .swipeActions {
                                Button("Unmute") { model.forget(channel) }
                                Button("Follow") { model.follow(channel) }.tint(.green)
                            }
                    }
                }
                Section {
                    ForEach(model.channels.topics, id: \.self) { topic in
                        Text(topic)
                            .swipeActions { Button("Remove", role: .destructive) { model.removeTopic(topic) } }
                    }
                    HStack {
                        TextField("A topic, as search terms", text: $topic).onSubmit(addTopic)
                        Button("Add", action: addTopic).disabled(topic.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Topics")
                } footer: {
                    Text("The agent lists the new videos of the followed channels and what the web search finds for the topics, never those of a muted channel. Swipe a line to change it; you can also ask the agent to follow or mute the channel of a video. Shared with the Mac.")
                }
            }
            .navigationTitle("Channels")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if let shared, text.isEmpty {
                    text = shared
                    await model.find(in: shared)
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { model.reload() }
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
