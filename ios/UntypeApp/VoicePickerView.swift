import SwiftUI
import UntypeCore

/// The voice the Gemini Live model speaks with (FR-109): the service's whole
/// list, with the ones the user marked as favourites first.
struct VoicePickerView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var voices: [GeminiVoice] = []
    @State private var search = ""
    /// The language whose voices are listed; empty: all of them.
    @State private var language = ""
    @State private var loading = false
    @State private var problem: String?

    private static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("GeminiVoices.json")

    private var languages: [(code: String, count: Int)] {
        Dictionary(grouping: voices, by: \.language).map { ($0.key, $0.value.count) }.sorted { $0.code < $1.code }
    }

    private var favourites: [GeminiVoice] {
        settings.favouriteVoices.filter { search.isEmpty || $0.matches(search) }
    }

    private var listed: [GeminiVoice] {
        voices.filter { (language.isEmpty || $0.language == language) && (search.isEmpty || $0.matches(search)) }
    }

    var body: some View {
        List {
            Section {
                Button {
                    settings.chooseVoice(nil)
                } label: {
                    HStack {
                        Text("The model's own voice").foregroundStyle(.primary)
                        Spacer()
                        if settings.talkGeminiVoice.isEmpty {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
            } footer: {
                Text("Tap a voice to use it; its language is filled in Settings. Tap the star to keep a voice in your favourites.")
            }

            if !favourites.isEmpty {
                Section("Favourites") {
                    ForEach(favourites) { row($0) }
                }
            }

            Section {
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.red)
                }
                if loading && voices.isEmpty {
                    HStack { ProgressView(); Text("Reading the voices…").foregroundStyle(.secondary) }
                }
                ForEach(listed) { row($0) }
            } header: {
                if !voices.isEmpty {
                    Text(language.isEmpty ? "All voices (\(listed.count))" : "\(language) (\(listed.count))")
                }
            }
        }
        .searchable(text: $search, prompt: "Name, language, female, calm…")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("Language", selection: $language) {
                        Text("All languages (\(voices.count))").tag("")
                        ForEach(languages, id: \.code) { item in
                            Text("\(item.code) (\(item.count))").tag(item.code)
                        }
                    }
                } label: {
                    Label(language.isEmpty ? "All" : language, systemImage: "globe")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(voices.isEmpty)
                Button {
                    Task { await read() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading)
                .accessibilityLabel("Read the list again")
            }
        }
        .task {
            if let kept = try? JSONDecoder().decode([GeminiVoice].self, from: Data(contentsOf: Self.cache)), !kept.isEmpty {
                show(kept)
            } else {
                await read()
            }
        }
    }

    private func row(_ voice: GeminiVoice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                settings.chooseVoice(voice)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(voice.name).foregroundStyle(.primary)
                        Text(voice.traits).font(.footnote).foregroundStyle(.secondary)
                        if settings.talkGeminiVoice == voice.id {
                            Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.tint)
                        }
                    }
                    Text("\(voice.id) · \(voice.language)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    if !voice.about.isEmpty {
                        Text(voice.about).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                settings.toggleFavourite(voice)
            } label: {
                Image(systemName: settings.isFavourite(voice) ? "star.fill" : "star")
                    .foregroundStyle(settings.isFavourite(voice) ? .yellow : .secondary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(settings.isFavourite(voice) ? "Remove from favourites" : "Add to favourites")
        }
    }

    private func show(_ list: [GeminiVoice]) {
        voices = list
        // Start on the language in use, when the list has it.
        let wanted = list.first { $0.id == settings.talkGeminiVoice }?.language ?? settings.talkGeminiVoiceLanguage.trimmingCharacters(in: .whitespaces)
        if language.isEmpty, list.contains(where: { $0.language == wanted }) {
            language = wanted
        }
    }

    private func read() async {
        guard let key = KeychainStore.read(AppSettings.geminiKeyName) else {
            problem = "Enter the Google key in Settings first: the list of voices is read with it."
            return
        }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let list = try await GeminiVoices.list(apiKey: key)
            guard !list.isEmpty else {
                problem = "The service gave no voices."
                return
            }
            show(list)
            try? JSONEncoder().encode(list).write(to: Self.cache, options: .atomic)
        } catch {
            problem = error.localizedDescription
        }
    }
}
