import Foundation

/// What to tell the user when the speech provider refuses to work until they
/// act (empty balance, rejected key, missing configuration). Shown as a macOS
/// notification, a notice on the overlay and a row in History, so
/// the user learns it even with the untype window closed. Pure, so the text
/// and the rules are testable apart from the UI.
public struct ProviderAccountAlert: Equatable, Sendable {
    public let title: String
    public let body: String
    /// The few words the push-to-talk overlay has room for (two lines).
    public let short: String
    /// Groups repeats of the same problem, for `AlertThrottle`.
    public let key: String
    /// A second, smaller line on the overlay under `short`.
    public var detail: String? = nil
    /// Also a macOS notification (throttled). Off for passing problems
    /// (a timeout, a rate limit), which the overlay and History tell.
    public var notifies: Bool = true

    /// Nil for failures that clear up on their own (network, protocol):
    /// those keep the silent re-warm with backoff.
    public static func make(for failure: Error) -> ProviderAccountAlert? {
        guard let error = failure as? UntypeError else {
            return nil
        }
        let provider = providerName(code: error.code)
        switch error.exitCode {
        case .providerAuth where error.code.hasSuffix("_billing"):
            return billing(provider: provider)
        case .providerAuth:
            return ProviderAccountAlert(
                title: "untype can't transcribe",
                body: "\(provider) rejected the API key. Update it in Settings → Permissions & Keys, then press the hotkey again.",
                short: "\(provider) API key rejected",
                key: "\(error.code)"
            )
        case .configuration:
            return ProviderAccountAlert(
                title: "untype can't transcribe",
                body: "\(error.message) Fix it in Settings, then press the hotkey again.",
                short: "Setup needed in Settings",
                key: "\(error.code)"
            )
        default:
            return nil
        }
    }

    /// Meeting streams report Soniox errors as plain text; only a billing
    /// failure is recognised there.
    public static func make(forMeetingFailure message: String) -> ProviderAccountAlert? {
        guard isSonioxBillingMessage(message) else {
            return nil
        }
        return ProviderAccountAlert(
            title: "Meeting recording stopped",
            body: "Your Soniox balance is used up, so nothing could be transcribed. Add funds at console.soniox.com or switch provider in Settings.",
            short: "Soniox balance used up",
            key: "soniox_billing_meeting"
        )
    }

    private static func billing(provider: String) -> ProviderAccountAlert {
        ProviderAccountAlert(
            title: "untype can't transcribe",
            body: provider == "Soniox"
                ? "Your Soniox balance is used up. Add funds at console.soniox.com or switch provider in Settings, then press the hotkey again."
                : "Your \(provider) balance is used up. Add funds or switch provider in Settings, then press the hotkey again.",
            short: "\(provider) balance used up",
            key: "\(provider.lowercased())_billing"
        )
    }

    private static func providerName(code: String) -> String {
        if code.hasPrefix("soniox") { return "Soniox" }
        if code.hasPrefix("elevenlabs") { return "ElevenLabs" }
        if code.hasPrefix("google") { return "Google" }
        return "The speech provider"
    }
}

// MARK: - Language model steps (plan-085, FR-94)

extension ProviderAccountAlert {
    /// A language model step of a turn that did not run: the turn delivered
    /// the text as it stood before that step; this says so, why, and what
    /// to fix. `setupProblem`: the model was left out of the session
    /// because it is not set up correctly.
    public static func make(for failure: LLMOperatorFailure, setupProblem: LLMSetupProblem? = nil) -> ProviderAccountAlert {
        let steps = failure.steps
        let provider = failure.llm?.provider.displayName ?? "The language model"
        let delivered = "so the text was delivered as spoken, \(without(steps))"
        let short = headline(steps)
        let keyProvider = failure.llm?.provider.rawValue ?? "llm"
        var detail = causePhrase(failure.cause, llm: failure.llm)
        let body: String
        switch failure.cause {
        case .keyRejected(let status):
            let keyName = failure.llm?.provider.apiKeyName ?? "the API key"
            body = "\(provider) rejected the API key\(statusPhrase(status)), \(delivered). Update \(keyName) in Settings → Permissions & Keys → Edit Keys…, then press Check in Settings → Language Models."
        case .modelNotFound:
            if let llm = failure.llm, llm.provider == .azureOpenAI {
                body = "\(provider) has no deployment named \(llm.model) (HTTP 404), \(delivered). Check the deployment name (AZURE_OPENAI_DEPLOYMENT, or the model in Settings → Language Models) and AZURE_OPENAI_ENDPOINT."
            } else if let llm = failure.llm {
                body = "\(provider) has no model named \(llm.model) (HTTP 404), \(delivered). Fix the model in Settings → Language Models."
            } else {
                body = "The language model was not found (HTTP 404), \(delivered). Fix the model in Settings → Language Models."
            }
        case .rateLimited:
            body = "\(provider) refused the request: a rate limit or the account's quota was reached (HTTP 429), \(delivered). Try again in a moment, or check the account's quota."
        case .requestRejected(let status):
            body = "\(provider) refused the request (HTTP \(status)), \(delivered). The provider's answer is in the event log."
        case .providerError(let status):
            body = "\(provider) answered with an error\(statusPhrase(status)), \(delivered). Try again; if it keeps failing, the provider's answer is in the event log."
        case .timeout:
            body = "\(provider) did not answer in time, \(delivered)."
        case .network:
            body = "\(provider) could not be reached, \(delivered). Check the internet connection."
        case .unexpectedAnswer:
            body = "\(provider) answered in a form untype could not read, \(delivered)."
        case .notConfigured:
            if let setupProblem {
                detail = "\(setupProblem.provider) is not set up correctly"
                body = "\(setupProblem.provider) is not set up correctly (\(setupProblem.reason)), \(delivered). Fix it in Settings → Language Models."
            } else {
                detail = "Language model is off"
                body = "\(stepNames(steps)) is on but the language model is off (Settings → Language Models → Use a language model), \(delivered)."
            }
        case .unknown:
            body = "\(provider) failed (\(failure.detail)), \(delivered)."
        }
        let notifies = failure.cause == .notConfigured ? setupProblem != nil : failure.cause.needsFix
        let key = failure.cause == .notConfigured && setupProblem != nil
            ? setupKey(setupProblem!)
            : "llm_\(failure.cause.tag)_\(keyProvider)"
        return ProviderAccountAlert(
            title: title(steps),
            body: body,
            short: short,
            key: key,
            detail: detail,
            notifies: notifies
        )
    }

    /// A language model left out of the session: what no longer runs and
    /// how to bring it back. Told when the session starts with it left out.
    public static func make(forSetupProblem problem: LLMSetupProblem) -> ProviderAccountAlert {
        let off: String
        switch problem.slot {
        case .primary: off = "Refine, translate and Ask are off"
        case .alternative: off = "The Alternative operator is off"
        case .alternative2: off = "The second alternative is off"
        }
        return ProviderAccountAlert(
            title: "untype: \(problem.provider) is not set up correctly",
            body: "\(problem.provider) (the \(problem.slot.label)) is not set up correctly: \(problem.reason) \(off) until it is fixed in Settings → Language Models; dictation works as usual.",
            short: "\(problem.provider) is not set up correctly",
            key: setupKey(problem),
            detail: off,
            notifies: true
        )
    }

    /// The cause in a few words: the overlay's second line and the result
    /// of Check in Settings.
    public static func causePhrase(_ cause: LLMFailureCause, llm: LLMIdentity?) -> String {
        let provider = llm?.provider.displayName ?? "Language model"
        switch cause {
        case .keyRejected(let status):
            return "\(provider) key rejected\(statusPhrase(status))"
        case .modelNotFound:
            return llm.map { "\(provider) \($0.modelPhrase) not found" } ?? "Model not found"
        case .rateLimited:
            return "\(provider) rate limit or quota reached"
        case .requestRejected(let status):
            return "\(provider) refused the request (HTTP \(status))"
        case .providerError(let status):
            return "\(provider) error\(statusPhrase(status))"
        case .timeout:
            return "\(provider) did not answer in time"
        case .network:
            return "No connection to \(provider)"
        case .unexpectedAnswer:
            return "Unexpected answer from \(provider)"
        case .notConfigured:
            return "Language model is off"
        case .unknown:
            return "\(provider) failed"
        }
    }

    private static func setupKey(_ problem: LLMSetupProblem) -> String {
        "llm_setup_\(problem.slot.rawValue)_\(problem.provider)"
    }

    private static func statusPhrase(_ status: Int?) -> String {
        status.map { " (HTTP \($0))" } ?? ""
    }

    private static func headline(_ steps: LLMOperatorSteps) -> String {
        if steps.contains(.ask) {
            return "No answer"
        }
        if steps.contains(.refine), steps.contains(.translate) {
            return "Not refined or translated"
        }
        return steps.contains(.translate) ? "Not translated" : "Not refined"
    }

    private static func title(_ steps: LLMOperatorSteps) -> String {
        if steps.contains(.ask) {
            return "untype got no answer"
        }
        if steps.contains(.refine), steps.contains(.translate) {
            return "untype could not refine or translate"
        }
        return steps.contains(.translate) ? "untype could not translate" : "untype could not refine"
    }

    private static func without(_ steps: LLMOperatorSteps) -> String {
        if steps.contains(.ask) {
            return "without an answer"
        }
        if steps.contains(.refine), steps.contains(.translate) {
            return "without refinement or translation"
        }
        return steps.contains(.translate) ? "without translation" : "without refinement"
    }

    private static func stepNames(_ steps: LLMOperatorSteps) -> String {
        var names: [String] = []
        if steps.contains(.ask) { names.append("Ask") }
        if steps.contains(.refine) { names.append("Refine") }
        if steps.contains(.translate) { names.append("Translate") }
        return names.isEmpty ? "A language model step" : names.joined(separator: " and ")
    }
}

/// At most one alert per key in `interval`, so a user pressing the hotkey
/// several times in a row is told once, not once per press.
public struct AlertThrottle: Sendable {
    public let interval: TimeInterval
    private var lastShown: [String: Date] = [:]

    public init(interval: TimeInterval = 30) {
        self.interval = interval
    }

    public mutating func shouldShow(_ key: String, now: Date = Date()) -> Bool {
        if let last = lastShown[key], now.timeIntervalSince(last) < interval {
            return false
        }
        lastShown[key] = now
        return true
    }
}
