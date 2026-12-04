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

    public var title: String {
        switch self {
        case .gemini: return "Gemini Live"
        case .openai: return "OpenAI Realtime"
        case .azure: return "Azure OpenAI Realtime"
        }
    }

    /// For a narrow picker (the iPhone's).
    public var shortTitle: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "OpenAI"
        case .azure: return "Azure"
        }
    }

    /// Speaks OpenAI's realtime messages (OpenAI and Azure do; Gemini has its own).
    public var speaksOpenAI: Bool {
        self != .gemini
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

    // MARK: Gemini Live

    static let geminiURL = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!

    static func geminiSetup(model: String, instruction: String, tools: [LiveVoiceTool], resumeHandle: String?) -> String {
        var setup: [String: Any] = [
            "model": model.hasPrefix("models/") ? model : "models/" + model,
            "generationConfig": ["responseModalities": ["AUDIO"]],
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

    static func openAISetup(instruction: String, tools: [LiveVoiceTool], transcriptionModel: String, noiseReduction: LiveVoiceNoiseReduction? = nil, textOnly: Bool = false) -> String {
        let format: [String: Any] = ["type": "audio/pcm", "rate": LiveVoice.sampleRate]
        var input: [String: Any] = ["format": format, "turn_detection": ["type": "semantic_vad"], "transcription": ["model": transcriptionModel]]
        if let noiseReduction {
            // Filters the microphone before the service's voice detection (fewer false starts).
            input["noise_reduction"] = ["type": noiseReduction.rawValue]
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
                "output": ["format": format]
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

        public init(provider: LiveVoiceProvider, model: String, apiKey: String, transcriptionModel: String?, endpoint: String? = nil, instruction: String, tools: [LiveVoiceTool], resumeHandle: String? = nil, noiseReduction: LiveVoiceNoiseReduction? = nil, textOnly: Bool = false) {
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
            outgoing.yield(LiveVoiceWire.geminiSetup(model: configuration.model, instruction: configuration.instruction, tools: configuration.tools, resumeHandle: configuration.resumeHandle))
        case .openai, .azure:
            outgoing.yield(LiveVoiceWire.openAISetup(instruction: configuration.instruction, tools: configuration.tools, transcriptionModel: configuration.transcriptionModel ?? "", noiseReduction: configuration.noiseReduction, textOnly: configuration.textOnly))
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
            while true {
                do {
                    let message = try await task.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    let events = configuration.provider.speaksOpenAI ? LiveVoiceWire.openAIEvents(data) : LiveVoiceWire.geminiEvents(data)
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
        outgoing.yield(configuration.provider.speaksOpenAI ? LiveVoiceWire.openAIAudio(pcm) : LiveVoiceWire.geminiAudio(pcm))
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
        }
    }

    public func send(toolResults results: [(call: LiveVoiceToolCall, output: String)]) {
        switch configuration.provider {
        case .gemini:
            outgoing.yield(LiveVoiceWire.geminiToolResults(results))
        case .openai, .azure:
            LiveVoiceWire.openAIToolResults(results).forEach { outgoing.yield($0) }
        }
    }

    /// OpenAI over a WebSocket: the app plays the audio, so it says how much
    /// of an interrupted answer was heard. Nothing to do for Gemini.
    public func interrupted(item: String, playedMilliseconds: Int) {
        guard configuration.provider.speaksOpenAI else {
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
