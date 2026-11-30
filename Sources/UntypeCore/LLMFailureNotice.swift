import Foundation

// What the user is told when a language model step of a turn does not run
// (plan-085, FR-94): which model, why, and what to fix. The controller
// builds an `LLMOperatorFailure`; the UI turns it into a
// `ProviderAccountAlert` (History row, overlay notice, notification).

/// The three language-model slots of Settings → Language Models.
public enum LLMSlot: String, Sendable, Equatable, CaseIterable {
    case primary
    /// The Alternative operator's model.
    case alternative
    /// The second alternative, offered in the Push-to-Act pop-up.
    case alternative2

    var label: String {
        switch self {
        case .primary: return "primary language model"
        case .alternative: return "alternative language model"
        case .alternative2: return "second alternative language model"
        }
    }
}

public extension LLMProvider {
    /// Providers untype has a client for. The others are accepted by the
    /// configuration but cannot run (`ProviderConfig.unimplemented`).
    var isImplemented: Bool {
        switch self {
        case .azureOpenAI, .google, .anthropic, .azureAnthropic, .deepseek:
            return true
        case .openAI, .azureAIInference, .ollama, .litellm, .openAICompat:
            return false
        }
    }

    /// The providers a Settings picker offers: the implemented ones, plus
    /// `current` when it is set to one that is not (so the picker still
    /// shows what is configured instead of a blank).
    static func selectable(current: String) -> [String] {
        let implemented = allCases.filter(\.isImplemented).map(\.rawValue)
        if !current.isEmpty, !implemented.contains(current) {
            return implemented + [current]
        }
        return implemented
    }

    /// The provider's name in messages.
    var displayName: String {
        switch self {
        case .azureOpenAI: return "Azure OpenAI"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .azureAnthropic: return "Claude on Azure"
        case .google: return "Google Gemini"
        case .deepseek: return "DeepSeek"
        case .azureAIInference: return "Azure AI Inference"
        case .ollama: return "Ollama"
        case .litellm: return "LiteLLM"
        case .openAICompat: return "OpenAI-compatible provider"
        }
    }

    /// The setting that holds the provider's API key, for advice.
    var apiKeyName: String? {
        switch self {
        case .azureOpenAI: return "AZURE_OPENAI_API_KEY"
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .azureAnthropic: return "ANTHROPIC_FOUNDRY_API_KEY"
        case .google: return "GOOGLE_API_KEY"
        case .deepseek: return "DEEPSEEK_API_KEY"
        case .openAI, .azureAIInference, .ollama, .litellm, .openAICompat: return nil
        }
    }
}

/// Which language model a step used: slot, provider and the model it
/// called (for azure-openai the deployment, which may come from
/// `AZURE_OPENAI_DEPLOYMENT` rather than the model in Settings).
public struct LLMIdentity: Sendable, Equatable {
    public let slot: LLMSlot
    public let provider: LLMProvider
    public let model: String

    public init(slot: LLMSlot, provider: LLMProvider, model: String) {
        self.slot = slot
        self.provider = provider
        self.model = model
    }

    public init(config: LLMConfig, slot: LLMSlot) {
        var model = config.model
        if case let .azureOpenAI(_, _, deployment, _) = config.providerConfig, !deployment.isEmpty {
            model = deployment
        }
        self.init(slot: slot, provider: config.provider, model: model)
    }

    /// "deployment gpt-4.1" on Azure OpenAI, "model gpt-5.4" elsewhere.
    var modelPhrase: String {
        provider == .azureOpenAI ? "deployment \(model)" : "model \(model)"
    }
}

/// The steps of a turn a failure kept from running.
public struct LLMOperatorSteps: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let refine = LLMOperatorSteps(rawValue: 1)
    public static let translate = LLMOperatorSteps(rawValue: 2)
    public static let ask = LLMOperatorSteps(rawValue: 4)
}

/// Why a language model step did not run, in the terms the advice needs.
public enum LLMFailureCause: Sendable, Equatable, Hashable {
    /// 401 or 403: the API key (or its subscription) is not accepted.
    case keyRejected(status: Int?)
    /// 404: no such model or deployment (or a wrong endpoint).
    case modelNotFound
    /// 429: rate limit or quota.
    case rateLimited
    /// Another 4xx answer.
    case requestRejected(status: Int)
    /// A 5xx answer, or a server failure without a status.
    case providerError(status: Int?)
    case timeout
    case network
    /// An answer untype could not read (or an empty one).
    case unexpectedAnswer
    /// The step is on but there is no language model to run it: switched
    /// off, or not set up correctly (see `LLMSetupProblem`).
    case notConfigured
    case unknown

    public init(_ error: Error) {
        guard let error = error as? LLMRefinementError else {
            self = .unknown
            return
        }
        if let status = error.statusCode {
            switch status {
            case 401, 403: self = .keyRejected(status: status)
            case 404: self = .modelNotFound
            case 429: self = .rateLimited
            case 400..<500: self = .requestRejected(status: status)
            default: self = .providerError(status: status)
            }
            return
        }
        switch error.kind {
        case .auth: self = .keyRejected(status: nil)
        case .network: self = .network
        case .timeout: self = .timeout
        case .shape: self = .unexpectedAnswer
        case .server: self = .providerError(status: nil)
        }
    }

    /// The user has to change something before it works again (not a
    /// passing problem): worth a macOS notification.
    var needsFix: Bool {
        switch self {
        case .keyRejected, .modelNotFound, .notConfigured: return true
        case .rateLimited, .requestRejected, .providerError, .timeout, .network, .unexpectedAnswer, .unknown: return false
        }
    }

    var tag: String {
        switch self {
        case .keyRejected: return "key_rejected"
        case .modelNotFound: return "model_not_found"
        case .rateLimited: return "rate_limited"
        case .requestRejected: return "request_rejected"
        case .providerError: return "provider_error"
        case .timeout: return "timeout"
        case .network: return "network"
        case .unexpectedAnswer: return "unexpected_answer"
        case .notConfigured: return "not_configured"
        case .unknown: return "unknown"
        }
    }
}

/// A language model step of a turn that did not run. The turn still
/// delivers the text as it stood before that step.
public struct LLMOperatorFailure: Sendable, Equatable {
    public var steps: LLMOperatorSteps
    /// Nil when the turn had no language model to name.
    public let llm: LLMIdentity?
    public let cause: LLMFailureCause
    /// The error as it was raised, for the event log (it can hold the
    /// provider's answer; never shown in the overlay).
    public let detail: String

    public init(steps: LLMOperatorSteps, llm: LLMIdentity?, cause: LLMFailureCause, detail: String) {
        self.steps = steps
        self.llm = llm
        self.cause = cause
        self.detail = detail
    }

    public init(steps: LLMOperatorSteps, llm: LLMIdentity?, error: Error) {
        self.init(steps: steps, llm: llm, cause: LLMFailureCause(error), detail: error.localizedDescription)
    }

    /// One failure per model and cause: refine and translate failing for
    /// the same reason in one turn are told once ("Not refined or
    /// translated").
    public static func merged(_ failures: [LLMOperatorFailure]) -> [LLMOperatorFailure] {
        var merged: [LLMOperatorFailure] = []
        for failure in failures {
            if let index = merged.firstIndex(where: { $0.llm == failure.llm && $0.cause == failure.cause }) {
                merged[index].steps.formUnion(failure.steps)
            } else {
                merged.append(failure)
            }
        }
        return merged
    }
}

/// A language model left out of the session because it is not set up
/// correctly (an unsupported provider, a missing key or setting): the
/// session runs without it instead of not starting at all.
public struct LLMSetupProblem: Error, Sendable, Equatable {
    public let slot: LLMSlot
    /// The provider as set, e.g. "openai".
    public let provider: String
    /// Why, as the configuration said it.
    public let reason: String

    public init(slot: LLMSlot, provider: String, reason: String) {
        self.slot = slot
        self.provider = provider
        self.reason = reason
    }
}

// Both read the Mac app's settings (`UntypeUISettings`), which the iPhone does not have.
#if os(macOS)
public enum LLMSetup {
    /// The session configuration of the UI. When a language model is what
    /// keeps the configuration from resolving, or its client from being
    /// made, the session is configured without that model and each model
    /// left out is returned as a problem; a wrong LLM setting never stops
    /// dictation. Any other error is thrown as it is.
    public static func sessionConfig(
        settings: UntypeUISettings,
        resolve: ([String]) throws -> ResolvedConfig
    ) throws -> (config: ResolvedConfig, problems: [LLMSetupProblem]) {
        let arguments = try settings.sessionArguments()
        func attempt(without off: Set<LLMSlot>) -> Result<ResolvedConfig, Error> {
            do {
                let config = try resolve(arguments + overrides(leavingOut: off))
                try makeClients(config, leavingOut: off)
                return .success(config)
            } catch {
                return .failure(error)
            }
        }
        let original: Error
        switch attempt(without: []) {
        case .success(let config):
            return (config, [])
        case .failure(let error):
            original = error
        }
        // Each slot on its own, the others left out: the ones that still
        // fail are the ones to leave out.
        var off = Set<LLMSlot>()
        var problems: [LLMSetupProblem] = []
        for slot in LLMSlot.allCases {
            let others = Set(LLMSlot.allCases).subtracting([slot])
            if case .failure(let error) = attempt(without: others) {
                off.insert(slot)
                problems.append(LLMSetupProblem(
                    slot: slot,
                    provider: provider(of: slot, in: settings),
                    reason: message(error)
                ))
            }
        }
        guard !off.isEmpty, case .success(let config) = attempt(without: off) else {
            throw original
        }
        return (config, problems)
    }

    /// Session arguments that leave the slots out (the last value of a
    /// flag wins).
    static func overrides(leavingOut off: Set<LLMSlot>) -> [String] {
        var arguments: [String] = []
        if off.contains(.primary) {
            arguments.append("--no-refine")
        }
        if off.contains(.alternative) {
            arguments += ["--alt-llm-provider", "", "--alt-llm-model", ""]
        }
        if off.contains(.alternative2) {
            arguments += ["--alt2-llm-provider", "", "--alt2-llm-model", ""]
        }
        return arguments
    }

    /// Makes (and drops) the clients a session would make, which is where
    /// an unsupported provider fails. No request is sent.
    static func makeClients(_ config: ResolvedConfig, leavingOut off: Set<LLMSlot>) throws {
        var llms: [LLMConfig] = []
        if !off.contains(.primary) {
            llms.append(config.llm)
        }
        if !off.contains(.alternative), let alternative = config.alternativeLLM {
            llms.append(alternative)
        }
        if !off.contains(.alternative2), let alternative = config.alternativeLLM2 {
            llms.append(alternative)
        }
        for llm in llms {
            try LLMRefinerFactory.makeRefiner(config: llm)?.dispose()
        }
    }

    static func provider(of slot: LLMSlot, in settings: UntypeUISettings) -> String {
        let value: String
        switch slot {
        case .primary: value = settings.llmProvider
        case .alternative: value = settings.altLlmProvider
        case .alternative2: value = settings.alt2LlmProvider
        }
        return value.isEmpty ? slot.label : value
    }

    static func message(_ error: Error) -> String {
        (error as? UntypeError)?.message ?? error.localizedDescription
    }
}

/// Settings → Language Models → Check: one short request to a slot's
/// model, to tell whether it works before a turn needs it.
public enum LLMConnectionCheck {
    public enum Outcome: Sendable, Equatable {
        case works(LLMIdentity, milliseconds: Int)
        case failed(LLMIdentity, LLMFailureCause, detail: String)
        /// The configuration does not resolve, or the provider has no client.
        case notSetUp(provider: String, reason: String)
        /// An alternative slot with no provider.
        case notConfigured
    }

    /// The model a slot would call, from the settings and the keys
    /// (`AZURE_OPENAI_DEPLOYMENT` included), without sending anything.
    public static func identity(
        settings: UntypeUISettings,
        slot: LLMSlot,
        resolve: ([String]) throws -> ResolvedConfig
    ) -> Result<LLMIdentity?, LLMSetupProblem> {
        switch llmConfig(settings: settings, slot: slot, resolve: resolve) {
        case .success(let config):
            return .success(config.map { LLMIdentity(config: $0, slot: slot) })
        case .failure(let problem):
            return .failure(problem)
        }
    }

    public static func run(
        settings: UntypeUISettings,
        slot: LLMSlot,
        resolve: ([String]) throws -> ResolvedConfig,
        makeRefiner: (LLMConfig) throws -> TextRefining? = { try LLMRefinerFactory.makeRefiner(config: $0) }
    ) async -> Outcome {
        let config: LLMConfig
        switch llmConfig(settings: settings, slot: slot, resolve: resolve) {
        case .success(let resolved):
            guard let resolved else {
                return .notConfigured
            }
            config = resolved
        case .failure(let problem):
            return .notSetUp(provider: problem.provider, reason: problem.reason)
        }
        let identity = LLMIdentity(config: config, slot: slot)
        let refiner: TextRefining
        do {
            guard let made = try makeRefiner(config) else {
                return .notConfigured
            }
            refiner = made
        } catch {
            return .notSetUp(provider: config.provider.rawValue, reason: LLMSetup.message(error))
        }
        defer { refiner.dispose() }
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await refiner.refine("OK")
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            return .works(identity, milliseconds: elapsed)
        } catch {
            return .failed(identity, LLMFailureCause(error), detail: error.localizedDescription)
        }
    }

    /// The slot's configuration; the primary model is checked even while
    /// "Use a language model" is off. nil: an alternative slot with no
    /// provider.
    static func llmConfig(
        settings: UntypeUISettings,
        slot: LLMSlot,
        resolve: ([String]) throws -> ResolvedConfig
    ) -> Result<LLMConfig?, LLMSetupProblem> {
        let provider = LLMSetup.provider(of: slot, in: settings)
        do {
            var arguments = try settings.sessionArguments()
            // Only this slot: another slot's mistake must not fail the check.
            arguments += LLMSetup.overrides(leavingOut: Set(LLMSlot.allCases).subtracting([slot]))
            if slot == .primary {
                arguments.append("--refine")
            }
            let config = try resolve(arguments)
            switch slot {
            case .primary: return .success(config.llm)
            case .alternative: return .success(config.alternativeLLM)
            case .alternative2: return .success(config.alternativeLLM2)
            }
        } catch {
            return .failure(LLMSetupProblem(slot: slot, provider: provider, reason: LLMSetup.message(error)))
        }
    }

    /// The result in a few words, for the row next to the Check button.
    public static func summary(_ outcome: Outcome) -> String {
        switch outcome {
        case let .works(identity, milliseconds):
            return "Works · \(identity.provider.rawValue)/\(identity.model) · \(String(format: "%.1f", Double(milliseconds) / 1000)) s"
        case let .failed(identity, cause, _):
            return ProviderAccountAlert.causePhrase(cause, llm: identity)
        case let .notSetUp(provider, reason):
            return "\(provider) is not set up correctly: \(reason)"
        case .notConfigured:
            return "No provider set"
        }
    }

    /// What to do about a result that is not "works", for the line under
    /// it; nil when there is nothing to do.
    public static func advice(_ outcome: Outcome) -> String? {
        switch outcome {
        case .works, .notConfigured:
            return nil
        case let .notSetUp(_, reason):
            return reason
        case let .failed(identity, cause, detail):
            switch cause {
            case .keyRejected:
                return "Update \(identity.provider.apiKeyName ?? "the API key") in Permissions & Keys → Edit Keys…, then check again."
            case .modelNotFound:
                return identity.provider == .azureOpenAI
                    ? "Check the deployment name (AZURE_OPENAI_DEPLOYMENT, or the model above) and AZURE_OPENAI_ENDPOINT."
                    : "Check the model name above."
            case .rateLimited:
                return "Try again in a moment, or check the account's quota."
            case .network:
                return "Check the internet connection."
            case .timeout:
                return "Try again; the provider may be busy."
            case .requestRejected, .providerError, .unexpectedAnswer, .notConfigured, .unknown:
                return detail
            }
        }
    }
}
#endif
