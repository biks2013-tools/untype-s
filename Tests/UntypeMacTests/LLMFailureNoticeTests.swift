import Foundation
import Testing
@testable import UntypeCore
@testable import UntypeMac

// plan-085 / FR-94: a language model step that does not run is told to the
// user in plain words; a wrong LLM setting never stops dictation; Settings
// can check a model before a turn needs it.

private let azure = LLMIdentity(slot: .primary, provider: .azureOpenAI, model: "gpt-4.1")

private struct NoticeTemporaryDirectory {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("untype-llm-notice-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

private let azureShell = [
    "SONIOX_API_KEY": "soniox-key",
    "AZURE_OPENAI_API_KEY": "azure-key",
    "AZURE_OPENAI_ENDPOINT": "https://example.openai.azure.com",
    "AZURE_OPENAI_DEPLOYMENT": "gpt-4.1"
]

private func resolver(_ shell: [String: String]) -> ([String]) throws -> ResolvedConfig {
    let temp = NoticeTemporaryDirectory()
    return { arguments in
        try ConfigResolver(cwd: temp.url, home: temp.url, shell: shell, requireProtocolOutputForHybrid: false)
            .resolve(argv: arguments)
    }
}

private func settings(
    llmEnabled: Bool = true,
    provider: String = "azure-openai",
    model: String = "gpt-5.4",
    altProvider: String = "",
    altModel: String = ""
) -> UntypeUISettings {
    var settings = UntypeUISettings.default
    settings.llmEnabled = llmEnabled
    settings.llmProvider = provider
    settings.llmModel = model
    settings.altLlmProvider = altProvider
    settings.altLlmModel = altModel
    return settings
}

private final class NoticeMockRefiner: TextRefining {
    private let handler: (String) async throws -> String
    private(set) var calls: [String] = []

    init(handler: @escaping (String) async throws -> String) {
        self.handler = handler
    }

    func refine(_ text: String) async throws -> String {
        calls.append(text)
        return try await handler(text)
    }
}

private final class NoticeMockComposite: CompositeRefineTranslating {
    private let error: Error

    init(error: Error) {
        self.error = error
    }

    func refineAndTranslate(_ request: CompositeRefineTranslateRequest) async throws -> CompositeRefineTranslateResult {
        throw error
    }
}

private final class FailureSink: @unchecked Sendable {
    var failures: [LLMOperatorFailure] = []
}

private let noticeMarkers = MarkerConfig(
    commandPhrase: "command",
    sectionEndPhrase: "command send",
    sectionEndAliases: [],
    sectionCancelPhrase: "command cancel",
    literalNextPhrase: "literal phrase"
)

// MARK: - Why a step failed

@Test(arguments: [
    (401, LLMFailureCause.keyRejected(status: 401)),
    (403, LLMFailureCause.keyRejected(status: 403)),
    (404, LLMFailureCause.modelNotFound),
    (429, LLMFailureCause.rateLimited),
    (400, LLMFailureCause.requestRejected(status: 400)),
    (500, LLMFailureCause.providerError(status: 500)),
    (503, LLMFailureCause.providerError(status: 503))
])
func anHTTPErrorAnswerIsClassifiedByItsStatus(status: Int, cause: LLMFailureCause) {
    #expect(LLMFailureCause(LLMRefinementError.http(status: status, body: "{}")) == cause)
}

@Test func failuresWithoutAStatusAreClassifiedByTheirKind() {
    #expect(LLMFailureCause(LLMRefinementError("t", kind: .timeout)) == .timeout)
    #expect(LLMFailureCause(LLMRefinementError("n", kind: .network)) == .network)
    #expect(LLMFailureCause(LLMRefinementError("s", kind: .shape)) == .unexpectedAnswer)
    #expect(LLMFailureCause(LLMRefinementError("a", kind: .auth)) == .keyRejected(status: nil))
    #expect(LLMFailureCause(LLMRefinementError("x", kind: .server)) == .providerError(status: nil))
    #expect(LLMFailureCause(UntypeError.invalidConfiguration("other")) == .unknown)
}

@Test func theHTTPErrorKeepsItsStatusAndItsMessage() {
    let error = LLMRefinementError.http(status: 401, body: #"{"error":{"code":"401"}}"#)
    #expect(error.statusCode == 401)
    #expect(error.kind == .auth)
    #expect(error.message == #"LLM HTTP 401: {"error":{"code":"401"}}"#)
    #expect(LLMRefinementError.http(status: 404, body: "").kind == .server)
}

// MARK: - What the user is told

@Test func theReportedCaseSaysNotTranslatedAndWhichKeyToFix() {
    // The user's turn of 2026-11-29: Translate on, the Azure OpenAI key
    // rejected with 401. Before, the text came back untranslated with no
    // word about it.
    let failure = LLMOperatorFailure(
        steps: .translate,
        llm: azure,
        error: LLMRefinementError.http(status: 401, body: #"{"error":{"code":"401","message":"Access denied due to invalid subscription key"}}"#)
    )
    let alert = ProviderAccountAlert.make(for: failure)

    #expect(alert.short == "Not translated")
    #expect(alert.detail == "Azure OpenAI key rejected (HTTP 401)")
    #expect(alert.title == "untype could not translate")
    #expect(alert.body == "Azure OpenAI rejected the API key (HTTP 401), so the text was delivered as spoken, without translation. Update AZURE_OPENAI_API_KEY in Settings → Permissions & Keys → Edit Keys…, then press Check in Settings → Language Models.")
    #expect(alert.notifies)
    #expect(alert.key == "llm_key_rejected_azure-openai")
}

@Test func theProvidersRawAnswerNeverReachesTheOverlayOrHistory() {
    let failure = LLMOperatorFailure(
        steps: .translate,
        llm: azure,
        error: LLMRefinementError.http(status: 401, body: #"{"error":{"code":"401"}}"#)
    )
    let alert = ProviderAccountAlert.make(for: failure)
    for text in [alert.short, alert.detail ?? "", alert.body] {
        #expect(!text.contains("{"))
    }
}

@Test func theHeadlineNamesTheStepsThatDidNotRun() {
    let cause = LLMFailureCause.timeout
    func short(_ steps: LLMOperatorSteps) -> String {
        ProviderAccountAlert.make(for: LLMOperatorFailure(steps: steps, llm: azure, cause: cause, detail: "")).short
    }
    #expect(short(.translate) == "Not translated")
    #expect(short(.refine) == "Not refined")
    #expect(short([.refine, .translate]) == "Not refined or translated")
    #expect(short(.ask) == "No answer")
}

@Test func aMissingDeploymentOrModelIsNamed() {
    let onAzure = ProviderAccountAlert.make(for: LLMOperatorFailure(steps: .refine, llm: azure, cause: .modelNotFound, detail: ""))
    #expect(onAzure.detail == "Azure OpenAI deployment gpt-4.1 not found")
    #expect(onAzure.body.contains("AZURE_OPENAI_DEPLOYMENT"))
    #expect(onAzure.notifies)

    let claude = LLMIdentity(slot: .primary, provider: .anthropic, model: "claude-x")
    let elsewhere = ProviderAccountAlert.make(for: LLMOperatorFailure(steps: .refine, llm: claude, cause: .modelNotFound, detail: ""))
    #expect(elsewhere.detail == "Anthropic model claude-x not found")
}

@Test func passingProblemsAreToldWithoutANotification() {
    for cause in [LLMFailureCause.timeout, .network, .rateLimited, .providerError(status: 502), .requestRejected(status: 400), .unexpectedAnswer] {
        let alert = ProviderAccountAlert.make(for: LLMOperatorFailure(steps: .translate, llm: azure, cause: cause, detail: ""))
        #expect(alert.notifies == false, "\(cause)")
        #expect(alert.short == "Not translated")
    }
}

@Test func aModelLeftOutOfTheSessionIsNotSetUpCorrectly() {
    let problem = LLMSetupProblem(slot: .primary, provider: "openai", reason: "Provider 'openai' is not implemented in v1.")
    let openai = LLMIdentity(slot: .primary, provider: .openAI, model: "gpt-5.4")
    let turn = ProviderAccountAlert.make(
        for: LLMOperatorFailure(steps: .translate, llm: openai, cause: .notConfigured, detail: ""),
        setupProblem: problem
    )
    #expect(turn.short == "Not translated")
    #expect(turn.detail == "openai is not set up correctly")
    #expect(turn.body.contains("Provider 'openai' is not implemented in v1."))
    #expect(turn.notifies)

    let atStart = ProviderAccountAlert.make(forSetupProblem: problem)
    #expect(atStart.short == "openai is not set up correctly")
    #expect(atStart.detail == "Refine, translate and Ask are off")
    #expect(atStart.body.contains("dictation works as usual"))
    // The turn and the session start share the throttle: never two
    // notifications for one problem.
    #expect(turn.key == atStart.key)
}

@Test func aStepOnWithTheLanguageModelOffSaysSo() {
    let alert = ProviderAccountAlert.make(for: LLMOperatorFailure(steps: .translate, llm: azure, cause: .notConfigured, detail: ""))
    #expect(alert.detail == "Language model is off")
    #expect(alert.body.hasPrefix("Translate is on but the language model is off"))
    #expect(alert.notifies == false)
}

@Test func theSpeechProviderAlertsAreUnchanged() {
    let auth = ProviderAccountAlert.make(for: UntypeError.elevenLabsAuth("bad key"))
    #expect(auth?.detail == nil)
    #expect(auth?.notifies == true)
}

@Test func failuresOfOneModelAndCauseAreToldOnce() {
    let key = LLMFailureCause.keyRejected(status: 401)
    let merged = LLMOperatorFailure.merged([
        LLMOperatorFailure(steps: .refine, llm: azure, cause: key, detail: "a"),
        LLMOperatorFailure(steps: .translate, llm: azure, cause: key, detail: "b"),
        LLMOperatorFailure(steps: .ask, llm: azure, cause: .timeout, detail: "c")
    ])
    #expect(merged.count == 2)
    #expect(merged[0].steps == [.refine, .translate])
    #expect(merged[1].steps == .ask)
}

// MARK: - The controller reports what did not run

@Test func aTranslateFailureIsReportedOnceWithTheModelAndCause() async throws {
    let sink = FailureSink()
    let translator = NoticeMockRefiner { _ in throw LLMRefinementError.http(status: 401, body: "denied") }
    let diagnostics = MemoryOutput()
    let controller = VoiceAgentProtocolController(
        mode: .hybrid,
        renderer: TranscriptRenderer(output: MemoryOutput(), mode: .append, isTTY: false),
        markers: noticeMarkers,
        initialOperators: OperatorState(refine: false, translate: true, clipboard: false, input: false),
        translationPolicy: .toEnglish,
        translator: translator,
        primaryLLM: azure,
        diagnostics: ProtocolControllerDiagnostics(
            write: { line, _ in diagnostics.write(line + "\n") },
            llmFailure: { sink.failures.append($0) }
        ),
        visibleOperatorDiagnostics: true
    )

    try controller.startSession()
    try await controller.final("γράψε αυτό command send")

    #expect(sink.failures == [LLMOperatorFailure(steps: .translate, llm: azure, cause: .keyRejected(status: 401), detail: "LLM HTTP 401: denied")])
    // The event log line is still written.
    #expect(diagnostics.text.contains("translate operator failed: LLM HTTP 401: denied"))
}

@Test func aCompositeFailureIsOneReportForBothSteps() async throws {
    let sink = FailureSink()
    let controller = VoiceAgentProtocolController(
        mode: .hybrid,
        renderer: TranscriptRenderer(output: MemoryOutput(), mode: .append, isTTY: false),
        markers: noticeMarkers,
        initialOperators: OperatorState(refine: true, translate: true, clipboard: false, input: false),
        translationPolicy: .toEnglish,
        refiner: NoticeMockRefiner { _ in "unused" },
        translator: NoticeMockRefiner { _ in "unused" },
        compositeRefineTranslator: NoticeMockComposite(error: LLMRefinementError("late", kind: .timeout)),
        primaryLLM: azure,
        diagnostics: ProtocolControllerDiagnostics(write: { _, _ in }, llmFailure: { sink.failures.append($0) }),
        visibleOperatorDiagnostics: true
    )

    try controller.startSession()
    try await controller.final("γράψε αυτό command send")

    #expect(sink.failures.count == 1)
    #expect(sink.failures.first?.steps == [.refine, .translate])
    #expect(sink.failures.first?.cause == .timeout)
}

@Test func aStepWithNoModelIsReportedAsNotConfigured() async throws {
    let sink = FailureSink()
    let controller = VoiceAgentProtocolController(
        mode: .hybrid,
        renderer: TranscriptRenderer(output: MemoryOutput(), mode: .append, isTTY: false),
        markers: noticeMarkers,
        initialOperators: OperatorState(refine: true, translate: true, clipboard: false, input: false),
        translationPolicy: .toEnglish,
        primaryLLM: azure,
        diagnostics: ProtocolControllerDiagnostics(write: { _, _ in }, llmFailure: { sink.failures.append($0) }),
        visibleOperatorDiagnostics: true
    )

    try controller.startSession()
    try await controller.final("γράψε αυτό command send")

    #expect(sink.failures.count == 1)
    #expect(sink.failures.first?.steps == [.refine, .translate])
    #expect(sink.failures.first?.cause == .notConfigured)
    #expect(sink.failures.first?.llm == azure)
}

@Test func theAlternativeModelIsNamedWhenItWasTheOneUsed() async throws {
    let sink = FailureSink()
    let alternative = LLMIdentity(slot: .alternative, provider: .anthropic, model: "claude-x")
    let controller = VoiceAgentProtocolController(
        mode: .hybrid,
        renderer: TranscriptRenderer(output: MemoryOutput(), mode: .append, isTTY: false),
        markers: noticeMarkers,
        initialOperators: OperatorState(refine: true, translate: false, clipboard: false, input: false, alternative: true),
        translationPolicy: .toEnglish,
        refiner: NoticeMockRefiner { _ in "primary" },
        alternativeLLM: ProtocolLLMClients(
            refiner: NoticeMockRefiner { _ in throw LLMRefinementError.http(status: 404, body: "no") },
            translator: nil,
            compositeRefineTranslator: nil,
            asker: nil,
            identity: alternative
        ),
        primaryLLM: azure,
        diagnostics: ProtocolControllerDiagnostics(write: { _, _ in }, llmFailure: { sink.failures.append($0) }),
        visibleOperatorDiagnostics: true
    )

    try controller.startSession()
    try await controller.final("write this command send")

    #expect(sink.failures.first?.llm == alternative)
    #expect(sink.failures.first?.cause == .modelNotFound)
}

@Test func aTurnWhoseStepsRanReportsNothing() async throws {
    let sink = FailureSink()
    let controller = VoiceAgentProtocolController(
        mode: .hybrid,
        renderer: TranscriptRenderer(output: MemoryOutput(), mode: .append, isTTY: false),
        markers: noticeMarkers,
        initialOperators: OperatorState(refine: false, translate: true, clipboard: false, input: false),
        translationPolicy: .toEnglish,
        translator: NoticeMockRefiner { _ in "write this" },
        primaryLLM: azure,
        diagnostics: ProtocolControllerDiagnostics(write: { _, _ in }, llmFailure: { sink.failures.append($0) }),
        visibleOperatorDiagnostics: true
    )

    try controller.startSession()
    try await controller.final("γράψε αυτό command send")

    #expect(sink.failures.isEmpty)
}

// MARK: - Providers in Settings

@Test func onlyProvidersUntypeCanRunAreOffered() {
    let offered = LLMProvider.selectable(current: "azure-openai")
    #expect(offered == ["azure-openai", "anthropic", "azure-anthropic", "google", "deepseek"])
    for name in ["openai", "ollama", "litellm", "openai-compat", "azure-ai-inference"] {
        #expect(!offered.contains(name))
    }
    // A provider set elsewhere stays visible rather than leaving a blank.
    #expect(LLMProvider.selectable(current: "openai").last == "openai")
    #expect(LLMProvider.selectable(current: "") == offered)
}

@Test(arguments: LLMProvider.allCases)
func isImplementedMatchesWhatTheFactoryCanMake(provider: LLMProvider) {
    let config = LLMConfig(
        enabled: true,
        provider: provider,
        model: "m",
        systemPrompt: "s",
        requestTimeoutMs: 1000,
        providerConfig: provider.isImplemented
            ? .openAICompatible(apiKey: "k", baseURL: "https://example.com")
            : .unimplemented(provider: provider),
        verbose: false
    )
    let made = Result { try LLMRefinerFactory.makeRefiner(config: config) }
    if provider.isImplemented {
        #expect((try? made.get()) != nil)
    } else {
        #expect(throws: UntypeError.self) { try made.get() }
    }
}

@Test(arguments: LLMProvider.allCases)
func isImplementedMatchesWhatTheResolverResolves(provider: LLMProvider) throws {
    let config = try ConfigResolver(
        cwd: NoticeTemporaryDirectory().url,
        home: NoticeTemporaryDirectory().url,
        shell: ["SONIOX_API_KEY": "k"],
        requireProtocolOutputForHybrid: false,
        validateLLMProviderConfig: false
    ).resolve(argv: ["--refine", "--llm-provider", provider.rawValue, "--llm-model", "m"])
    let unimplemented = config.llm.providerConfig == .unimplemented(provider: provider)
    #expect(unimplemented == !provider.isImplemented)
}

// MARK: - A wrong LLM setting never stops dictation

@Test func aCorrectSetupResolvesWithNoProblem() throws {
    let (config, problems) = try LLMSetup.sessionConfig(settings: settings(), resolve: resolver(azureShell))
    #expect(problems.isEmpty)
    #expect(config.llm.enabled)
}

@Test func anUnsupportedPrimaryProviderIsLeftOutAndDictationStarts() throws {
    let (config, problems) = try LLMSetup.sessionConfig(
        settings: settings(provider: "openai"),
        resolve: resolver(azureShell)
    )
    #expect(config.llm.enabled == false)
    #expect(problems.count == 1)
    #expect(problems.first?.slot == .primary)
    #expect(problems.first?.provider == "openai")
    #expect(problems.first?.reason.contains("not implemented") == true)
}

@Test func aMissingKeyIsLeftOutAndNamed() throws {
    let (config, problems) = try LLMSetup.sessionConfig(
        settings: settings(provider: "anthropic", model: "claude-x"),
        resolve: resolver(["SONIOX_API_KEY": "k"])
    )
    #expect(config.llm.enabled == false)
    #expect(problems.first?.provider == "anthropic")
    #expect(problems.first?.reason.contains("ANTHROPIC_API_KEY") == true)
}

@Test func onlyTheBrokenAlternativeIsLeftOut() throws {
    let (config, problems) = try LLMSetup.sessionConfig(
        settings: settings(altProvider: "openai", altModel: "gpt-5.4"),
        resolve: resolver(azureShell)
    )
    #expect(config.llm.enabled)
    #expect(config.alternativeLLM == nil)
    #expect(problems.map(\.slot) == [.alternative])
    #expect(problems.first?.provider == "openai")
}

@Test func aProblemThatIsNotTheLanguageModelIsThrownAsItIs() {
    var broken = settings()
    broken.provider = "soniox"
    // No speech key at all: no language model setting can be the cause.
    #expect(throws: UntypeError.self) {
        _ = try LLMSetup.sessionConfig(settings: broken, resolve: resolver([:]))
    }
}

// MARK: - Check in Settings

@Test func checkSaysItWorksWithTheModelItCalled() async {
    let refiner = NoticeMockRefiner { _ in "OK" }
    let outcome = await LLMConnectionCheck.run(settings: settings(), slot: .primary, resolve: resolver(azureShell)) { _ in refiner }
    guard case let .works(identity, _) = outcome else {
        Issue.record("expected works, got \(outcome)")
        return
    }
    // The deployment from AZURE_OPENAI_DEPLOYMENT, not the model typed in Settings.
    #expect(identity == LLMIdentity(slot: .primary, provider: .azureOpenAI, model: "gpt-4.1"))
    #expect(refiner.calls.count == 1)
    #expect(LLMConnectionCheck.summary(outcome).hasPrefix("Works · azure-openai/gpt-4.1 · "))
}

@Test func checkTellsARejectedKeyAndWhatToDo() async {
    let outcome = await LLMConnectionCheck.run(settings: settings(), slot: .primary, resolve: resolver(azureShell)) { _ in
        NoticeMockRefiner { _ in throw LLMRefinementError.http(status: 401, body: "denied") }
    }
    #expect(outcome == .failed(azure, .keyRejected(status: 401), detail: "LLM HTTP 401: denied"))
    #expect(LLMConnectionCheck.summary(outcome) == "Azure OpenAI key rejected (HTTP 401)")
    #expect(LLMConnectionCheck.advice(outcome) == "Update AZURE_OPENAI_API_KEY in Permissions & Keys → Edit Keys…, then check again.")
}

@Test func checkWorksWhileTheLanguageModelIsSwitchedOff() async {
    let outcome = await LLMConnectionCheck.run(settings: settings(llmEnabled: false), slot: .primary, resolve: resolver(azureShell)) { _ in
        NoticeMockRefiner { _ in "OK" }
    }
    guard case .works = outcome else {
        Issue.record("expected works, got \(outcome)")
        return
    }
}

@Test func checkOfAnUnsupportedProviderSaysItIsNotSetUpCorrectly() async {
    let outcome = await LLMConnectionCheck.run(settings: settings(provider: "openai"), slot: .primary, resolve: resolver(azureShell))
    guard case let .notSetUp(provider, reason) = outcome else {
        Issue.record("expected notSetUp, got \(outcome)")
        return
    }
    #expect(provider == "openai")
    #expect(reason.contains("not implemented"))
    #expect(LLMConnectionCheck.summary(outcome).hasPrefix("openai is not set up correctly: "))
}

@Test func checkOfAnEmptyAlternativeSlotSaysNoProvider() async {
    let outcome = await LLMConnectionCheck.run(settings: settings(), slot: .alternative, resolve: resolver(azureShell))
    #expect(outcome == .notConfigured)
    #expect(LLMConnectionCheck.advice(outcome) == nil)
}

@Test func checkOfOneSlotIsNotFailedByAnotherSlotsMistake() async {
    // The alternative is broken; checking the primary must still work.
    let outcome = await LLMConnectionCheck.run(
        settings: settings(altProvider: "openai", altModel: "x"),
        slot: .primary,
        resolve: resolver(azureShell)
    ) { _ in NoticeMockRefiner { _ in "OK" } }
    guard case .works = outcome else {
        Issue.record("expected works, got \(outcome)")
        return
    }
}

@Test func theDeploymentInUseIsKnownWithoutARequest() throws {
    let identity = LLMConnectionCheck.identity(settings: settings(model: "gpt-5.4"), slot: .primary, resolve: resolver(azureShell))
    #expect(try identity.get() == LLMIdentity(slot: .primary, provider: .azureOpenAI, model: "gpt-4.1"))
}
