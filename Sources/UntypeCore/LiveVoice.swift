import Foundation

// A spoken conversation with a speech-to-speech model (FR-90, plan-082):
// Gemini Live, OpenAI Realtime or OpenAI Realtime on Azure (Microsoft
// Foundry) over a WebSocket, with tools the app runs.
// Audio both ways is PCM16 mono at `LiveVoice.sampleRate`.

public enum LiveVoice {
    /// The rate of the audio sent and received (both models speak at 24 kHz).
    public static let sampleRate = 24_000
}

public enum LiveVoiceProvider: String, CaseIterable, Sendable, Codable {
    case gemini
    case openai
    /// OpenAI's realtime models deployed in the user's Azure (Microsoft Foundry) resource.
    case azure
    /// OpenAI's GPT-Live models (FR-110): the voice model listens and speaks
    /// all the time and hands the thinking and the tools to a second model.
    case openaiLive = "openai-live"

    public var title: String {
        switch self {
        case .gemini: return "Gemini Live"
        case .openai: return "OpenAI Realtime"
        case .azure: return "Azure OpenAI Realtime"
        case .openaiLive: return "OpenAI GPT-Live"
        }
    }

    /// For a narrow picker (the iPhone's).
    public var shortTitle: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "OpenAI"
        case .azure: return "Azure"
        case .openaiLive: return "GPT-Live"
        }
    }

    /// Whose messages the connection speaks.
    enum Wire {
        case gemini, realtime, live
    }

    var wire: Wire {
        switch self {
        case .gemini: return .gemini
        case .openai, .azure: return .realtime
        case .openaiLive: return .live
        }
    }

    /// What a saved conversation names as its provider. A build that does
    /// not know GPT-Live (Mac build 111 and before) cannot read a record
    /// with a provider it does not know and would not list the
    /// conversation; the record's model name tells the two apart.
    public var recorded: LiveVoiceProvider {
        self == .openaiLive ? .openai : self
    }

    /// The preset voices OpenAI names in its reference (2026-12-06); it has
    /// no list to read them from. Any other name can be typed.
    public var knownVoices: [String] {
        switch self {
        case .gemini: return []
        case .openai, .azure: return ["alloy", "ash", "ballad", "cedar", "coral", "echo", "marin", "sage", "shimmer", "verse"]
        case .openaiLive: return ["alloy", "ash", "ballad", "beacon", "bossa", "brise", "calandria", "cedar", "cinder", "compas", "coral", "delta", "destello", "echo", "flitz", "gleam", "halo", "harema", "hornero", "juni", "luciernaga", "marin", "meridian", "nira", "noeul", "nuri", "pearl", "quartz", "ripple", "sage", "shida", "shimmer", "sillage", "stone", "tempo", "verse", "vesper", "willow"]
        }
    }
}

extension LiveVoiceProvider {
    /// What OpenAI says of GPT-Live's regional voices (language, regional
    /// influence, presentation), for telling them apart in a list.
    public static let liveVoiceNotes: [String: String] = [
        "pearl": "English, Australian, feminine", "quartz": "English, Australian, feminine", "ripple": "English, Australian, masculine",
        "halo": "English, British, feminine", "vesper": "English, British, masculine",
        "willow": "English, Irish, feminine", "stone": "English, Irish, masculine",
        "gleam": "English, North American, feminine", "meridian": "English, North American, masculine",
        "bossa": "Portuguese, Brazilian, feminine", "tempo": "Portuguese, Brazilian, masculine",
        "beacon": "English, Filipino, masculine", "delta": "English, Southern U.S., feminine", "cinder": "English, Southern U.S., masculine",
        "calandria": "Spanish, Argentine, feminine", "compas": "Spanish, Argentine, masculine", "hornero": "Spanish, Argentine, masculine",
        "luciernaga": "Spanish, Mexican, feminine", "destello": "Spanish, Mexican, masculine",
        "nuri": "German, feminine", "juni": "German, feminine", "flitz": "German, masculine",
        "brise": "French, feminine", "sillage": "French, masculine", "nira": "Hindi, feminine",
        "harema": "Japanese, feminine", "shida": "Japanese, masculine", "noeul": "Korean, feminine"
    ]
}

/// How fast the model speaks (FR-110), when the user wants it other than
/// the model's own pace. OpenAI Realtime has a setting for it; the other
/// models are told in their instruction.
public enum LiveVoicePace: String, CaseIterable, Sendable, Codable {
    case slower
    case slightlySlower = "slightly-slower"
    case slightlyFaster = "slightly-faster"
    case faster

    public var title: String {
        switch self {
        case .slower: return "Slower"
        case .slightlySlower: return "A little slower"
        case .slightlyFaster: return "A little faster"
        case .faster: return "Faster"
        }
    }

    /// OpenAI Realtime's `audio.output.speed` (1 is the model's own; 0.25 to 1.5).
    var speed: Double {
        switch self {
        case .slower: return 0.8
        case .slightlySlower: return 0.9
        case .slightlyFaster: return 1.1
        case .faster: return 1.25
        }
    }

    /// The line added to the instruction of a model with no setting for it.
    var instruction: String {
        switch self {
        case .slower: return "Speak slowly: clearly slower than your usual pace, without adding long silences."
        case .slightlySlower: return "Speak a little slower than your usual pace, without adding long silences."
        case .slightlyFaster: return "Speak a little faster than your usual pace, while staying clear."
        case .faster: return "Speak fast: clearly faster than your usual pace, while staying clear."
        }
    }
}

/// A tool the model may call; the app runs it and gives back JSON.
public struct LiveVoiceTool: Sendable, Equatable {
    public struct Parameter: Sendable, Equatable {
        public var name: String
        /// A JSON Schema type: "string", "integer".
        public var type: String
        public var description: String

        public init(name: String, type: String, description: String) {
            self.name = name
            self.type = type
            self.description = description
        }
    }

    public var name: String
    public var description: String
    public var parameters: [Parameter]
    public var required: [String]

    public init(name: String, description: String, parameters: [Parameter], required: [String]) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.required = required
    }

    /// The parameters as a JSON Schema object (the same for both models).
    var schema: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = ["type": parameter.type, "description": parameter.description]
        }
        return ["type": "object", "properties": properties, "required": required]
    }
}

/// The tools of a conversation: what the model may call, and the app's answer.
public protocol LiveVoiceToolbox: AnyObject, Sendable {
    var tools: [LiveVoiceTool] { get }
    /// Runs a call; the answer is a JSON object (`{"error": …}` when it failed).
    func run(name: String, arguments: String) async -> String
}

public struct LiveVoiceToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    /// The arguments as a JSON object.
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public enum LiveVoiceEvent: Sendable, Equatable {
    /// The session is set up: audio may be sent.
    case ready
    /// The user started to speak over the model (OpenAI): stop the playback.
    case userSpeechStarted
    case userSpeechEnded
    /// A user turn begins whose words come later under this id (OpenAI).
    case userTurn(id: String)
    /// Words the user said. `id` nil: the turn in progress (Gemini).
    /// `replaces`: the whole text of the turn, not a piece to add.
    case userText(String, id: String?, replaces: Bool)
    case modelText(String)
    /// The model's speech; `item` names the answer it belongs to (OpenAI).
    case audio(Data, item: String?)
    /// The model was cut off by the user (Gemini): stop the playback.
    case interrupted
    case turnComplete
    case toolCalls([LiveVoiceToolCall])
    /// With this the conversation continues on a new connection (Gemini).
    case resumeHandle(String)
    /// The server will close this connection soon (Gemini).
    case goingAway
    case failure(String)
    case closed(String)
}

/// The kind of microphone, for OpenAI's noise filter (plan-087).
public enum LiveVoiceNoiseReduction: String, Sendable, Equatable {
    /// Close to the mouth: headphones.
    case nearField = "near_field"
    /// At a distance: a phone's or a laptop's own microphone.
    case farField = "far_field"
}

/// What each model's messages look like. Pure: tested against messages the
/// two services sent (plan-082).
enum LiveVoiceWire {
    static func json(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The instruction with the wanted pace as its first line, for a model
    /// that has no setting for the speed of its speech.
    static func paced(_ instruction: String, _ pace: LiveVoicePace?) -> String {
        pace.map { $0.instruction + "\n" + instruction } ?? instruction
    }

    // MARK: Gemini Live

    static let geminiURL = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!

    /// `voice`: a preset voice's id; `voiceLanguage`: the language the voice
    /// speaks (BCP-47). Neither is sent when nil: the service then takes its
    /// own voice, with American English conditioning.
    static func geminiSetup(model: String, instruction: String, tools: [LiveVoiceTool], resumeHandle: String?, voice: String? = nil, voiceLanguage: String? = nil, pace: LiveVoicePace? = nil) -> String {
        let instruction = paced(instruction, pace)
        var generation: [String: Any] = ["responseModalities": ["AUDIO"]]
        var speech: [String: Any] = [:]
        if let voice, !voice.isEmpty {
            speech["voiceConfig"] = ["prebuiltVoiceConfig": ["voiceName": voice]]
        }
        if let voiceLanguage, !voiceLanguage.isEmpty {
            speech["languageCode"] = voiceLanguage
        }
        if !speech.isEmpty {
            generation["speechConfig"] = speech
        }
        var setup: [String: Any] = [
            "model": model.hasPrefix("models/") ? model : "models/" + model,
            "generationConfig": generation,
            "systemInstruction": ["parts": [["text": instruction]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "sessionResumption": resumeHandle.map { ["handle": $0] } ?? [String: Any]()
        ]
        if !tools.isEmpty {
            setup["tools"] = [["functionDeclarations": tools.map { ["name": $0.name, "description": $0.description, "parameters": $0.schema] as [String: Any] }]]
        }
        return json(["setup": setup])
    }

    static func geminiAudio(_ pcm: Data) -> String {
        json(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=\(LiveVoice.sampleRate)"]]])
    }

    /// A typed message: a whole user turn, which the model answers at once.
    static func geminiText(_ text: String) -> String {
        json(["clientContent": ["turns": [["role": "user", "parts": [["text": text]]]], "turnComplete": true]])
    }

    static func geminiToolResults(_ results: [(call: LiveVoiceToolCall, output: String)]) -> String {
        let responses = results.map { result -> [String: Any] in
            let object = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8))) as? [String: Any]
            return ["id": result.call.id, "name": result.call.name, "response": object ?? ["result": result.output]]
        }
        return json(["toolResponse": ["functionResponses": responses]])
    }

    static func geminiEvents(_ message: Data) -> [LiveVoiceEvent] {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any] else {
            return []
        }
        var events: [LiveVoiceEvent] = []
        if object["setupComplete"] != nil {
            events.append(.ready)
        }
        if let update = object["sessionResumptionUpdate"] as? [String: Any], let handle = update["newHandle"] as? String, !handle.isEmpty, update["resumable"] as? Bool != false {
            events.append(.resumeHandle(handle))
        }
        if let activity = object["voiceActivity"] as? [String: Any], activity["type"] as? String == "ACTIVITY_END" {
            events.append(.userSpeechEnded)
        }
        if object["goAway"] != nil {
            events.append(.goingAway)
        }
        if let call = object["toolCall"] as? [String: Any], let functions = call["functionCalls"] as? [[String: Any]] {
            let calls = functions.compactMap { function -> LiveVoiceToolCall? in
                guard let name = function["name"] as? String else { return nil }
                return LiveVoiceToolCall(id: function["id"] as? String ?? "", name: name, arguments: json(function["args"] as? [String: Any] ?? [:]))
            }
            if !calls.isEmpty {
                events.append(.toolCalls(calls))
            }
        }
        if let content = object["serverContent"] as? [String: Any] {
            if content["interrupted"] as? Bool == true {
                events.append(.interrupted)
            }
            if let text = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                events.append(.userText(text, id: nil, replaces: false))
            }
            if let text = (content["outputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
                events.append(.modelText(text))
            }
            for part in (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] {
                if let data = (part["inlineData"] as? [String: Any])?["data"] as? String, let pcm = Data(base64Encoded: data), !pcm.isEmpty {
                    events.append(.audio(pcm, item: nil))
                }
            }
            if content["turnComplete"] as? Bool == true {
                events.append(.turnComplete)
            }
        }
        return events
    }

    // MARK: OpenAI Realtime

    static func openAIURL(model: String) -> URL {
        var components = URLComponents(string: "wss://api.openai.com/v1/realtime")!
        components.queryItems = [URLQueryItem(name: "model", value: model)]
        return components.url!
    }

    /// Azure (Microsoft Foundry), the GA API: `wss://<host>/openai/v1/realtime?model=<deployment>`.
    /// `endpoint`: the resource's address as Azure shows it (https://<name>.openai.azure.com);
    /// a path after the host is dropped. Throws on an address that is not one.
    static func azureURL(endpoint: String, deployment: String) throws -> URL {
        let given = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: given), let scheme = parts.scheme?.lowercased(), ["https", "wss"].contains(scheme), let host = parts.host, !host.isEmpty else {
            throw VideoDigestError.configuration("The Azure endpoint must be the resource's address, such as https://name.openai.azure.com, not “\(given)”.")
        }
        var components = URLComponents()
        components.scheme = "wss"
        components.host = host
        components.port = parts.port
        components.path = "/openai/v1/realtime"
        components.queryItems = [URLQueryItem(name: "model", value: deployment)]
        guard let url = components.url else {
            throw VideoDigestError.configuration("The Azure endpoint “\(given)” cannot be used.")
        }
        return url
    }

    static func openAISetup(instruction: String, tools: [LiveVoiceTool], transcriptionModel: String, noiseReduction: LiveVoiceNoiseReduction? = nil, textOnly: Bool = false, voice: String? = nil, pace: LiveVoicePace? = nil) -> String {
        let format: [String: Any] = ["type": "audio/pcm", "rate": LiveVoice.sampleRate]
        var input: [String: Any] = ["format": format, "turn_detection": ["type": "semantic_vad"], "transcription": ["model": transcriptionModel]]
        if let noiseReduction {
            // Filters the microphone before the service's voice detection (fewer false starts).
            input["noise_reduction"] = ["type": noiseReduction.rawValue]
        }
        // The voice and the speed are sent only when chosen: the model's own otherwise.
        var output: [String: Any] = ["format": format]
        if let voice, !voice.isEmpty {
            output["voice"] = voice
        }
        if let pace {
            output["speed"] = pace.speed
        }
        let session: [String: Any] = [
            "type": "realtime",
            // Text only: the answers come as text, nothing is spoken (FR-101).
            "output_modalities": [textOnly ? "text" : "audio"],
            "instructions": instruction,
            "tools": tools.map { ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.schema] as [String: Any] },
            "tool_choice": "auto",
            "audio": [
                "input": input,
                "output": output
            ]
        ]
        return json(["type": "session.update", "session": session])
    }

    static func openAIAudio(_ pcm: Data) -> String {
        json(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
    }

    /// A typed message, then the request to answer it.
    static func openAIText(_ text: String) -> [String] {
        [json(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]]),
         json(["type": "response.create"])]
    }

    /// One message per result, then the request to go on.
    static func openAIToolResults(_ results: [(call: LiveVoiceToolCall, output: String)]) -> [String] {
        results.map { json(["type": "conversation.item.create", "item": ["type": "function_call_output", "call_id": $0.call.id, "output": $0.output]]) }
            + [json(["type": "response.create"])]
    }

    /// Tells the model how much of its answer the user heard before cutting it off.
    static func openAITruncate(item: String, playedMilliseconds: Int) -> String {
        json(["type": "conversation.item.truncate", "item_id": item, "content_index": 0, "audio_end_ms": max(0, playedMilliseconds)])
    }

    static func openAIEvents(_ message: Data) -> [LiveVoiceEvent] {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any], let type = object["type"] as? String else {
            return []
        }
        switch type {
        case "session.updated":
            return [.ready]
        case "input_audio_buffer.speech_started":
            return [.userSpeechStarted]
        case "input_audio_buffer.speech_stopped":
            return [.userSpeechEnded]
        case "input_audio_buffer.committed":
            return (object["item_id"] as? String).map { [.userTurn(id: $0)] } ?? []
        case "conversation.item.input_audio_transcription.delta":
            guard let text = object["delta"] as? String, !text.isEmpty else { return [] }
            return [.userText(text, id: object["item_id"] as? String, replaces: false)]
        case "conversation.item.input_audio_transcription.completed":
            guard let text = object["transcript"] as? String else { return [] }
            return [.userText(text, id: object["item_id"] as? String, replaces: true)]
        case "response.output_audio_transcript.delta", "response.output_text.delta":
            guard let text = object["delta"] as? String, !text.isEmpty else { return [] }
            return [.modelText(text)]
        case "response.output_audio.delta":
            guard let data = object["delta"] as? String, let pcm = Data(base64Encoded: data), !pcm.isEmpty else { return [] }
            return [.audio(pcm, item: object["item_id"] as? String)]
        case "response.done":
            let response = object["response"] as? [String: Any]
            let calls = (response?["output"] as? [[String: Any]] ?? []).compactMap { item -> LiveVoiceToolCall? in
                guard item["type"] as? String == "function_call", let name = item["name"] as? String, let id = item["call_id"] as? String else { return nil }
                return LiveVoiceToolCall(id: id, name: name, arguments: item["arguments"] as? String ?? "{}")
            }
            // With tool calls the answer goes on after their results.
            return calls.isEmpty ? [.turnComplete] : [.toolCalls(calls)]
        case "error":
            let message = (object["error"] as? [String: Any])?["message"] as? String ?? "unknown error"
            return [.failure(message)]
        default:
            return []
        }
    }
}

/// OpenAI GPT-Live's messages (FR-110), as the service sent them on
/// 2026-12-06. The voice model has no tools of its own: it hands a request
/// to a second model (the backend, through the Responses API), which has
/// the whole instruction and the tools; the app runs the tools.
extension LiveVoiceWire {
    static let liveURL = URL(string: "wss://api.openai.com/v1/live/sessions")!

    /// The most of an instruction given to the voice model, in UTF-8 bytes
    /// (it takes 16,384 tokens; Greek is two bytes a letter).
    static let liveInstructionBytes = 24_000

    /// What the voice model is told: the rules of the conversation, not
    /// its material (a transcript, a description), which the backend has.
    static func liveInstruction(_ instruction: String, pace: LiveVoicePace?) -> String {
        var rules: [Substring] = []
        for line in instruction.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == "TRANSCRIPT" || line == "DESCRIPTION" {
                break
            }
            rules.append(line)
        }
        var kept = rules.joined(separator: "\n")
        while kept.utf8.count > liveInstructionBytes {
            kept = String(kept.dropLast(max(1, (kept.utf8.count - liveInstructionBytes) / 2)))
        }
        let lines = [
            "You are the voice of this conversation: you listen to the user and speak to them.",
            "A second model, the backend, has everything this conversation is about (transcripts, lists, pages) and all the tools named below. You have neither. For every question about that material, and for every search, lookup or action, hand the request to the backend and then say what it found; never answer such a question from your own memory.",
            "Small talk, greetings and questions about what you just said you answer yourself.",
            "The rules below were written for the conversation as a whole; follow those about how to speak."
        ]
        return paced((lines + ["", kept]).joined(separator: "\n"), pace)
    }

    /// What the backend is told before the whole instruction.
    static func liveBackendInstruction(_ instruction: String) -> String {
        [
            "You work behind a voice model in a spoken conversation. It hands you what the user asked; what you answer is said aloud by it.",
            "Answer with the facts it needs, short and plain: no markdown, no lists of more than a few items, no addresses read out unless asked.",
            "The instruction of the conversation follows; where it tells you to say something, write it for the voice model to say.",
            "",
            instruction
        ].joined(separator: "\n")
    }

    static func liveSetup(model: String, backendModel: String, instruction: String, tools: [LiveVoiceTool], voice: String?, pace: LiveVoicePace?) -> String {
        var audio: [String: Any] = ["format": ["type": "audio/pcm", "rate": LiveVoice.sampleRate]]
        if let voice, !voice.isEmpty {
            audio["output"] = ["voice": voice]
        }
        let backend: [String: Any] = [
            "model": backendModel,
            "instructions": liveBackendInstruction(instruction),
            "tools": tools.map { ["type": "function", "name": $0.name, "description": $0.description, "parameters": $0.schema] as [String: Any] },
            "tool_choice": "auto",
            // One call at a time: every result must be back before the backend goes on.
            "parallel_tool_calls": false
        ]
        let session: [String: Any] = [
            "model": model,
            "instructions": liveInstruction(instruction, pace: pace),
            "audio": audio,
            "delegation": ["type": "responses", "responses": backend]
        ]
        return json(["type": "session.start", "session": session])
    }

    static func liveAudio(_ pcm: Data) -> String {
        json(["type": "session.input_audio.append", "audio": pcm.base64EncodedString()])
    }

    /// GPT-Live takes no written message from the user: it is told what
    /// they typed and asked to answer aloud (the service's own advice).
    static func liveText(_ text: String) -> String {
        json(["type": "session.thinking.append", "delegation_id": NSNull(), "content": "The user typed this instead of saying it: \"\(text)\". Reply aloud now."])
    }

    /// A result for each call, then the request for the backend to go on.
    static func liveToolResults(_ results: [(call: LiveVoiceToolCall, output: String)]) -> [String] {
        results.map { json(["type": "response.item.create", "item": ["type": "function_call_output", "call_id": $0.call.id, "output": $0.output]]) }
            + [json(["type": "response.create"])]
    }

    static let liveClose = json(["type": "session.close"])
}

/// Reads GPT-Live's messages. The service sends sound all the time, as
/// exact silence between the model's sentences, and never says that an
/// answer is over: the silence is dropped after `quietKept`, and the
/// answer is then taken as complete.
struct LiveVoiceLiveReader {
    /// A piece of sound whose loudest sample is below this is silence
    /// (measured: 0 between answers, up to 80 as an answer fades).
    static let silencePeak = 150
    /// How much silence after speech is still played, so that the pauses
    /// inside an answer stay as they were spoken.
    static let quietKept = 0.7

    private var spoke = false
    private var quiet = 0.0
    /// The backend's function calls of the response in progress.
    private var calls: [LiveVoiceToolCall] = []

    static func peak(_ pcm: Data) -> Int {
        pcm.withUnsafeBytes { raw in
            var loudest = 0
            for sample in raw.bindMemory(to: Int16.self) {
                loudest = max(loudest, abs(Int(Int16(littleEndian: sample))))
            }
            return loudest
        }
    }

    mutating func events(_ message: Data) -> [LiveVoiceEvent] {
        guard let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any], let type = object["type"] as? String else {
            return []
        }
        switch type {
        case "session.started":
            return [.ready]
        case "session.output_audio.delta":
            guard let data = object["delta"] as? String, let pcm = Data(base64Encoded: data), !pcm.isEmpty else { return [] }
            if Self.peak(pcm) >= Self.silencePeak {
                spoke = true
                quiet = 0
                return [.audio(pcm, item: nil)]
            }
            guard spoke else { return [] }
            quiet += Double(pcm.count / 2) / Double(LiveVoice.sampleRate)
            if quiet <= Self.quietKept {
                return [.audio(pcm, item: nil)]
            }
            spoke = false
            // With a tool running the answer goes on after its result.
            return calls.isEmpty ? [.turnComplete] : []
        case "session.input_transcript.delta":
            guard let text = object["delta"] as? String, !text.isEmpty else { return [] }
            return [.userText(text, id: nil, replaces: false)]
        case "session.output_transcript.delta":
            guard let text = object["delta"] as? String, !text.isEmpty else { return [] }
            return [.modelText(text)]
        case "response.event":
            guard let event = object["event"] as? [String: Any], let kind = event["type"] as? String else { return [] }
            switch kind {
            case "response.created":
                calls = []
                return []
            case "response.output_item.done":
                if let item = event["item"] as? [String: Any], item["type"] as? String == "function_call", let name = item["name"] as? String, let id = item["call_id"] as? String {
                    calls.append(LiveVoiceToolCall(id: id, name: name, arguments: item["arguments"] as? String ?? "{}"))
                }
                return []
            case "response.completed", "response.incomplete":
                // All the calls of a response together: the backend goes on
                // only when every one of them has its result.
                defer { calls = [] }
                return calls.isEmpty ? [] : [.toolCalls(calls)]
            case "response.failed", "error":
                calls = []
                let message = ((event["response"] as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? (event["message"] as? String) ?? "The backend model failed."
                return [.failure(message)]
            default:
                return []
            }
        case "error":
            let message = (object["error"] as? [String: Any])?["message"] as? String ?? "unknown error"
            return [.failure(message)]
        default:
            return []
        }
    }
}

/// One connection to a model. Events come as a stream that ends with
/// `.closed`; what is sent goes out in order.
public final class LiveVoiceSession: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var provider: LiveVoiceProvider
        public var model: String
        public var apiKey: String
        /// OpenAI: the model that writes down what the user said (Azure: its deployment).
        public var transcriptionModel: String?
        /// Azure: the resource's address (`model` is then the deployment's name).
        public var endpoint: String?
        public var instruction: String
        public var tools: [LiveVoiceTool]
        /// Gemini: continues an earlier connection's conversation.
        public var resumeHandle: String?
        /// OpenAI: the service's noise filter for this kind of microphone (none when nil).
        public var noiseReduction: LiveVoiceNoiseReduction?
        /// A written conversation: OpenAI answers in text alone. Gemini's
        /// live models only speak; their words are read from the transcript.
        public var textOnly: Bool
        /// Gemini: the preset voice's id and the language it speaks (the service's own when nil).
        public var voice: String?
        public var voiceLanguage: String?
        /// How fast the model speaks (its own pace when nil).
        public var pace: LiveVoicePace?
        /// GPT-Live: the model that thinks and calls the tools behind the voice.
        public var backendModel: String?

        public init(provider: LiveVoiceProvider, model: String, apiKey: String, transcriptionModel: String?, endpoint: String? = nil, instruction: String, tools: [LiveVoiceTool], resumeHandle: String? = nil, noiseReduction: LiveVoiceNoiseReduction? = nil, textOnly: Bool = false, voice: String? = nil, voiceLanguage: String? = nil, pace: LiveVoicePace? = nil, backendModel: String? = nil) {
            self.voice = voice
            self.voiceLanguage = voiceLanguage
            self.pace = pace
            self.backendModel = backendModel
            self.noiseReduction = noiseReduction
            self.textOnly = textOnly
            self.provider = provider
            self.model = model
            self.apiKey = apiKey
            self.transcriptionModel = transcriptionModel
            self.endpoint = endpoint
            self.instruction = instruction
            self.tools = tools
            self.resumeHandle = resumeHandle
        }
    }

    private let configuration: Configuration
    private let task: URLSessionWebSocketTask
    /// Why the connection cannot be made (a wrong address): said instead of connecting.
    private let unusable: String?
    private let outgoing: AsyncStream<String>.Continuation
    private let outgoingStream: AsyncStream<String>
    private let lock = NSLock()
    private var ready = false
    private var closed = false

    public init(_ configuration: Configuration, urlSession: URLSession = .shared) {
        self.configuration = configuration
        var request: URLRequest
        var unusable: String?
        switch configuration.provider {
        case .gemini:
            request = URLRequest(url: LiveVoiceWire.geminiURL)
            request.setValue(configuration.apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .openai:
            request = URLRequest(url: LiveVoiceWire.openAIURL(model: configuration.model))
            request.setValue("Bearer " + configuration.apiKey, forHTTPHeaderField: "Authorization")
        case .azure:
            do {
                request = URLRequest(url: try LiveVoiceWire.azureURL(endpoint: configuration.endpoint ?? "", deployment: configuration.model))
            } catch {
                request = URLRequest(url: URL(string: "wss://invalid.invalid")!)
                unusable = error.localizedDescription
            }
            request.setValue(configuration.apiKey, forHTTPHeaderField: "api-key")
        case .openaiLive:
            request = URLRequest(url: LiveVoiceWire.liveURL)
            request.setValue("Bearer " + configuration.apiKey, forHTTPHeaderField: "Authorization")
        }
        self.unusable = unusable
        task = urlSession.webSocketTask(with: request)
        // An answer's audio comes in pieces well under this; the default (1 MB) is close.
        task.maximumMessageSize = 16 * 1024 * 1024
        (outgoingStream, outgoing) = AsyncStream<String>.makeStream()
    }

    /// Connects and gives the events. Audio sent before `.ready` is dropped.
    public func events() -> AsyncStream<LiveVoiceEvent> {
        let (stream, continuation) = AsyncStream<LiveVoiceEvent>.makeStream()
        if let unusable {
            lock.withLock { closed = true }
            outgoing.finish()
            continuation.yield(.closed(unusable))
            continuation.finish()
            return stream
        }
        task.resume()
        switch configuration.provider {
        case .gemini:
            outgoing.yield(LiveVoiceWire.geminiSetup(model: configuration.model, instruction: configuration.instruction, tools: configuration.tools, resumeHandle: configuration.resumeHandle, voice: configuration.voice, voiceLanguage: configuration.voiceLanguage, pace: configuration.pace))
        case .openai, .azure:
            outgoing.yield(LiveVoiceWire.openAISetup(instruction: configuration.instruction, tools: configuration.tools, transcriptionModel: configuration.transcriptionModel ?? "", noiseReduction: configuration.noiseReduction, textOnly: configuration.textOnly, voice: configuration.voice, pace: configuration.pace))
        case .openaiLive:
            outgoing.yield(LiveVoiceWire.liveSetup(model: configuration.model, backendModel: configuration.backendModel ?? "", instruction: configuration.instruction, tools: configuration.tools, voice: configuration.voice, pace: configuration.pace))
        }
        let task = self.task
        let outgoingStream = self.outgoingStream
        Task {
            for await message in outgoingStream {
                do {
                    try await task.send(.string(message))
                } catch {
                    // A connection that died unnoticed (the app was suspended):
                    // closing it makes the reading end too, so the loss is told.
                    task.cancel(with: .abnormalClosure, reason: nil)
                    break
                }
            }
        }
        Task { [self] in
            var reason = "The connection closed."
            var live = LiveVoiceLiveReader()
            while true {
                do {
                    let message = try await task.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    let events: [LiveVoiceEvent]
                    switch configuration.provider.wire {
                    case .gemini: events = LiveVoiceWire.geminiEvents(data)
                    case .realtime: events = LiveVoiceWire.openAIEvents(data)
                    case .live: events = live.events(data)
                    }
                    for event in events {
                        if event == .ready {
                            lock.withLock { ready = true }
                        }
                        continuation.yield(event)
                    }
                } catch {
                    let wasClosed = lock.withLock { closed }
                    if !wasClosed {
                        let text = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        reason = text.isEmpty ? Self.refused(task.response as? HTTPURLResponse, provider: configuration.provider) ?? error.localizedDescription : text
                    }
                    break
                }
            }
            lock.withLock { closed = true }
            outgoing.finish()
            continuation.yield(.closed(reason))
            continuation.finish()
        }
        return stream
    }

    /// The service turned the connection down: what its answer means.
    static func refused(_ response: HTTPURLResponse?, provider: LiveVoiceProvider) -> String? {
        guard let status = response?.statusCode, status >= 400 else {
            return nil
        }
        switch status {
        case 401, 403: return "\(provider.title) refused the key (HTTP \(status))."
        case 404: return provider == .azure
            ? "Azure found no realtime deployment of that name at that endpoint (HTTP 404)."
            : "\(provider.title) does not know that model (HTTP 404)."
        default: return "\(provider.title) refused the connection (HTTP \(status))."
        }
    }

    /// Microphone audio (PCM16 mono at `LiveVoice.sampleRate`).
    public func send(audio pcm: Data) {
        guard lock.withLock({ ready && !closed }), !pcm.isEmpty else {
            return
        }
        switch configuration.provider.wire {
        case .gemini: outgoing.yield(LiveVoiceWire.geminiAudio(pcm))
        case .realtime: outgoing.yield(LiveVoiceWire.openAIAudio(pcm))
        case .live: outgoing.yield(LiveVoiceWire.liveAudio(pcm))
        }
    }

    /// A typed message from the user.
    public func send(text: String) {
        guard lock.withLock({ ready && !closed }), !text.isEmpty else {
            return
        }
        switch configuration.provider {
        case .gemini:
            outgoing.yield(LiveVoiceWire.geminiText(text))
        case .openai, .azure:
            LiveVoiceWire.openAIText(text).forEach { outgoing.yield($0) }
        case .openaiLive:
            outgoing.yield(LiveVoiceWire.liveText(text))
        }
    }

    public func send(toolResults results: [(call: LiveVoiceToolCall, output: String)]) {
        switch configuration.provider {
        case .gemini:
            outgoing.yield(LiveVoiceWire.geminiToolResults(results))
        case .openai, .azure:
            LiveVoiceWire.openAIToolResults(results).forEach { outgoing.yield($0) }
        case .openaiLive:
            LiveVoiceWire.liveToolResults(results).forEach { outgoing.yield($0) }
        }
    }

    /// OpenAI over a WebSocket: the app plays the audio, so it says how much
    /// of an interrupted answer was heard. Nothing to do for Gemini.
    public func interrupted(item: String, playedMilliseconds: Int) {
        // GPT-Live keeps the time of its own speech; Gemini too.
        guard configuration.provider.wire == .realtime else {
            return
        }
        outgoing.yield(LiveVoiceWire.openAITruncate(item: item, playedMilliseconds: playedMilliseconds))
    }

    /// The connection is lost without being asked to close (for trials of
    /// what follows a loss).
    func lose() {
        task.cancel(with: .abnormalClosure, reason: nil)
    }

    /// Asks the service for a sign of life; with none in `seconds` the
    /// connection is taken as lost (a suspended app's connection can die
    /// without a word).
    public func check(seconds: Double = 5) {
        guard lock.withLock({ !closed }) else {
            return
        }
        let answered = Answered()
        let task = self.task
        task.sendPing { error in
            if error == nil {
                answered.set()
            } else {
                task.cancel(with: .abnormalClosure, reason: nil)
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !answered.value {
                task.cancel(with: .abnormalClosure, reason: nil)
            }
        }
    }

    private final class Answered: @unchecked Sendable {
        private let lock = NSLock()
        private var answered = false
        var value: Bool { lock.withLock { answered } }
        func set() { lock.withLock { answered = true } }
    }

    public func close() {
        lock.withLock { closed = true }
        outgoing.finish()
        task.cancel(with: .normalClosure, reason: nil)
    }
}
