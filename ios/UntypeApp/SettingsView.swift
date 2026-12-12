import SwiftUI
import UntypeCore

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var newWord = ""
    @State private var workMailState: (ready: Bool, text: String)?
    @State private var wordProblem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    KeyField(title: "Soniox key", name: AppSettings.sonioxKeyName)
                    TextField("Languages (for example: el, en)", text: $settings.languages)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Speech")
                } footer: {
                    Text("Soniox writes what you say. The languages are the ones you speak, as two-letter codes separated by commas.")
                }

                Section {
                    Picker("Provider", selection: $settings.providerRaw) {
                        Text("None").tag("")
                        ForEach(ModelProvider.allCases) { provider in
                            Text(provider.title).tag(provider.rawValue)
                        }
                    }
                    if let provider = settings.provider {
                        KeyField(title: "\(provider.title) key", name: provider.keyName)
                            .id(provider.keyName)
                        TextField(provider == .azureOpenAI ? "Deployment" : "Model", text: $settings.modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if provider.needsEndpoint {
                            TextField("\(provider.endpointLabel) (\(provider.endpointExample))", text: $settings.endpoint)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                        }
                        if provider == .azureOpenAI {
                            TextField("API version", text: $settings.azureAPIVersion)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                } header: {
                    Text("Refine and Translate")
                } footer: {
                    Text("Needed only for Refine and Translate. Dictation works without it.")
                }

                Section {
                    Picker("Voice model", selection: $settings.talkProviderRaw) {
                        Text("None").tag("")
                        ForEach(LiveVoiceProvider.allCases, id: \.rawValue) { provider in
                            Text(provider.title).tag(provider.rawValue)
                        }
                    }
                    if settings.talkProvider == .gemini {
                        KeyField(title: "Google key", name: AppSettings.geminiKeyName)
                            .id("talk." + AppSettings.geminiKeyName)
                        plainField("Model (for example: gemini-4-live)", $settings.talkGeminiModel)
                        NavigationLink {
                            VoicePickerView()
                        } label: {
                            LabeledContent("Voice") {
                                Text(settings.talkGeminiVoice.isEmpty ? "The model's own" : "\(settings.talkGeminiVoiceName) (\(settings.talkGeminiVoice))")
                            }
                        }
                        plainField("Language of the voice (for example: el-GR)", $settings.talkGeminiVoiceLanguage)
                    }
                    if settings.talkProvider == .openai {
                        KeyField(title: "OpenAI key", name: AppSettings.openAIKeyName)
                        plainField("Model (for example: gpt-realtime-2.1)", $settings.talkOpenAIModel)
                        plainField("Writes down what you say (for example: gpt-4o-transcribe)", $settings.talkOpenAITranscriptionModel)
                        voicePicker(.openai, $settings.talkOpenAIVoice)
                    }
                    if settings.talkProvider == .openaiLive {
                        KeyField(title: "OpenAI key", name: AppSettings.openAIKeyName)
                        plainField("Model (for example: gpt-live-1.1)", $settings.talkLiveModel)
                        plainField("Model behind it (for example: gpt-5.6-luna)", $settings.talkLiveBackendModel)
                        voicePicker(.openaiLive, $settings.talkLiveVoice)
                    }
                    if settings.talkProvider == .azure {
                        KeyField(title: "Azure key", name: AppSettings.azureTalkKeyName)
                        plainField("Endpoint (for example: https://name.openai.azure.com)", $settings.talkAzureEndpoint)
                        plainField("Realtime deployment (for example: gpt-realtime-2.1)", $settings.talkAzureDeployment)
                        plainField("Transcription deployment (for example: gpt-4o-transcribe)", $settings.talkAzureTranscription)
                        voicePicker(.azure, $settings.talkOpenAIVoice)
                    }
                    if settings.talkProvider != nil {
                        Picker("Speaking pace", selection: $settings.talkPaceRaw) {
                            Text("The model's own").tag("")
                            ForEach(LiveVoicePace.allCases, id: \.rawValue) { pace in
                                Text(pace.title).tag(pace.rawValue)
                            }
                        }
                        KeyField(title: "Tavily key (web search)", name: AppSettings.searchKeyName)
                        LabeledContent("Results of a search") { numberField("1–20", $settings.searchResults) }
                        LabeledContent("Results with their content") { numberField("0 or more", $settings.searchContents) }
                        LabeledContent("Characters of a page, at most") { numberField("500 or more", $settings.searchCharacters) }
                    }
                } header: {
                    Text("Talking about a video")
                } footer: {
                    Text("In Videos, swipe a video and tap Talk: a voice model that has the video's transcript and a web search answers aloud. The provider charges each minute. The Google key is the same one as for Google Gemini above. Gemini: choose the voice from the service's list and mark the ones you like as favourites; without a language of the voice, a voice speaks with an American accent. GPT-Live listens and speaks all the time and hands every question about the material, and every tool, to the model behind it: both are charged, and it has no written conversations. Speaking pace: OpenAI Realtime changes the speed of the sound exactly; the other models are asked to speak slower or faster and follow it loosely. Azure: the realtime and transcription models deployed in your Azure OpenAI (Microsoft Foundry) resource, with that resource's key.")
                }

                Section {
                    Toggle("Work mail and calendar", isOn: $settings.talkWorkMail)
                        .disabled(!WorkMail.isBuilt)
                    if settings.talkWorkMail || !WorkMail.isBuilt {
                        Text(workMailState?.text ?? "Checking…")
                            .font(.footnote)
                            .foregroundStyle(workMailState?.ready == false ? .red : .secondary)
                    }
                } header: {
                    Text("Microsoft 365")
                } footer: {
                    Text("The video agent can then read your work mail, prepare emails as drafts and read your work calendar. It uses the sign-in of the M365Mail app on this phone and cannot send, move or delete anything: a draft waits in Drafts for you. What it reads goes to the provider of the voice model, and what is said is kept with the saved conversation.")
                }
                .task(id: settings.talkWorkMail) { workMailState = await WorkMail.state() }

                Section {
                    HStack {
                        TextField("New word", text: $newWord)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit(addWord)
                        Button("Add", action: addWord)
                            .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let problem = wordProblem ?? settings.dictionaryProblem {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    ForEach(settings.dictionary.entries) { entry in
                        Text(entry.term)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            settings.removeWord(settings.dictionary.entries[index].term)
                        }
                    }
                } header: {
                    Text("Dictionary")
                } footer: {
                    Text("Names, abbreviations and terms that are not heard right, written the way they must be written. Swipe a word to remove it.")
                }

                Section {
                    LabeledContent("Version", value: Self.version)
                } footer: {
                    Text("Keys are kept in this device's Keychain.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// OpenAI names its voices in its documentation and has no list to read:
    /// the known ones to choose from, and any other name by typing it.
    @ViewBuilder
    private func voicePicker(_ provider: LiveVoiceProvider, _ voice: Binding<String>) -> some View {
        let known = provider.knownVoices
        Picker("Voice", selection: voice) {
            Text("The model's own").tag("")
            ForEach(known, id: \.self) { name in
                Text(LiveVoiceProvider.liveVoiceNotes[name].map { "\(name) — \($0)" } ?? name).tag(name)
            }
            if !voice.wrappedValue.isEmpty, !known.contains(voice.wrappedValue) {
                Text(voice.wrappedValue).tag(voice.wrappedValue)
            }
        }
        plainField("Voice by name (any other the service has)", voice)
    }

    private func plainField(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func numberField(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 110)
    }

    private func addWord() {
        wordProblem = settings.addWord(newWord)
        if wordProblem == nil {
            newWord = ""
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) · build \(build)"
    }
}

/// A key of a provider: shown as dots, stored in the Keychain when the
/// field is left or submitted.
private struct KeyField: View {
    let title: String
    let name: String
    @State private var value = ""
    @State private var stored = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SecureField(stored ? "\(title) (stored)" : title, text: $value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit(save)
                if stored {
                    Button(role: .destructive) {
                        value = ""
                        store("")
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove the \(title)")
                }
            }
            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .onAppear {
            stored = KeychainStore.read(name) != nil
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused {
                save()
            }
        }
        .onDisappear(perform: save)
    }

    private func save() {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        store(value)
        value = ""
    }

    private func store(_ newValue: String) {
        do {
            try KeychainStore.write(name, newValue)
            stored = KeychainStore.read(name) != nil
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
