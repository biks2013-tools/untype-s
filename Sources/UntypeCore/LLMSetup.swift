// Both read the Mac app's settings (`UntypeUISettings`), which the iPhone does not have.
#if os(macOS)
import Foundation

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
