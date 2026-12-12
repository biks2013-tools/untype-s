import Foundation
import SwiftUI
import UntypeCore

/// The model providers the iPhone and iPad app can call for Refine and
/// Translate. The names of the keys are those of the Mac app.
enum ModelProvider: String, CaseIterable, Identifiable {
    case deepseek
    case google
    case azureOpenAI
    case azureAnthropic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .google: return "Google Gemini"
        case .azureOpenAI: return "Azure OpenAI"
        case .azureAnthropic: return "Claude (Azure Foundry)"
        }
    }

    var keyName: String {
        switch self {
        case .deepseek: return "DEEPSEEK_API_KEY"
        case .google: return "GOOGLE_API_KEY"
        case .azureOpenAI: return "AZURE_OPENAI_API_KEY"
        case .azureAnthropic: return "ANTHROPIC_FOUNDRY_API_KEY"
        }
    }

    /// Whether the provider needs an address of the user's own.
    var needsEndpoint: Bool {
        self != .google
    }

    var endpointLabel: String {
        switch self {
        case .deepseek: return "API address"
        case .google: return ""
        case .azureOpenAI: return "Endpoint"
        case .azureAnthropic: return "Base URL"
        }
    }

    var endpointExample: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com"
        case .google: return ""
        case .azureOpenAI: return "https://name.openai.azure.com"
        case .azureAnthropic: return "https://name.services.ai.azure.com/anthropic"
        }
    }
}

enum TargetLanguage: String, CaseIterable, Identifiable {
    case english = "English"
    case greek = "Greek"

    var id: String { rawValue }
}

/// What the user has set. Keys live in the Keychain, the rest in the app's
/// preferences. Nothing has a value until the user gives one: a missing
/// setting is reported when it is needed.
@MainActor
final class AppSettings: ObservableObject {
    static let sonioxKeyName = STTProvider.soniox.apiKeyEnvName

    @AppStorage("speech.languages") var languages = ""
    @AppStorage("model.provider") var providerRaw = ""
    @AppStorage("model.name") var modelName = ""
    @AppStorage("model.endpoint") var endpoint = ""
    @AppStorage("model.azureAPIVersion") var azureAPIVersion = ""
    @AppStorage("operators.refine") var refine = false
    @AppStorage("operators.translate") var translate = false
    @AppStorage("operators.target") var targetRaw = TargetLanguage.english.rawValue
    /// Whether a meeting starts with the live transcript on; the switch
    /// remembers the last choice.
    @AppStorage("meeting.transcript") var meetingTranscript = true

    // Talking about a video (FR-90): the voice model and its web search.
    static let openAIKeyName = VideoConversationSettings.openAIKeyKey
    static let geminiKeyName = VideoConversationSettings.geminiKeyKey
    static let searchKeyName = WebSearchSettings.keyKey
    static let azureTalkKeyName = VideoConversationSettings.azureKeyKey
    @AppStorage("talk.provider") var talkProviderRaw = ""
    @AppStorage("talk.geminiModel") var talkGeminiModel = ""
    @AppStorage("talk.openAIModel") var talkOpenAIModel = ""
    /// The Gemini voice (FR-109): its id, its name for showing, the language
    /// it speaks, and the voices marked as favourites (JSON, on this device).
    @AppStorage("talk.geminiVoice") var talkGeminiVoice = ""
    @AppStorage("talk.geminiVoiceName") var talkGeminiVoiceName = ""
    @AppStorage("talk.geminiVoiceLanguage") var talkGeminiVoiceLanguage = ""
    @AppStorage("talk.geminiFavouriteVoices") private var favouriteVoicesData = Data()
    /// OpenAI's voices (FR-110): Realtime's (Azure's too) and GPT-Live's; empty: the model's own.
    @AppStorage("talk.openAIVoice") var talkOpenAIVoice = ""
    @AppStorage("talk.liveVoice") var talkLiveVoice = ""
    @AppStorage("talk.liveModel") var talkLiveModel = ""
    @AppStorage("talk.liveBackendModel") var talkLiveBackendModel = ""
    /// How fast the voice model speaks (a `LiveVoicePace`); empty: its own pace.
    @AppStorage("talk.pace") var talkPaceRaw = ""
    @AppStorage("talk.openAITranscriptionModel") var talkOpenAITranscriptionModel = ""
    @AppStorage("talk.azureEndpoint") var talkAzureEndpoint = ""
    @AppStorage("talk.azureDeployment") var talkAzureDeployment = ""
    @AppStorage("talk.azureTranscription") var talkAzureTranscription = ""
    /// The video agent reads the work mail and calendar through M365Mail (FR-111).
    @AppStorage("talk.workMail") var talkWorkMail = false
    /// The microphone opens only on "Speak" (for places where others talk).
    @AppStorage("talk.onDemand") var talkOnDemand = false
    /// The conversation is written: no microphone, nothing spoken (FR-101).
    @AppStorage("talk.typed") var talkTyped = false
    /// Numbers as typed; empty until the user gives one.
    @AppStorage("talk.search.results") var searchResults = ""
    @AppStorage("talk.search.contents") var searchContents = ""
    @AppStorage("talk.search.characters") var searchCharacters = ""

    @Published private(set) var dictionary = UserDictionary.empty
    @Published var dictionaryProblem: String?

    init() {
        do {
            dictionary = try UserDictionaryStore.load()
        } catch {
            dictionaryProblem = error.localizedDescription
        }
    }

    var provider: ModelProvider? {
        ModelProvider(rawValue: providerRaw)
    }

    var target: TargetLanguage {
        TargetLanguage(rawValue: targetRaw) ?? .english
    }

    var hasSonioxKey: Bool {
        KeychainStore.read(Self.sonioxKeyName) != nil
    }

    var languageCodes: [String] {
        languages
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
    }

    func sonioxOptions() throws -> SonioxTranscriberOptions {
        guard let key = KeychainStore.read(Self.sonioxKeyName) else {
            throw AppError("Enter your Soniox key in Settings to dictate.")
        }
        let codes = languageCodes
        guard !codes.isEmpty else {
            throw AppError("Enter at least one language in Settings (for example: el, en).")
        }
        return SonioxTranscriberOptions(
            apiKey: key,
            model: STTProvider.soniox.defaultModel,
            endpoint: STTProvider.soniox.defaultEndpoint,
            languages: codes,
            sampleRate: DictationEngine.sampleRate,
            enableEndpointDetection: true,
            terms: dictionary.terms
        )
    }

    /// The model client's configuration for a call with `systemPrompt`.
    func modelConfig(systemPrompt: String) throws -> LLMConfig {
        guard let provider else {
            throw AppError("Choose a model provider in Settings to use Refine or Translate.")
        }
        guard let key = KeychainStore.read(provider.keyName) else {
            throw AppError("Enter the \(provider.title) key in Settings.")
        }
        let model = modelName.trimmingCharacters(in: .whitespaces)
        guard !model.isEmpty else {
            throw AppError("Enter the model's name in Settings.")
        }
        let address = endpoint.trimmingCharacters(in: .whitespaces)
        if provider.needsEndpoint, address.isEmpty {
            throw AppError("Enter the \(provider.endpointLabel.lowercased()) of \(provider.title) in Settings.")
        }
        let coreProvider: LLMProvider
        let providerConfig: ProviderConfig
        switch provider {
        case .deepseek:
            coreProvider = .deepseek
            providerConfig = .openAICompatible(apiKey: key, baseURL: address)
        case .google:
            coreProvider = .google
            providerConfig = .google(apiKey: key)
        case .azureOpenAI:
            let version = azureAPIVersion.trimmingCharacters(in: .whitespaces)
            guard !version.isEmpty else {
                throw AppError("Enter the Azure OpenAI API version in Settings.")
            }
            coreProvider = .azureOpenAI
            providerConfig = .azureOpenAI(apiKey: key, endpoint: address, deployment: model, apiVersion: version)
        case .azureAnthropic:
            coreProvider = .azureAnthropic
            providerConfig = .anthropic(apiKey: key, baseURL: address)
        }
        return LLMConfig(
            enabled: true,
            provider: coreProvider,
            model: model,
            systemPrompt: systemPrompt,
            requestTimeoutMs: 30_000,
            providerConfig: providerConfig,
            verbose: false
        )
    }

    // MARK: - Talking about a video

    var talkProvider: LiveVoiceProvider? {
        LiveVoiceProvider(rawValue: talkProviderRaw)
    }

    var favouriteVoices: [GeminiVoice] {
        (try? JSONDecoder().decode([GeminiVoice].self, from: favouriteVoicesData)) ?? []
    }

    func isFavourite(_ voice: GeminiVoice) -> Bool {
        favouriteVoices.contains { $0.id == voice.id }
    }

    func toggleFavourite(_ voice: GeminiVoice) {
        var kept = favouriteVoices
        if let index = kept.firstIndex(where: { $0.id == voice.id }) {
            kept.remove(at: index)
        } else {
            kept.append(voice)
        }
        favouriteVoicesData = (try? JSONEncoder().encode(kept)) ?? Data()
    }

    /// The voice the model speaks with; nil: the model's own. A voice brings
    /// its language, which stays a field of Settings that can be changed.
    func chooseVoice(_ voice: GeminiVoice?) {
        talkGeminiVoice = voice?.id ?? ""
        talkGeminiVoiceName = voice?.name ?? ""
        if let voice, !voice.language.isEmpty {
            talkGeminiVoiceLanguage = voice.language
        }
    }

    /// What a web search gives the voice model, as set in Settings.
    func searchSettings() throws -> WebSearchSettings {
        func number(_ text: String, _ name: String) throws -> Int {
            guard let value = Int(text.trimmingCharacters(in: .whitespaces)) else {
                throw AppError("Enter \(name) in Settings → Talking about a video.")
            }
            return value
        }
        do {
            return try WebSearchSettings(
                results: try number(searchResults, "how many results a web search lists"),
                contents: try number(searchContents, "how many results come with their content"),
                characters: try number(searchCharacters, "the most characters of a page")
            )
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError("Settings → Talking about a video: the results must be 1 to 20, the results with content no more than the results, and the characters a page at least 500.")
        }
    }

    /// Everything a spoken conversation about a video needs; what is
    /// missing is named.
    func talkSettings() throws -> VideoConversationSettings {
        guard let provider = talkProvider else {
            throw AppError("Choose the voice model in Settings → Talking about a video.")
        }
        func required(_ text: String, _ name: String) throws -> String {
            let value = text.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else {
                throw AppError("Enter \(name) in Settings → Talking about a video.")
            }
            return value
        }
        func key(_ keyName: String, _ name: String) throws -> String {
            guard let key = KeychainStore.read(keyName) else {
                throw AppError("Enter the \(name) key in Settings → Talking about a video.")
            }
            return key
        }
        let model: String, apiKey: String
        var transcription: String?, endpoint: String?, backend: String?
        switch provider {
        case .gemini:
            model = try required(talkGeminiModel, "the Gemini Live model's name")
            apiKey = try key(Self.geminiKeyName, "Google")
        case .openai:
            model = try required(talkOpenAIModel, "the OpenAI Realtime model's name")
            apiKey = try key(Self.openAIKeyName, "OpenAI")
            transcription = try required(talkOpenAITranscriptionModel, "the model that writes down what you say")
        case .openaiLive:
            model = try required(talkLiveModel, "the GPT-Live model's name")
            backend = try required(talkLiveBackendModel, "the model behind GPT-Live (it thinks and uses the tools)")
            apiKey = try key(Self.openAIKeyName, "OpenAI")
        case .azure:
            endpoint = try required(talkAzureEndpoint, "the Azure endpoint")
            model = try required(talkAzureDeployment, "the Azure realtime deployment's name")
            transcription = try required(talkAzureTranscription, "the Azure transcription deployment's name")
            apiKey = try key(Self.azureTalkKeyName, "Azure")
        }
        guard let searchKey = KeychainStore.read(Self.searchKeyName) else {
            throw AppError("Enter the Tavily key (web search) in Settings → Talking about a video.")
        }
        func optional(_ text: String) -> String? {
            let value = text.trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        let voice: String?
        switch provider {
        case .gemini: voice = optional(talkGeminiVoice)
        case .openai, .azure: voice = optional(talkOpenAIVoice)
        case .openaiLive: voice = optional(talkLiveVoice)
        }
        return VideoConversationSettings(provider: provider, model: model, apiKey: apiKey, transcriptionModel: transcription, endpoint: endpoint, searchKey: searchKey, search: try searchSettings(),
                                         voice: voice, voiceLanguage: provider == .gemini ? optional(talkGeminiVoiceLanguage) : nil,
                                         pace: LiveVoicePace(rawValue: talkPaceRaw), backendModel: backend)
    }

    // MARK: - Dictionary

    func addWord(_ word: String) -> String? {
        var changed = dictionary
        do {
            try changed.add(word)
            try UserDictionaryStore.save(changed)
            dictionary = changed
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func removeWord(_ term: String) {
        var changed = dictionary
        changed.remove(term)
        do {
            try UserDictionaryStore.save(changed)
            dictionary = changed
        } catch {
            dictionaryProblem = error.localizedDescription
        }
    }
}
