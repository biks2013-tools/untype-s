import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UntypeCore

/// Share → untype on a YouTube video (plan-080 step 4). "My Mac" writes the
/// request into the videos folder in iCloud at once; "This iPhone" queues it
/// for the app, which starts the digest when it is opened (an extension may
/// not do the work, nor open the app).
final class ShareViewController: UIViewController {
    private let state = ShareState()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(state: state, close: { [weak self] in self?.finish() }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await findAddress() }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// The first YouTube address among the shared items (a URL, or text
    /// holding one), and the whole text when it points to several videos or
    /// to channels: those can be looked up for channels to follow (FR-93).
    private func findAddress() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var all = ""
        for provider in providers {
            for type in [UTType.url, UTType.plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                guard let item = try? await provider.loadItem(forTypeIdentifier: type.identifier) else { continue }
                all += ((item as? URL)?.absoluteString ?? (item as? String) ?? "") + "\n"
            }
        }
        let references = YouTubeChannels.references(in: all)
        let first = references.videos.first ?? all.split(whereSeparator: \.isWhitespace).lazy.compactMap { YouTubeVideo.videoID(from: String($0)) }.first
        await MainActor.run {
            state.videoID = first
            if references.videos.count > 1 || !references.channels.isEmpty {
                state.channelsText = all
                state.references = references.videos.count + references.channels.count
            }
            if first == nil, state.channelsText == nil {
                state.message = "This has no YouTube video or channel in it."
            }
        }
    }
}

@MainActor
final class ShareState: ObservableObject {
    @Published var videoID: String?
    @Published var language = ""
    @Published var docx = false
    @Published var output = VideoDigestOutput(rawValue: SharedVideoQueue.defaults?.string(forKey: "videos.output") ?? "") ?? .digest
    @Published var place = SharedVideoQueue.defaults?.string(forKey: "videos.place") ?? "phone"
    @Published var message: String?
    @Published var sent = false
    /// The shared text, when channels can be looked for in it.
    @Published var channelsText: String?
    @Published var references = 0
}

private struct ShareView: View {
    @ObservedObject var state: ShareState
    let close: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if let id = state.videoID {
                    Section {
                        Label(YouTubeVideo.watchURL(id), systemImage: "play.rectangle")
                            .font(.footnote)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Picker("Language", selection: $state.language) {
                            Text("As spoken in the video").tag("")
                            ForEach(["English", "Greek", "French", "German", "Spanish", "Italian"], id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Make", selection: $state.output) {
                            ForEach(VideoDigestOutput.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Toggle("Also a Word document", isOn: $state.docx)
                        Picker("Make it on", selection: $state.place) {
                            Text("This iPhone").tag("phone")
                            Text("My Mac").tag("mac")
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(state.place == "phone"
                             ? "Open untype: it starts there, from the video's captions (no screenshots)."
                             : "untype on your Mac makes it, with screenshots; it appears in untype → Videos.")
                    }
                }
                if let text = state.channelsText {
                    Section {
                        Button {
                            SharedVideoQueue.defaults?.set(text, forKey: SharedVideoQueue.channelsTextKey)
                            state.message = "Open untype: Channels shows the channels of this text, to choose which to follow."
                            state.sent = true
                        } label: {
                            Label("Find channels to follow (\(state.references) links)", systemImage: "list.star")
                        }
                        .disabled(state.sent)
                    } footer: {
                        Text("The channels of the videos and channel links in this text; you choose in untype which to follow.")
                    }
                }
                if let message = state.message {
                    Section { Text(message).font(.footnote) }
                }
            }
            .navigationTitle("Video digest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(state.sent ? "Done" : "Cancel", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(state.place == "phone" ? "Queue" : "Send") { send() }
                        .disabled(state.videoID == nil || state.sent)
                }
            }
        }
    }

    private func send() {
        guard let id = state.videoID else { return }
        let url = YouTubeVideo.watchURL(id)
        let language = state.language.isEmpty ? nil : state.language
        SharedVideoQueue.defaults?.set(state.place, forKey: "videos.place")
        SharedVideoQueue.defaults?.set(state.output.rawValue, forKey: "videos.output")
        do {
            if state.place == "mac" {
                do {
                    try SharedVideoQueue.sendToMac(url: url, language: language, docx: state.docx, output: state.output)
                    state.message = "Sent to your Mac."
                } catch {
                    // The folder could not be reached from here: the app sends it when opened.
                    try SharedVideoQueue.add(.init(url: url, language: language, docx: state.docx, output: state.output, place: .mac))
                    state.message = "untype sends it to your Mac when you open it (\(error.localizedDescription))."
                }
            } else {
                try SharedVideoQueue.add(.init(url: url, language: language, docx: state.docx, output: state.output, place: .phone))
                state.message = "Queued. Open untype: it starts in Videos."
            }
            state.sent = true
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                close()
            }
        } catch {
            state.message = error.localizedDescription
        }
    }
}
