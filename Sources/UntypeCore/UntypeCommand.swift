#if os(macOS)
import Foundation

public struct UntypeCommand {
    public static let version = "0.1.0"

    private let stdout: TextOutput
    private let stderr: TextOutput
    private let stdoutIsTTY: Bool
    private let resolverFactory: () -> ConfigResolver
    private let runtimeFactory: (
        _ config: ResolvedConfig,
        _ stdout: TextOutput,
        _ stderr: TextOutput,
        _ stdoutIsTTY: Bool
    ) throws -> UntypeRuntimeSession
    private let waitForShutdown: () async -> String
    private let uiLauncher: () async throws -> Int32

    public init(
        stdout: TextOutput,
        stderr: TextOutput,
        stdoutIsTTY: Bool = false,
        resolverFactory: @escaping () -> ConfigResolver = { ConfigResolver() },
        runtimeFactory: @escaping (
            _ config: ResolvedConfig,
            _ stdout: TextOutput,
            _ stderr: TextOutput,
            _ stdoutIsTTY: Bool
        ) throws -> UntypeRuntimeSession = UntypeRuntimeFactory.make,
        waitForShutdown: @escaping () async -> String = SignalShutdownWaiter.waitForTerminationSignal,
        uiLauncher: @escaping () async throws -> Int32 = {
            try await NativeUntypeUILauncher.launch()
        }
    ) {
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutIsTTY = stdoutIsTTY
        self.resolverFactory = resolverFactory
        self.runtimeFactory = runtimeFactory
        self.waitForShutdown = waitForShutdown
        self.uiLauncher = uiLauncher
    }

    public func run(_ argv: [String]) async -> Int32 {
        if argv.contains("--help") || argv.contains("-h") {
            stdout.write(Self.helpText)
            return ExitCode.success.rawValue
        }
        if argv.contains("--version") || argv.contains("-V") {
            stdout.write("\(Self.version)\n")
            return ExitCode.success.rawValue
        }
        #if os(macOS)
        if argv.first == "video-digest" {
            return await videoDigest(Array(argv.dropFirst()))
        }
        if argv.first == "video-talk" {
            return await videoTalk(Array(argv.dropFirst()))
        }
        if argv.first == "video-agent" {
            return await videoAgent(Array(argv.dropFirst()))
        }
        if argv.first == "video-channels" {
            return await videoChannels(Array(argv.dropFirst()))
        }
        #endif
        if argv.first == "ui" {
            do {
                return try await uiLauncher()
            } catch let error as UntypeError {
                return fail(error)
            } catch {
                stderr.write("unknown: \(error.localizedDescription)\n")
                return ExitCode.unknown.rawValue
            }
        }

        do {
            let config = try resolverFactory().resolve(argv: argv)
            for warning in config.warnings {
                stderr.write("\(warning)\n")
            }
            let runtime = try runtimeFactory(config, stdout, stderr, stdoutIsTTY)
            try await runtime.start()
            let shutdownReason = await waitForShutdown()
            await runtime.stop(reason: shutdownReason, submitPending: true)
            if let failure = runtime.recordedFailure() {
                if let failure = failure as? UntypeError {
                    return fail(failure)
                }
                stderr.write("unknown: \(failure.localizedDescription)\n")
                return ExitCode.unknown.rawValue
            }
            return ExitCode.success.rawValue
        } catch let error as UntypeError {
            return fail(error)
        } catch {
            stderr.write("unknown: \(error.localizedDescription)\n")
            return ExitCode.unknown.rawValue
        }
    }

    private func fail(_ error: UntypeError) -> Int32 {
        stderr.write("\(error.diagnosticLine)\n")
        return error.exitCode.rawValue
    }

    public static let helpText = """
    Usage: untype [options]
           untype ui

    Stream microphone audio to a realtime STT provider and print transcripts to stdout.

    Commands:
      ui                                      Open the native macOS monitoring UI.

    Options:
      -h, --help                              Show this help message and exit.
      -V, --version                           Print the untype version and exit.
      --api-key <value>                       Soniox API key. Env: SONIOX_API_KEY.
      --api-key-expires-at <YYYY-MM-DD>       Reminder date for SONIOX_API_KEY renewal. Env: SONIOX_API_KEY_EXPIRES_AT.
      --stt-provider <soniox|elevenlabs|google>
                                              Realtime transcription provider. Env: UNTYPE_STT_PROVIDER.
      --elevenlabs-api-key <value>            ElevenLabs API key. Env: ELEVENLABS_API_KEY.
      --elevenlabs-api-key-expires-at <date>  Reminder date for ELEVENLABS_API_KEY renewal. Env: ELEVENLABS_API_KEY_EXPIRES_AT.
      --google-api-key <value>                Google Gemini API key for speech-to-text. Env: GOOGLE_API_KEY.
      --google-api-key-expires-at <date>      Reminder date for GOOGLE_API_KEY renewal. Env: GOOGLE_API_KEY_EXPIRES_AT.
      --model <name>                          STT provider realtime model. Env: UNTYPE_MODEL.
      --endpoint <wss-url>                    STT provider WebSocket endpoint. Env: UNTYPE_ENDPOINT.
      --language <code>                       Language hint or 'auto'. Env: UNTYPE_LANGUAGES.
      --sample-rate <hz>                      PCM sample rate. Env: UNTYPE_SAMPLE_RATE.
      --quick-close                           Submit latest push-to-talk partial immediately on release. Env: UNTYPE_QUICK_CLOSE.
      --no-quick-close                        Disable Quick Close and wait for provider finalization.
      --release-latency-log                   Append push-to-talk release timing JSONL records. Env: UNTYPE_RELEASE_LATENCY_LOG.
      --no-release-latency-log                Disable push-to-talk release timing logging.
      --release-latency-log-path <path>       JSONL latency log path. Env: UNTYPE_RELEASE_LATENCY_LOG_PATH.
      --endpoint-detection                    Enable provider endpoint/VAD detection. Env: UNTYPE_ENABLE_ENDPOINT_DETECTION.
      --no-endpoint-detection                 Disable provider endpoint/VAD detection.
      --output-mode <mode>                    overwrite, append, or final-only. Env: UNTYPE_OUTPUT_MODE.
      --guard-phrase <phrase>                 Phrase that closes the current turn. Env: UNTYPE_GUARD_PHRASE.
      --interaction-mode <mode>               dictation, agent-protocol, or hybrid. Env: UNTYPE_INTERACTION_MODE.
      --voice-commands                        Recognise spoken commands and markers. Default: on. Env: UNTYPE_VOICE_COMMANDS.
      --no-voice-commands                     Ignore spoken commands: everything spoken is dictated text.
      --command-phrase <phrase>               Spoken marker for state commands. Env: UNTYPE_COMMAND_PHRASE.
      --section-end-phrase <phrase>           Spoken marker that submits the current section. Env: UNTYPE_SECTION_END_PHRASE.
      --section-cancel-phrase <phrase>        Spoken marker that cancels the current section. Env: UNTYPE_SECTION_CANCEL_PHRASE.
      --literal-next-phrase <phrase>          Treat the next marker as literal dictation. Env: UNTYPE_LITERAL_NEXT_PHRASE.
      --refine-default <on|off>               Initial protocol refine operator state. Env: UNTYPE_REFINE_DEFAULT.
      --translate-default <on|off>            Initial protocol translate operator state. Env: UNTYPE_TRANSLATE_DEFAULT.
      --translation-policy <policy>           opposite, to-en, or to-el. Env: UNTYPE_TRANSLATION_POLICY.
      --clipboard-default <on|off>            Initial protocol clipboard operator state. Env: UNTYPE_CLIPBOARD_DEFAULT.
      --input-default <on|off>                Initial protocol focused-input operator state. Env: UNTYPE_INPUT_DEFAULT.
      --followup-default <on|off>             Initial follow-up operator state: Ask also sends the conversation so far. Env: UNTYPE_FOLLOWUP_DEFAULT.
      --selection-default <on|off>            Initial selection operator state: include the text selected in the active app (native UI). Env: UNTYPE_SELECTION_DEFAULT.
      --alternative-default <on|off>          Initial alternative operator state: refine, translate and Ask use the alternative LLM. Env: UNTYPE_ALTERNATIVE_DEFAULT.
      --screenshot-default <on|off>           Initial screenshot operator state: a screenshot of the active app's window goes with the request and is copied to the clipboard (native UI; needs a vision model and Screen Recording permission). Env: UNTYPE_SCREENSHOT_DEFAULT.
      --windowtext-default <on|off>           Initial window text operator state: the text of the active app's window, also what is scrolled out of view, goes with the request as reference (native UI; needs Accessibility permission). Env: UNTYPE_WINDOWTEXT_DEFAULT.
      --ask-max-output-tokens <n>             Output cap for Ask answers (separate from --llm-max-output-tokens). Default: 8000. Env: UNTYPE_ASK_MAX_OUTPUT_TOKENS.
      --ask-default <on|off>                  Initial protocol ask operator state: the dictated text is a request to the LLM and its answer is the output. Env: UNTYPE_ASK_DEFAULT.
      --protocol-output <path>                JSONL path required for hybrid mode. Env: UNTYPE_PROTOCOL_OUTPUT.
      --refine, --no-refine                   Enable or disable LLM refinement. Env: UNTYPE_REFINE.
      --llm-streaming                         Stream LLM response tokens for progressive rendering (azure-openai/google only; inert otherwise). Default: off. Env: UNTYPE_LLM_STREAMING.
      --no-llm-streaming                      Disable LLM response-token streaming (one-shot path).
      --llm-provider <name>                   azure-openai, openai, anthropic, google, azure-ai-inference, ollama, litellm, or openai-compat. Env: UNTYPE_LLM_PROVIDER.
      --llm-model <name>                      LLM model/deployment name. Env: UNTYPE_LLM_MODEL.
      --alt-llm-provider <provider>           Alternative LLM provider (Alternative operator). Env: UNTYPE_ALT_LLM_PROVIDER.
      --alt-llm-model <name>                  Alternative LLM model (azure-openai: deployment name); required with --alt-llm-provider. Env: UNTYPE_ALT_LLM_MODEL.
      --alt2-llm-provider <provider>          Second alternative LLM provider (offered by the Push-to-Act pop-up). Env: UNTYPE_ALT2_LLM_PROVIDER.
      --alt2-llm-model <name>                 Second alternative LLM model; required with --alt2-llm-provider. Env: UNTYPE_ALT2_LLM_MODEL.
      --llm-max-output-tokens <n>             Cap LLM output tokens (max_completion_tokens / maxOutputTokens). Omitted when unset. Env: UNTYPE_LLM_MAX_OUTPUT_TOKENS.
      --llm-reasoning-effort <level>          none, minimal, low, medium, or high for reasoning-capable models. Omitted when unset; non-none levels drop the temperature parameter. Env: UNTYPE_LLM_REASONING_EFFORT.
      -v, --verbose                           Emit diagnostic logs to stderr. Env: UNTYPE_VERBOSE.

    Configuration sources, highest priority first:
      1. CLI flag
      2. <cwd>/.env
      3. ~/.tool-agents/untype/.env
      4. shell environment

    Prompt files are provisioned and read at startup from:
      ~/.tool-agents/untype/prompts/

    Examples:
      $ untype --api-key sk_... --language el --language en
      $ SONIOX_API_KEY=sk_... untype --output-mode append
      $ untype --stt-provider elevenlabs --elevenlabs-api-key xi_...
      $ untype --no-refine
      $ untype ui

    """
}
#endif

#if os(macOS)
extension UntypeCommand {
    static let videoDigestUsage = """
    usage: untype video-digest <YouTube address> --llm-provider <provider> --llm-model <model> [--output digest|transcript|both] [--language <name>] [--docx]
           untype video-digest --resume <folder> [--add digest|transcript] --llm-provider <provider> --llm-model <model>

    Digests a video (plan-080): key points, how it is said, sections, quotes, the moments worth
    showing with screenshots, as <folder>/<stem>.digest.html (and .docx with --docx). The folder
    goes in UNTYPE_VIDEO_LIBRARY; yt-dlp, ffmpeg and deno come from UNTYPE_YTDLP_PATH,
    UNTYPE_FFMPEG_PATH and UNTYPE_DENO_PATH; SONIOX_API_KEY transcribes videos without captions.
    --output: the digest (default), the full transcript (every word, punctuated, in sections with notes) or both.
    --add: with --resume, also make the other output of a finished folder.
    --language: the digest's language, and that of the full transcript's titles and notes (default: the language spoken in the video).
    --captions-only: as the iPhone does it (captions only: no audio, no screenshots).

    """

    /// `untype video-digest …`: the digest from the command line.
    func videoDigest(_ argv: [String]) async -> Int32 {
        var url: String?
        var resume: String?
        var language: String?
        var docx = false
        var captionsOnly = false
        var output = VideoDigestOutput.digest
        var adding: VideoDigestOutput?
        var llmArguments = ["--refine"]
        var index = 0
        func value() -> String? {
            index += 1
            return index < argv.count ? argv[index] : nil
        }
        while index < argv.count {
            switch argv[index] {
            case "--language": language = value()
            case "--docx": docx = true
            case "--captions-only": captionsOnly = true
            case "--output", "--add":
                let flag = argv[index]
                guard let given = value().flatMap(VideoDigestOutput.init(rawValue:)) else {
                    stderr.write(Self.videoDigestUsage)
                    return ExitCode.configuration.rawValue
                }
                if flag == "--output" { output = given } else { adding = given }
            case "--resume": resume = value()
            case "--llm-provider", "--llm-model":
                let flag = argv[index]
                if let given = value() { llmArguments += [flag, given] }
            default:
                if url == nil, !argv[index].hasPrefix("--") { url = argv[index] } else {
                    stderr.write(Self.videoDigestUsage)
                    return ExitCode.configuration.rawValue
                }
            }
            index += 1
        }
        guard url != nil || resume != nil, llmArguments.contains("--llm-provider"), llmArguments.contains("--llm-model") else {
            stderr.write(Self.videoDigestUsage)
            return ExitCode.configuration.rawValue
        }
        do {
            let environment = try MeetingAssistantSettings.environment()
            let settings = try VideoDigestMacSettings.load(environment)
            let config = try ConfigResolver(requireProtocolOutputForHybrid: false).resolve(argv: llmArguments)
            let soniox = environment["SONIOX_API_KEY"].flatMap { $0.isEmpty ? nil : SonioxFileTranscriber(apiKey: $0, languageHints: []) }
            let pipeline = VideoDigestPipeline(
                media: captionsOnly ? CaptionsOnlyMediaSource() as VideoMediaSource : YtDlpMediaSource(settings: settings),
                analyzer: VideoDigestAnalyzer(llm: config.llm),
                transcriber: captionsOnly ? nil : soniox,
                device: captionsOnly ? "iphone" : "mac",
                onEvent: { line in FileHandle.standardError.write(Data("\(line)\n".utf8)) }
            )
            let progress: @Sendable (String) -> Void = { line in FileHandle.standardError.write(Data("… \(line)\n".utf8)) }
            let folder: VideoDigestFolder
            if let resume, let adding {
                folder = try await pipeline.add(adding, to: VideoDigestFolder(url: URL(fileURLWithPath: (resume as NSString).expandingTildeInPath)), docx: docx, progress: progress)
            } else if let resume {
                folder = try await pipeline.resume(VideoDigestFolder(url: URL(fileURLWithPath: (resume as NSString).expandingTildeInPath)), progress: progress)
            } else {
                try FileManager.default.createDirectory(at: settings.library, withIntermediateDirectories: true)
                folder = try await pipeline.run(VideoDigestRequest(url: url!, language: language, docx: docx, output: output), library: settings.library, progress: progress)
            }
            for page in [folder.html, folder.transcriptHTML] where FileManager.default.fileExists(atPath: page.path) {
                stdout.write("\(page.path)\n")
            }
            return ExitCode.success.rawValue
        } catch let error as UntypeError {
            return fail(error)
        } catch {
            stderr.write("video-digest: \(error.localizedDescription)\n")
            return ExitCode.unknown.rawValue
        }
    }

    static let videoTalkUsage = """
    usage: untype video-talk <video folder> [--provider gemini|openai|azure] [--continue <conversation .json>] [--llm-provider <provider> --llm-model <model>] [--audio-file <file> --seconds <n>]

    Talks about a video of the library with a speech-to-speech model that has its transcript and a web search.
    Speak after "listening"; press Return to end. The conversation is saved in the video's folder.
    Settings in ~/.tool-agents/untype/.env: UNTYPE_VIDEO_TALK_PROVIDER (or --provider), the provider's model
    (UNTYPE_VIDEO_TALK_GEMINI_MODEL with GOOGLE_API_KEY, or UNTYPE_VIDEO_TALK_OPENAI_MODEL and
    UNTYPE_VIDEO_TALK_OPENAI_TRANSCRIPTION_MODEL with OPENAI_API_KEY, or UNTYPE_VIDEO_TALK_AZURE_ENDPOINT,
    UNTYPE_VIDEO_TALK_AZURE_DEPLOYMENT, UNTYPE_VIDEO_TALK_AZURE_TRANSCRIPTION_DEPLOYMENT with UNTYPE_VIDEO_TALK_AZURE_API_KEY),
    TAVILY_API_KEY, UNTYPE_WEB_SEARCH_RESULTS, UNTYPE_WEB_SEARCH_CONTENTS, UNTYPE_WEB_SEARCH_CONTENT_CHARACTERS.
    --continue: goes on with an earlier conversation about the video (a file in its .conversations folder).
    --llm-provider, --llm-model: the text model that writes a document from the conversation when asked for one ("write a document of what we said").
    --audio-file: a recorded question (PCM16 mono, 24 kHz) in place of the microphone, for --seconds seconds; nothing is played.

    """

    /// `untype video-talk …`: the spoken conversation from the command line.
    func videoTalk(_ argv: [String]) async -> Int32 {
        var folder: String?
        var provider: LiveVoiceProvider?
        var continuing: String?
        var audioFile: String?
        var seconds: Double?
        var llmArguments = ["--refine"]
        var index = 0
        func value() -> String? {
            index += 1
            return index < argv.count ? argv[index] : nil
        }
        while index < argv.count {
            switch argv[index] {
            case "--provider":
                guard let given = value().flatMap(LiveVoiceProvider.init(rawValue:)) else {
                    stderr.write(Self.videoTalkUsage)
                    return ExitCode.configuration.rawValue
                }
                provider = given
            case "--audio-file": audioFile = value()
            case "--continue": continuing = value()
            case "--seconds": seconds = value().flatMap(Double.init)
            case "--llm-provider", "--llm-model":
                let flag = argv[index]
                if let given = value() { llmArguments += [flag, given] }
            default:
                if folder == nil, !argv[index].hasPrefix("--") { folder = argv[index] } else {
                    stderr.write(Self.videoTalkUsage)
                    return ExitCode.configuration.rawValue
                }
            }
            index += 1
        }
        guard let folder, (audioFile == nil) == (seconds == nil) else {
            stderr.write(Self.videoTalkUsage)
            return ExitCode.configuration.rawValue
        }
        do {
            let settings = try VideoConversationSettings.load(try MeetingAssistantSettings.environment(), provider: provider)
            let audio: LiveVoiceAudio
            if let audioFile {
                audio = LiveVoiceFileAudio(pcm: try Data(contentsOf: URL(fileURLWithPath: (audioFile as NSString).expandingTildeInPath)))
            } else {
                audio = LiveVoiceMacAudio()
            }
            var documents: VideoConversationDocuments?
            if llmArguments.count > 1 {
                let llm = try ConfigResolver(requireProtocolOutputForHybrid: false).resolve(argv: llmArguments).llm
                documents = VideoConversationDocuments(llm: { llm }, docx: { true }, written: { file in FileHandle.standardError.write(Data("… document: \(file.path)\n".utf8)) })
            }
            let earlier = try continuing.map { path in
                let file = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                return VideoConversationRecord.Saved(file: file, record: try VideoDigestInbox.decoder.decode(VideoConversationRecord.self, from: Data(contentsOf: file)))
            }
            let conversation = try await MainActor.run { [documents] in
                let conversation = try VideoConversation(folder: VideoDigestFolder(url: URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)), settings: settings, audio: audio, documents: documents, continuing: earlier)
                conversation.onEvent = { line in FileHandle.standardError.write(Data("… \(line)\n".utf8)) }
                return conversation
            }
            await conversation.start()
            if let seconds {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } else {
                if let audio = audio as? LiveVoiceMacAudio, !audio.removesEcho {
                    stderr.write("The echo canceller could not be made: use headphones.\n")
                }
                stderr.write("Listening after the connection is made. Press Return to end.\n")
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        _ = readLine()
                        continuation.resume()
                    }
                }
            }
            let (turns, state, notice, file) = await MainActor.run { () -> ([VideoConversationTurn], VideoConversation.State, String?, URL) in
                let state = conversation.state
                conversation.end()
                return (conversation.turns, state, conversation.notice, conversation.file)
            }
            for turn in turns where !turn.text.isEmpty {
                stdout.write("[\(turn.role.rawValue)] \(turn.text)\n")
            }
            if let audio = audio as? LiveVoiceFileAudio {
                stderr.write("… \(String(format: "%.1f", audio.secondsPlayed)) s of speech received\n")
            }
            if let notice {
                stderr.write("video-talk: \(notice)\n")
            }
            if case .ended(let reason?) = state {
                stderr.write("video-talk: \(reason)\n")
                return ExitCode.unknown.rawValue
            }
            if !turns.isEmpty {
                stderr.write("… saved: \(file.path)\n")
            }
            return ExitCode.success.rawValue
        } catch let error as UntypeError {
            return fail(error)
        } catch {
            stderr.write("video-talk: \(error.localizedDescription)\n")
            return ExitCode.unknown.rawValue
        }
    }

    static let videoAgentUsage = """
    usage: untype video-agent --llm-provider <provider> --llm-model <model> [--provider gemini|openai|azure] [--library <folder>] [--audio-file <file>]… [--text <message>]… [--aloud] [--lose-connection [--busy]]

    The video agent by voice: new videos of the followed channels and of the topics, a chosen video made ready
    and talked about, followed and muted channels, web search. Press Return to end.
    Settings: those of untype video-talk and of untype video-digest (the library; the model of the digest's pipeline).
    --library: another library folder than UNTYPE_VIDEO_LIBRARY (for trials).
    --audio-file: recorded requests (PCM16 mono, 24 kHz) in place of the microphone, each sent when the one before is answered.
    --text: a written conversation (no microphone, nothing spoken): each message is sent when the one before is answered.
    --aloud: with --text, the messages are typed in a spoken conversation (the answers are spoken; no microphone here).
    --lose-connection: with --text, breaks the connection after the first answer (a trial of going on in a new one);
      with --busy, during the first message's tool call.

    """

    /// `untype video-agent …`: the video agent from the command line.
    func videoAgent(_ argv: [String]) async -> Int32 {
        var provider: LiveVoiceProvider?
        var libraryPath: String?
        var audioFiles: [String] = []
        var messages: [String] = []
        var loseConnection = false
        var loseBusy = false
        var aloud = false
        var llmArguments = ["--refine"]
        var index = 0
        func value() -> String? {
            index += 1
            return index < argv.count ? argv[index] : nil
        }
        while index < argv.count {
            switch argv[index] {
            case "--provider":
                guard let given = value().flatMap(LiveVoiceProvider.init(rawValue:)) else {
                    stderr.write(Self.videoAgentUsage)
                    return ExitCode.configuration.rawValue
                }
                provider = given
            case "--library": libraryPath = value()
            case "--audio-file": if let file = value() { audioFiles.append(file) }
            case "--text": if let message = value() { messages.append(message) }
            case "--lose-connection": loseConnection = true
            case "--busy": loseBusy = true
            case "--aloud": aloud = true
            case "--llm-provider", "--llm-model":
                let flag = argv[index]
                if let given = value() { llmArguments += [flag, given] }
            default:
                stderr.write(Self.videoAgentUsage)
                return ExitCode.configuration.rawValue
            }
            index += 1
        }
        guard llmArguments.contains("--llm-provider"), llmArguments.contains("--llm-model"), messages.isEmpty || audioFiles.isEmpty else {
            stderr.write(Self.videoAgentUsage)
            return ExitCode.configuration.rawValue
        }
        do {
            let environment = try MeetingAssistantSettings.environment()
            let settings = try VideoConversationSettings.load(environment, provider: provider)
            let digest = try VideoDigestMacSettings.load(environment)
            let library = libraryPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? digest.library
            try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
            let config = try ConfigResolver(requireProtocolOutputForHybrid: false).resolve(argv: llmArguments)
            let pipeline = VideoDigestPipeline(
                media: YtDlpMediaSource(settings: digest),
                analyzer: VideoDigestAnalyzer(llm: config.llm),
                transcriber: nil,
                device: "mac",
                onEvent: { line in FileHandle.standardError.write(Data("… \(line)\n".utf8)) }
            )
            let recordings = try audioFiles.map { try Data(contentsOf: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)) }
            let fileAudio = recordings.isEmpty ? nil : LiveVoiceFileAudio()
            let typed = !messages.isEmpty && !aloud
            let audio: LiveVoiceAudio
            if !messages.isEmpty {
                audio = LiveVoiceNoAudio()
            } else if let fileAudio {
                audio = fileAudio
            } else {
                audio = LiveVoiceMacAudio()
            }
            let conversation = await MainActor.run {
                let documents = VideoConversationDocuments(llm: { config.llm }, docx: { true }, written: { file in FileHandle.standardError.write(Data("… document: \(file.path)\n".utf8)) })
                let conversation = VideoAgent.conversation(library: library, settings: settings, audio: audio, documents: documents, typed: typed) { url in
                    try await pipeline.transcribe(VideoDigestRequest(url: url, language: nil, docx: false, output: .digest), library: library, progress: { _ in }).url
                }
                conversation.onEvent = { line in FileHandle.standardError.write(Data("… \(line)\n".utf8)) }
                return conversation
            }
            await conversation.start()
            if !messages.isEmpty {
                for message in messages {
                    let sent = Date()
                    await MainActor.run { conversation.send(message) }
                    if loseConnection, loseBusy {
                        loseConnection = false
                        for _ in 0..<200 {
                            try await Task.sleep(nanoseconds: 50_000_000)
                            if await MainActor.run(body: { conversation.turns.last?.role == .tool }) { break }
                        }
                        await MainActor.run { conversation.loseConnection() }
                    }
                    // Until it is answered: nothing in progress for 2 s.
                    for _ in 0..<360 {
                        try await Task.sleep(nanoseconds: 500_000_000)
                        let (quiet, ended) = await MainActor.run { (conversation.quietSince, conversation.state != .listening && conversation.state != .connecting) }
                        if ended || (quiet.map { $0 > sent && Date().timeIntervalSince($0) > 2 } ?? false) { break }
                    }
                    if loseConnection {
                        loseConnection = false
                        await MainActor.run { conversation.loseConnection() }
                    }
                }
            } else if let fileAudio {
                for recording in recordings {
                    let sent = Date()
                    fileAudio.say(recording)
                    // Until the request is answered: nothing in progress for 4 s.
                    for _ in 0..<360 {
                        try await Task.sleep(nanoseconds: 500_000_000)
                        let (quiet, ended) = await MainActor.run { (conversation.quietSince, conversation.state != .listening && conversation.state != .connecting) }
                        if ended || (quiet.map { $0 > sent && Date().timeIntervalSince($0) > 4 } ?? false) { break }
                    }
                }
            } else {
                stderr.write("Listening after the connection is made. Press Return to end.\n")
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        _ = readLine()
                        continuation.resume()
                    }
                }
            }
            let (turns, state, notice) = await MainActor.run { () -> ([VideoConversationTurn], VideoConversation.State, String?) in
                let state = conversation.state
                conversation.end()
                return (conversation.turns, state, conversation.notice)
            }
            for turn in turns where !turn.text.isEmpty {
                stdout.write("[\(turn.role.rawValue)] \(turn.text)\n")
            }
            if let notice {
                stderr.write("video-agent: \(notice)\n")
            }
            if case .ended(let reason?) = state {
                stderr.write("video-agent: \(reason)\n")
                return ExitCode.unknown.rawValue
            }
            return ExitCode.success.rawValue
        } catch let error as UntypeError {
            return fail(error)
        } catch {
            stderr.write("video-agent: \(error.localizedDescription)\n")
            return ExitCode.unknown.rawValue
        }
    }

    static let videoChannelsUsage = """
    usage: untype video-channels [--follow] [--library <folder>] <text file | ->

    Finds the YouTube channels a text points to (the channels of the videos in it, and channel addresses as
    youtube.com/@name) and prints them, most mentioned first, with whether each is already followed or muted.
    --follow: follows the new ones (muted channels stay muted). "-" reads the text from standard input.
    --library: another library folder than UNTYPE_VIDEO_LIBRARY.

    """

    /// `untype video-channels …`: channels to follow from a text (FR-93).
    func videoChannels(_ argv: [String]) async -> Int32 {
        var follow = false
        var libraryPath: String?
        var source: String?
        var index = 0
        while index < argv.count {
            switch argv[index] {
            case "--follow": follow = true
            case "--library":
                index += 1
                libraryPath = index < argv.count ? argv[index] : nil
            default:
                if source == nil, argv[index] == "-" || !argv[index].hasPrefix("--") { source = argv[index] } else {
                    stderr.write(Self.videoChannelsUsage)
                    return ExitCode.configuration.rawValue
                }
            }
            index += 1
        }
        guard let source else {
            stderr.write(Self.videoChannelsUsage)
            return ExitCode.configuration.rawValue
        }
        do {
            let library = try libraryPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? VideoDigestMacSettings.load(try MeetingAssistantSettings.environment()).library
            let text = source == "-"
                ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                : try String(contentsOf: URL(fileURLWithPath: (source as NSString).expandingTildeInPath), encoding: .utf8)
            guard !YouTubeChannels.references(in: text).isEmpty else {
                stderr.write("video-channels: the text has no YouTube address in it.\n")
                return ExitCode.configuration.rawValue
            }
            let found = await YouTubeChannels.channels(mentionedIn: text)
            let before = try VideoChannels.load(library)
            var new: [VideoChannel] = []
            for item in found.channels {
                let standing = before.isMuted(item.channel.id) ? "muted" : before.following.contains { $0.id == item.channel.id } ? "followed" : "new"
                if standing == "new" { new.append(item.channel) }
                stdout.write("\(item.mentions)\t\(standing)\t\(item.channel.name)\thttps://www.youtube.com/channel/\(item.channel.id)\n")
            }
            if found.unread > 0 { stderr.write("… \(found.unread) could not be read\n") }
            if found.skipped > 0 { stderr.write("… \(found.skipped) videos beyond the first \(YouTubeChannels.videoLimit) were not looked at\n") }
            if follow, !new.isEmpty {
                try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
                let after = try VideoChannels.update(library) { channels in new.forEach { channels.follow($0) } }
                stderr.write("… \(new.count) followed; \(after.following.count) channels are followed now\n")
            }
            return ExitCode.success.rawValue
        } catch let error as UntypeError {
            return fail(error)
        } catch {
            stderr.write("video-channels: \(error.localizedDescription)\n")
            return ExitCode.unknown.rawValue
        }
    }
}
#endif
