#if os(macOS)
import Foundation

public struct UntypeUISettings: Codable, Equatable, Sendable {
    public var provider: String
    public var model: String
    public var languages: [String]
    public var sampleRate: Int
    public var endpointDetection: Bool
    public var quickClose: Bool
    public var protocolMode: String
    public var refine: Bool
    public var translate: Bool
    public var clipboard: Bool
    public var focusedInput: Bool
    /// Ask operator: the dictated text is a request to the LLM, whose answer
    /// replaces it.
    public var ask: Bool
    /// Follow-up operator: Ask also sends the conversation so far.
    public var followup: Bool
    /// Selection operator: include the text selected in the active app.
    public var selection: Bool
    /// Alternative operator: refine, translate and Ask use the alternative LLM.
    public var alternative: Bool
    /// Screenshot operator: a screenshot of the active app's window goes with
    /// the request and is copied to the clipboard.
    public var screenshot: Bool
    /// Window text operator: the text of the active app's window goes with
    /// the request as reference.
    public var windowText: Bool
    /// `material` or `context` (see `SelectionRole`).
    public var selectionRole: String
    /// Operators (by `OperatorKey` raw value) that switch off again after
    /// each push-to-talk turn; the others stay as set until changed.
    public var perTurnOperators: [String]
    public var translationPolicy: String
    public var llmEnabled: Bool
    public var llmProvider: String
    public var llmModel: String
    public var llmStreaming: Bool
    /// Spoken commands (`command …`, `command send`, `command cancel`,
    /// `literal phrase`, the guard phrase). Off: everything spoken is text.
    public var voiceCommands: Bool
    /// The alternative LLMs (empty: not configured in the UI). The
    /// Alternative operator (L) uses the first; Push-to-Act can pick either.
    public var altLlmProvider: String
    public var altLlmModel: String
    public var alt2LlmProvider: String
    public var alt2LlmModel: String
    public var apiKeyName: String
    public var apiKeyStatus: String
    public var expiryStatus: String
    public var storageStatus: String
    public var inputStatus: String
    public var microphoneStatus: String
    public var accessibilityStatus: String
    public var hotkeyEnabled: Bool
    public var hotkey: String
    /// Selection hotkey: processes the text selected in the active app with
    /// the active refine/translate/Ask operators and replaces it (no
    /// recording). Independent of push-to-talk.
    public var selectionHotkeyEnabled: Bool
    public var selectionHotkey: String
    public var windowWidth: Double
    public var windowHeight: Double
    public var monitorSidebarExpanded: Bool
    public var settingsExpanded: Bool
    public var selectedMonitorTab: String
    public var selectedEventsFilter: String
    public var compactWindow: Bool
    public var appearance: String
    /// The push-to-talk overlay stays on screen when not dictating, so its
    /// operator chips can be clicked at any time.
    public var overlayAlwaysVisible: Bool
    /// Push-to-Act's remembered choices (nil until the first Push-to-Act run).
    public var pushToAct: PushToActPreferences? = nil
    /// Where the user dragged the overlay (nil: bottom centre of the screen
    /// under the mouse).
    public var overlayPosition: UntypeOverlayPosition? = nil
    /// Master switch of the experimental operators (`OperatorKey.experimental`).
    /// Off: they are not offered anywhere and are kept switched off.
    public var experimentalOperators: Bool = false
    /// Push-to-talk connection to the speech provider. Soniox bills a
    /// realtime stream for every second it is open, also when only silence
    /// is sent, so a session kept warm all the time costs many times the
    /// dictation itself. 0: connect on the press and close after the turn
    /// (cheapest; the first ~0.7 s of a turn are buffered locally while the
    /// stream connects). N > 0: keep the stream open N seconds after each
    /// turn. `alwaysWarm` (-1): keep it open all the time (the old behaviour).
    public var pushToTalkWarmSeconds: Int = 0
    public static let alwaysWarm = -1
    public static let pushToTalkWarmChoices = [0, 30, 120, 300, UntypeUISettings.alwaysWarm]
    /// Meeting recording: transcript language, auto-stop, folder.
    public var meeting: MeetingPreferences = MeetingPreferences()
    /// Operator chips (letters, e.g. "R", "I") the idle overlay shows at
    /// rest; empty: all of them.
    public var pinnedOperators: [String] = []
    /// Hands-free turns: who ends the sentences.
    public var handsFree: HandsFreePreferences = HandsFreePreferences()
    /// Only my voice: the filter and the learned loudness of the user.
    public var voiceFilter: VoiceFilterPreferences = VoiceFilterPreferences()
    /// Low Soniox balance warning: the dollar amount to warn below.
    public var balanceAlert: BalanceAlertPreferences = BalanceAlertPreferences()

    /// The overlay's operator letters, in chip order.
    public static let operatorLetters = ["R", "T", "A", "F", "S", "L", "W", "X", "C", "I"]

    /// Known letters only, upper case, in chip order, once each.
    static func normalizePinnedOperators(_ letters: [String]) throws -> [String] {
        let wanted = Set(letters.map { $0.uppercased() })
        if let unknown = wanted.subtracting(operatorLetters).sorted().first {
            throw UntypeError.invalidConfiguration("Unknown operator in pinnedOperators: \(unknown). Use \(operatorLetters.joined(separator: ", ")).")
        }
        return operatorLetters.filter(wanted.contains)
    }

    public static let `default` = UntypeUISettings(
        provider: STTProvider.soniox.rawValue,
        model: STTProvider.soniox.defaultModel,
        languages: ["el", "en"],
        sampleRate: 16_000,
        endpointDetection: true,
        quickClose: false,
        protocolMode: "dictation",
        refine: false,
        translate: false,
        clipboard: false,
        focusedInput: false,
        ask: false,
        followup: false,
        selection: false,
        alternative: false,
        screenshot: false,
        windowText: false,
        selectionRole: SelectionRole.material.rawValue,
        perTurnOperators: UntypeUISettings.defaultPerTurnOperators,
        translationPolicy: TranslationPolicy.opposite.rawValue,
        llmEnabled: true,
        llmProvider: LLMProvider.azureOpenAI.rawValue,
        llmModel: "gpt-5.4",
        llmStreaming: false,
        voiceCommands: true,
        altLlmProvider: "",
        altLlmModel: "",
        alt2LlmProvider: "",
        alt2LlmModel: "",
        apiKeyName: "SONIOX_API_KEY",
        apiKeyStatus: "unknown",
        expiryStatus: "not set",
        storageStatus: "resolved config",
        inputStatus: "Off",
        microphoneStatus: "unknown",
        accessibilityStatus: "unknown",
        hotkeyEnabled: false,
        hotkey: "Control+`",
        selectionHotkeyEnabled: true,
        selectionHotkey: UntypeUISettings.defaultSelectionHotkey,
        windowWidth: 1180,
        windowHeight: 760,
        monitorSidebarExpanded: true,
        settingsExpanded: true,
        selectedMonitorTab: "history",
        selectedEventsFilter: "all",
        compactWindow: false,
        appearance: "system",
        overlayAlwaysVisible: false
    )

    public static let defaultSelectionHotkey = "Control+Option+`"

    public func normalized() throws -> UntypeUISettings {
        let provider = try normalizeProvider(provider)
        let languages = try normalizeLanguages(languages)
        let protocolMode = try normalizeProtocolMode(protocolMode)
        let translationPolicy = try normalizeTranslationPolicy(translationPolicy)
        let llmProvider = try normalizeLLMProvider(llmProvider)
        // A model its provider has replaced gives way to the successor.
        let model = STTProvider.currentModel(for: try normalizeNonEmpty(model, field: "model"))
        let llmModel = try normalizeNonEmpty(llmModel, field: "llmModel")
        let hotkey = try normalizeHotkey(hotkey)
        let selectionHotkey = try normalizeHotkey(selectionHotkey)
        if selectionHotkeyEnabled, hotkeyIdentity(selectionHotkey) == hotkeyIdentity(hotkey) {
            throw UntypeError.invalidConfiguration("selectionHotkey must differ from the push-to-talk hotkey (\(hotkey)).")
        }
        let selectedMonitorTab = try normalizeMonitorTab(selectedMonitorTab)
        guard (8_000...48_000).contains(sampleRate) else {
            throw UntypeError.invalidConfiguration("sampleRate must be an integer between 8000 and 48000. Got: \(sampleRate).")
        }
        guard windowWidth >= 860 else {
            throw UntypeError.invalidConfiguration("windowWidth must be at least 860. Got: \(windowWidth).")
        }
        guard windowHeight >= 620 else {
            throw UntypeError.invalidConfiguration("windowHeight must be at least 620. Got: \(windowHeight).")
        }

        var next = self
        next.provider = provider
        next.model = model
        next.languages = languages
        next.sampleRate = sampleRate
        next.protocolMode = protocolMode
        next.translationPolicy = translationPolicy
        next.llmProvider = llmProvider
        next.llmModel = llmModel
        next.hotkey = hotkey
        next.selectionHotkey = selectionHotkey
        next.selectedMonitorTab = selectedMonitorTab
        next.selectedEventsFilter = try normalizeEventsFilter(selectedEventsFilter)
        next.appearance = try normalizeAppearance(appearance)
        next.selectionRole = try normalizeSelectionRole(selectionRole)
        next.perTurnOperators = try normalizePerTurnOperators(perTurnOperators)
        next.pinnedOperators = try Self.normalizePinnedOperators(pinnedOperators)
        let altProvider = altLlmProvider.trimmingCharacters(in: .whitespacesAndNewlines)
        next.altLlmProvider = altProvider.isEmpty ? "" : try normalizeLLMProvider(altProvider)
        next.altLlmModel = altLlmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let alt2Provider = alt2LlmProvider.trimmingCharacters(in: .whitespacesAndNewlines)
        next.alt2LlmProvider = alt2Provider.isEmpty ? "" : try normalizeLLMProvider(alt2Provider)
        next.alt2LlmModel = alt2LlmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        next.apiKeyName = try sttProvider(provider).apiKeyEnvName
        next.apiKeyStatus = nonEmptyStatus(apiKeyStatus, fallback: "unknown")
        next.expiryStatus = nonEmptyStatus(expiryStatus, fallback: "not set")
        next.storageStatus = nonEmptyStatus(storageStatus, fallback: "resolved config")
        next.inputStatus = focusedInput ? "Ready" : "Off"
        next.microphoneStatus = nonEmptyStatus(microphoneStatus, fallback: "unknown")
        next.accessibilityStatus = nonEmptyStatus(accessibilityStatus, fallback: "unknown")
        if !experimentalOperators {
            next.followup = false
            next.selection = false
            next.screenshot = false
            next.windowText = false
        }
        return next
    }

    public func merged(_ patch: UntypeUISettingsPatch) throws -> UntypeUISettings {
        var next = self
        if let provider = patch.provider {
            next.provider = provider
        }
        if let model = patch.model {
            next.model = model
        }
        if let languages = patch.languages {
            next.languages = languages
        }
        if let sampleRate = patch.sampleRate {
            next.sampleRate = sampleRate
        }
        if let endpointDetection = patch.endpointDetection {
            next.endpointDetection = endpointDetection
        }
        if let quickClose = patch.quickClose {
            next.quickClose = quickClose
        }
        if let protocolMode = patch.protocolMode {
            next.protocolMode = protocolMode
        }
        if let refine = patch.refine {
            next.refine = refine
        }
        if let translate = patch.translate {
            next.translate = translate
        }
        if let clipboard = patch.clipboard {
            next.clipboard = clipboard
        }
        if let focusedInput = patch.focusedInput {
            next.focusedInput = focusedInput
        }
        if let ask = patch.ask {
            next.ask = ask
        }
        if let followup = patch.followup {
            next.followup = followup
        }
        if let selection = patch.selection {
            next.selection = selection
        }
        if let alternative = patch.alternative {
            next.alternative = alternative
        }
        if let screenshot = patch.screenshot {
            next.screenshot = screenshot
        }
        if let windowText = patch.windowText {
            next.windowText = windowText
        }
        if let selectionRole = patch.selectionRole {
            next.selectionRole = selectionRole
        }
        if let perTurnOperators = patch.perTurnOperators {
            next.perTurnOperators = perTurnOperators
        }
        if let translationPolicy = patch.translationPolicy {
            next.translationPolicy = translationPolicy
        }
        if let llmEnabled = patch.llmEnabled {
            next.llmEnabled = llmEnabled
        }
        if let llmProvider = patch.llmProvider {
            next.llmProvider = llmProvider
        }
        if let llmModel = patch.llmModel {
            next.llmModel = llmModel
        }
        if let llmStreaming = patch.llmStreaming {
            next.llmStreaming = llmStreaming
        }
        if let voiceCommands = patch.voiceCommands {
            next.voiceCommands = voiceCommands
        }
        if let altLlmProvider = patch.altLlmProvider {
            next.altLlmProvider = altLlmProvider
        }
        if let altLlmModel = patch.altLlmModel {
            next.altLlmModel = altLlmModel
        }
        if let alt2LlmModel = patch.alt2LlmModel {
            next.alt2LlmModel = alt2LlmModel
        }
        if let alt2LlmProvider = patch.alt2LlmProvider {
            next.alt2LlmProvider = alt2LlmProvider
        }
        if patch.resetOverlayPosition == true {
            next.overlayPosition = nil
        } else if let overlayPosition = patch.overlayPosition {
            next.overlayPosition = overlayPosition
        }
        if let pushToAct = patch.pushToAct {
            next.pushToAct = pushToAct
        }
        if let hotkeyEnabled = patch.hotkeyEnabled {
            next.hotkeyEnabled = hotkeyEnabled
        }
        if let hotkey = patch.hotkey {
            next.hotkey = hotkey
        }
        if let selectionHotkeyEnabled = patch.selectionHotkeyEnabled {
            next.selectionHotkeyEnabled = selectionHotkeyEnabled
        }
        if let selectionHotkey = patch.selectionHotkey {
            next.selectionHotkey = selectionHotkey
        }
        if let windowWidth = patch.windowWidth {
            next.windowWidth = windowWidth
        }
        if let windowHeight = patch.windowHeight {
            next.windowHeight = windowHeight
        }
        if let monitorSidebarExpanded = patch.monitorSidebarExpanded {
            next.monitorSidebarExpanded = monitorSidebarExpanded
        }
        if let settingsExpanded = patch.settingsExpanded {
            next.settingsExpanded = settingsExpanded
        }
        if let selectedMonitorTab = patch.selectedMonitorTab {
            next.selectedMonitorTab = selectedMonitorTab
        }
        if let selectedEventsFilter = patch.selectedEventsFilter {
            next.selectedEventsFilter = selectedEventsFilter
        }
        if let compactWindow = patch.compactWindow {
            next.compactWindow = compactWindow
        }
        if let appearance = patch.appearance {
            next.appearance = appearance
        }
        if let overlayAlwaysVisible = patch.overlayAlwaysVisible {
            next.overlayAlwaysVisible = overlayAlwaysVisible
        }
        if let experimentalOperators = patch.experimentalOperators {
            next.experimentalOperators = experimentalOperators
        }
        if let pushToTalkWarmSeconds = patch.pushToTalkWarmSeconds {
            next.pushToTalkWarmSeconds = max(UntypeUISettings.alwaysWarm, pushToTalkWarmSeconds)
        }
        if let handsFree = patch.handsFree {
            next.handsFree = handsFree
        }
        if let voiceFilter = patch.voiceFilter {
            next.voiceFilter = voiceFilter
        }
        if let balanceAlert = patch.balanceAlert {
            next.balanceAlert = balanceAlert
        }
        if let meeting = patch.meeting {
            next.meeting = meeting
        }
        if let pinnedOperators = patch.pinnedOperators {
            next.pinnedOperators = pinnedOperators
        }
        return try next.normalized()
    }

    public func sessionArguments() throws -> [String] {
        let normalized = try normalized()
        var args = [
            "--stt-provider", normalized.provider,
            "--model", normalized.model,
            "--sample-rate", String(normalized.sampleRate),
            normalized.quickClose ? "--quick-close" : "--no-quick-close",
            normalized.endpointDetection ? "--endpoint-detection" : "--no-endpoint-detection",
            "--interaction-mode", normalized.protocolMode,
            "--refine-default", normalized.refine ? "on" : "off",
            "--translate-default", normalized.translate ? "on" : "off",
            "--clipboard-default", normalized.clipboard ? "on" : "off",
            "--input-default", normalized.focusedInput ? "on" : "off",
            "--ask-default", normalized.ask ? "on" : "off",
            "--followup-default", normalized.followup ? "on" : "off",
            "--selection-default", normalized.selection ? "on" : "off",
            "--alternative-default", normalized.alternative ? "on" : "off",
            "--screenshot-default", normalized.screenshot ? "on" : "off",
            "--windowtext-default", normalized.windowText ? "on" : "off",
            "--translation-policy", normalized.translationPolicy,
            normalized.llmEnabled ? "--refine" : "--no-refine",
            normalized.llmStreaming ? "--llm-streaming" : "--no-llm-streaming",
            normalized.voiceCommands ? "--voice-commands" : "--no-voice-commands",
            "--llm-provider", normalized.llmProvider,
            "--llm-model", normalized.llmModel
        ]
        if !normalized.altLlmProvider.isEmpty, !normalized.altLlmModel.isEmpty {
            args += ["--alt-llm-provider", normalized.altLlmProvider, "--alt-llm-model", normalized.altLlmModel]
        }
        if !normalized.alt2LlmProvider.isEmpty, !normalized.alt2LlmModel.isEmpty {
            args += ["--alt2-llm-provider", normalized.alt2LlmProvider, "--alt2-llm-model", normalized.alt2LlmModel]
        }
        for language in normalized.languages {
            args += ["--language", language]
        }
        return args
    }

    public func refreshingCredentialStatus(
        cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        home: URL = FileManager.default.untypeHomeDirectory,
        shell: [String: String] = ProcessInfo.processInfo.environment,
        permissionStatus: @Sendable () -> UntypePermissionStatus = UntypePermissionStatus.current
    ) -> UntypeUISettings {
        var next = (try? normalized()) ?? self
        guard let provider = try? sttProvider(next.provider) else {
            next.apiKeyStatus = "unknown"
            return next
        }
        let keyName = provider.apiKeyEnvName
        let expiryName = provider.apiKeyExpiryEnvName
        next.apiKeyName = keyName
        do {
            let chain = try EnvChain(cwd: cwd, home: home, shell: shell)
            if let key = chain.get(keyName) {
                next.apiKeyStatus = "configured"
                next.storageStatus = uiSourceLabel(key.source)
            } else {
                next.apiKeyStatus = "missing"
                next.storageStatus = "not found"
            }
            next.expiryStatus = chain.get(expiryName)?.value ?? "not set"
        } catch {
            next.apiKeyStatus = "unknown"
            next.storageStatus = error.localizedDescription
            next.expiryStatus = "unknown"
        }
        next.inputStatus = next.focusedInput ? "Ready" : "Off"
        let permissions = permissionStatus()
        next.microphoneStatus = permissions.microphone
        next.accessibilityStatus = permissions.accessibility
        return next
    }
}

public struct UntypeUISettingsPatch: Sendable, Equatable {
    public var provider: String?
    public var model: String?
    public var languages: [String]?
    public var sampleRate: Int?
    public var endpointDetection: Bool?
    public var quickClose: Bool?
    public var protocolMode: String?
    public var refine: Bool?
    public var translate: Bool?
    public var clipboard: Bool?
    public var focusedInput: Bool?
    public var ask: Bool?
    public var followup: Bool?
    public var selection: Bool?
    public var alternative: Bool?
    public var screenshot: Bool?
    public var windowText: Bool?
    public var selectionRole: String?
    public var perTurnOperators: [String]?
    public var translationPolicy: String?
    public var llmEnabled: Bool?
    public var llmProvider: String?
    public var llmModel: String?
    public var llmStreaming: Bool?
    public var voiceCommands: Bool?
    public var altLlmProvider: String?
    public var altLlmModel: String?
    public var alt2LlmProvider: String?
    public var alt2LlmModel: String?
    public var hotkeyEnabled: Bool?
    public var hotkey: String?
    public var selectionHotkeyEnabled: Bool?
    public var selectionHotkey: String?
    public var windowWidth: Double?
    public var windowHeight: Double?
    public var monitorSidebarExpanded: Bool?
    public var settingsExpanded: Bool?
    public var selectedMonitorTab: String?
    public var selectedEventsFilter: String?
    public var compactWindow: Bool?
    public var appearance: String?
    public var overlayAlwaysVisible: Bool?
    public var pushToAct: PushToActPreferences?
    public var overlayPosition: UntypeOverlayPosition?
    /// true: forget `overlayPosition` (back to the default place).
    public var resetOverlayPosition: Bool?
    public var experimentalOperators: Bool?
    public var pushToTalkWarmSeconds: Int?
    public var meeting: MeetingPreferences?
    public var handsFree: HandsFreePreferences?
    public var voiceFilter: VoiceFilterPreferences?
    public var balanceAlert: BalanceAlertPreferences?
    public var pinnedOperators: [String]?

    public init(
        provider: String? = nil,
        model: String? = nil,
        languages: [String]? = nil,
        sampleRate: Int? = nil,
        endpointDetection: Bool? = nil,
        quickClose: Bool? = nil,
        protocolMode: String? = nil,
        refine: Bool? = nil,
        translate: Bool? = nil,
        clipboard: Bool? = nil,
        focusedInput: Bool? = nil,
        ask: Bool? = nil,
        followup: Bool? = nil,
        selection: Bool? = nil,
        alternative: Bool? = nil,
        screenshot: Bool? = nil,
        windowText: Bool? = nil,
        selectionRole: String? = nil,
        perTurnOperators: [String]? = nil,
        translationPolicy: String? = nil,
        llmEnabled: Bool? = nil,
        llmProvider: String? = nil,
        llmModel: String? = nil,
        llmStreaming: Bool? = nil,
        voiceCommands: Bool? = nil,
        altLlmProvider: String? = nil,
        altLlmModel: String? = nil,
        alt2LlmProvider: String? = nil,
        alt2LlmModel: String? = nil,
        hotkeyEnabled: Bool? = nil,
        hotkey: String? = nil,
        selectionHotkeyEnabled: Bool? = nil,
        selectionHotkey: String? = nil,
        windowWidth: Double? = nil,
        windowHeight: Double? = nil,
        monitorSidebarExpanded: Bool? = nil,
        settingsExpanded: Bool? = nil,
        selectedMonitorTab: String? = nil,
        selectedEventsFilter: String? = nil,
        compactWindow: Bool? = nil,
        appearance: String? = nil,
        overlayAlwaysVisible: Bool? = nil,
        pushToAct: PushToActPreferences? = nil,
        overlayPosition: UntypeOverlayPosition? = nil,
        resetOverlayPosition: Bool? = nil,
        experimentalOperators: Bool? = nil,
        pushToTalkWarmSeconds: Int? = nil,
        meeting: MeetingPreferences? = nil,
        pinnedOperators: [String]? = nil,
        handsFree: HandsFreePreferences? = nil,
        voiceFilter: VoiceFilterPreferences? = nil,
        balanceAlert: BalanceAlertPreferences? = nil
    ) {
        self.provider = provider
        self.model = model
        self.languages = languages
        self.sampleRate = sampleRate
        self.endpointDetection = endpointDetection
        self.quickClose = quickClose
        self.protocolMode = protocolMode
        self.refine = refine
        self.translate = translate
        self.clipboard = clipboard
        self.focusedInput = focusedInput
        self.ask = ask
        self.followup = followup
        self.selection = selection
        self.alternative = alternative
        self.screenshot = screenshot
        self.windowText = windowText
        self.selectionRole = selectionRole
        self.perTurnOperators = perTurnOperators
        self.translationPolicy = translationPolicy
        self.llmEnabled = llmEnabled
        self.llmProvider = llmProvider
        self.llmModel = llmModel
        self.llmStreaming = llmStreaming
        self.voiceCommands = voiceCommands
        self.altLlmProvider = altLlmProvider
        self.altLlmModel = altLlmModel
        self.alt2LlmProvider = alt2LlmProvider
        self.alt2LlmModel = alt2LlmModel
        self.hotkeyEnabled = hotkeyEnabled
        self.hotkey = hotkey
        self.selectionHotkeyEnabled = selectionHotkeyEnabled
        self.selectionHotkey = selectionHotkey
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.monitorSidebarExpanded = monitorSidebarExpanded
        self.settingsExpanded = settingsExpanded
        self.selectedMonitorTab = selectedMonitorTab
        self.selectedEventsFilter = selectedEventsFilter
        self.compactWindow = compactWindow
        self.appearance = appearance
        self.overlayAlwaysVisible = overlayAlwaysVisible
        self.pushToAct = pushToAct
        self.overlayPosition = overlayPosition
        self.resetOverlayPosition = resetOverlayPosition
        self.experimentalOperators = experimentalOperators
        self.pushToTalkWarmSeconds = pushToTalkWarmSeconds
        self.meeting = meeting
        self.handsFree = handsFree
        self.voiceFilter = voiceFilter
        self.balanceAlert = balanceAlert
        self.pinnedOperators = pinnedOperators
    }
}

/// The overlay's bottom-left corner in global screen coordinates (points).
public struct UntypeOverlayPosition: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

extension UntypeUISettings {
    /// The hotkey monitor must NOT be reconfigured for unrelated settings
    /// changes: reconfiguration tears down the event tap / Carbon hotkey and
    /// resets the shared pressed state, which permanently swallows the release
    /// event of a push-to-talk key held during the change (e.g. an operator
    /// toggle while dictating).
    public static func hotkeyMonitorConfigurationChanged(
        previous: UntypeUISettings,
        next: UntypeUISettings
    ) -> Bool {
        previous.hotkey != next.hotkey || previous.hotkeyEnabled != next.hotkeyEnabled
            || previous.selectionHotkey != next.selectionHotkey
            || previous.selectionHotkeyEnabled != next.selectionHotkeyEnabled
    }
}

public struct UntypeUIControlAvailability: Sendable, Equatable {
    public let sessionShapingControlsEnabled: Bool
    public let protocolOperatorControlsEnabled: Bool

    public init(isSessionActive: Bool) {
        sessionShapingControlsEnabled = !isSessionActive
        protocolOperatorControlsEnabled = true
    }
}

public enum UntypeUIAudioStatusFormatter {
    public static func label(for snapshot: AudioActivitySnapshot) -> String {
        let percent = Int((snapshot.peak * 100).rounded())
        if snapshot.mutedByGate {
            return "muted by push-to-talk \(percent)%"
        }
        if percent <= 1 {
            return "silent \(percent)%"
        }
        return "active \(percent)%"
    }
}

public struct UntypeUISettingsLoadResult: Sendable, Equatable {
    public let settings: UntypeUISettings
    public let errorMessage: String?

    public init(settings: UntypeUISettings, errorMessage: String? = nil) {
        self.settings = settings
        self.errorMessage = errorMessage
    }
}

public enum UntypeUISettingsStore {
    public static func path(home: URL = FileManager.default.untypeHomeDirectory) -> URL {
        home
            .appendingPathComponent(".tool-agents")
            .appendingPathComponent("untype")
            .appendingPathComponent("ui-state.json")
    }

    public static func loadForUI(
        cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        home: URL = FileManager.default.untypeHomeDirectory,
        shell: [String: String] = ProcessInfo.processInfo.environment,
        permissionStatus: @Sendable () -> UntypePermissionStatus = UntypePermissionStatus.current
    ) -> UntypeUISettingsLoadResult {
        let persisted: UntypeUISettings?
        do {
            persisted = try loadIfExists(home: home)
        } catch {
            return UntypeUISettingsLoadResult(
                settings: UntypeUISettings.default.refreshingCredentialStatus(
                    cwd: cwd,
                    home: home,
                    shell: shell,
                    permissionStatus: permissionStatus
                ),
                errorMessage: settingsDiagnosticLine(error)
            )
        }

        let current = persisted ?? UntypeUISettings.default
        let argv = (try? persisted?.sessionArguments()) ?? []
        do {
            let settings = try settingsFromConfiguration(
                argv: argv,
                current: current,
                cwd: cwd,
                home: home,
                shell: shell,
                validateLLMProviderConfig: true,
                permissionStatus: permissionStatus
            )
            return UntypeUISettingsLoadResult(settings: settings)
        } catch {
            let strictError = error
            do {
                let settings = try settingsFromConfiguration(
                    argv: argv,
                    current: current,
                    cwd: cwd,
                    home: home,
                    shell: shell,
                    validateLLMProviderConfig: false,
                    permissionStatus: permissionStatus
                )
                return UntypeUISettingsLoadResult(
                    settings: settings,
                    errorMessage: settingsDiagnosticLine(strictError)
                )
            } catch {
                return UntypeUISettingsLoadResult(
                    settings: current.refreshingCredentialStatus(
                        cwd: cwd,
                        home: home,
                        shell: shell,
                        permissionStatus: permissionStatus
                    ),
                    errorMessage: settingsDiagnosticLine(strictError)
                )
            }
        }
    }

    public static func loadIfExists(home: URL = FileManager.default.untypeHomeDirectory) throws -> UntypeUISettings? {
        let url = path(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try load(home: home)
    }

    public static func load(home: URL = FileManager.default.untypeHomeDirectory) throws -> UntypeUISettings {
        let url = path(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return UntypeUISettings.default
        }
        do {
            let data = try Data(contentsOf: url)
            let file = try JSONDecoder().decode(PersistedUIStateFile.self, from: data)
            guard file.version == 1 else {
                throw UntypeError.invalidConfiguration("Invalid UI settings state at \(url.path): version must be 1. Delete or fix \(url.path).")
            }
            guard let settings = file.settings else {
                if let pushToTalk = file.pushToTalk {
                    return try UntypeUISettings.default.merged(UntypeUISettingsPatch(
                        hotkeyEnabled: pushToTalk.enabled,
                        hotkey: pushToTalk.hotkey
                    ))
                }
                throw UntypeError.invalidConfiguration("Invalid UI settings state at \(url.path): settings or push_to_talk must be present. Delete or fix \(url.path).")
            }
            return try settings.toRuntimeSettings(path: url.path).normalized()
        } catch let error as UntypeError {
            throw error
        } catch {
            throw UntypeError.invalidConfiguration("Failed to parse UI settings state at \(url.path): \(error.localizedDescription)")
        }
    }

    public static func save(_ settings: UntypeUISettings, home: URL = FileManager.default.untypeHomeDirectory) throws {
        let normalized = try settings.normalized()
        let url = path(home: home)
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let file = PersistedUIStateFile(
                version: 1,
                savedAt: iso8601Now(),
                settings: PersistedUISettings(settings: normalized),
                pushToTalk: PersistedPushToTalkSettings(
                    enabled: normalized.hotkeyEnabled,
                    hotkey: normalized.hotkey
                )
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(file) + Data("\n".utf8)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch let error as UntypeError {
            throw error
        } catch {
            throw UntypeError.invalidConfiguration("Failed to write UI settings state at \(url.path): \(error.localizedDescription)")
        }
    }

    private static func settingsFromConfiguration(
        argv: [String],
        current: UntypeUISettings,
        cwd: URL,
        home: URL,
        shell: [String: String],
        validateLLMProviderConfig: Bool,
        permissionStatus: @Sendable () -> UntypePermissionStatus
    ) throws -> UntypeUISettings {
        let config = try ConfigResolver(
            cwd: cwd,
            home: home,
            shell: shell,
            requireProtocolOutputForHybrid: false,
            validateLLMProviderConfig: validateLLMProviderConfig
        ).resolve(argv: argv)
        let persistedProtocol = try loadPersistedProtocolSettings(options: ProtocolSettingsStoreOptions(home: home))
        let protocolConfig = applyPersistedProtocolSettings(config.protocolConfig, persisted: persistedProtocol)
        let operators = protocolConfig.initialOperators
        let settings = UntypeUISettings(
            provider: config.sttProvider.rawValue,
            model: config.model,
            languages: config.languages,
            sampleRate: config.sampleRate,
            endpointDetection: config.enableEndpointDetection,
            quickClose: config.quickClose,
            protocolMode: protocolConfig.interactionMode.rawValue,
            refine: operators.refine,
            translate: operators.translate,
            clipboard: operators.clipboard,
            focusedInput: operators.input,
            ask: operators.ask,
            followup: operators.followup,
            selection: operators.selection,
            alternative: operators.alternative,
            screenshot: operators.screenshot,
            windowText: operators.windowText,
            selectionRole: current.selectionRole,
            perTurnOperators: current.perTurnOperators,
            translationPolicy: protocolConfig.translationPolicy.rawValue,
            llmEnabled: config.llm.enabled,
            llmProvider: config.llm.provider.rawValue,
            llmModel: config.llm.model,
            llmStreaming: config.llm.streamingEnabled,
            voiceCommands: protocolConfig.markers.voiceCommandsEnabled,
            altLlmProvider: config.alternativeLLM?.provider.rawValue ?? current.altLlmProvider,
            altLlmModel: config.alternativeLLM?.model ?? current.altLlmModel,
            alt2LlmProvider: config.alternativeLLM2?.provider.rawValue ?? current.alt2LlmProvider,
            alt2LlmModel: config.alternativeLLM2?.model ?? current.alt2LlmModel,
            apiKeyName: config.apiKeyEnvName,
            apiKeyStatus: "configured",
            expiryStatus: config.apiKeyExpiresAt ?? "not set",
            storageStatus: uiSourceLabel(config.apiKeySource),
            inputStatus: operators.input ? "Ready" : "Off",
            microphoneStatus: current.microphoneStatus,
            accessibilityStatus: current.accessibilityStatus,
            hotkeyEnabled: current.hotkeyEnabled,
            hotkey: current.hotkey,
            selectionHotkeyEnabled: current.selectionHotkeyEnabled,
            selectionHotkey: current.selectionHotkey,
            windowWidth: current.windowWidth,
            windowHeight: current.windowHeight,
            monitorSidebarExpanded: current.monitorSidebarExpanded,
            settingsExpanded: current.settingsExpanded,
            selectedMonitorTab: current.selectedMonitorTab,
            selectedEventsFilter: current.selectedEventsFilter,
            compactWindow: current.compactWindow,
            appearance: current.appearance,
            overlayAlwaysVisible: current.overlayAlwaysVisible,
            pushToAct: current.pushToAct,
            overlayPosition: current.overlayPosition,
            experimentalOperators: current.experimentalOperators,
            pushToTalkWarmSeconds: current.pushToTalkWarmSeconds,
            meeting: current.meeting,
            pinnedOperators: current.pinnedOperators,
            handsFree: current.handsFree,
            voiceFilter: current.voiceFilter,
            balanceAlert: current.balanceAlert
        )
        return try settings.normalized().refreshingCredentialStatus(
            cwd: cwd,
            home: home,
            shell: shell,
            permissionStatus: permissionStatus
        )
    }
}

private struct PersistedUIStateFile: Codable {
    let version: Int
    let savedAt: String
    let settings: PersistedUISettings?
    let pushToTalk: PersistedPushToTalkSettings?

    enum CodingKeys: String, CodingKey {
        case version
        case savedAt = "saved_at"
        case settings
        case pushToTalk = "push_to_talk"
    }
}

private struct PersistedPushToTalkSettings: Codable {
    let enabled: Bool
    let hotkey: String
}

private struct PersistedUISettings: Codable {
    let provider: String
    let model: String
    let languages: [String]
    let sampleRate: Int
    let endpointDetection: Bool
    let quickClose: Bool?
    let protocolMode: String
    let refine: Bool
    let translate: Bool
    let clipboard: Bool
    let focusedInput: Bool
    let ask: Bool?
    let followup: Bool?
    let selection: Bool?
    let alternative: Bool?
    let screenshot: Bool?
    let windowText: Bool?
    let selectionRole: String?
    let perTurnOperators: [String]?
    let translationPolicy: String
    let llmEnabled: Bool
    let llmProvider: String
    let llmModel: String
    let llmStreaming: Bool?
    let voiceCommands: Bool?
    let altLlmProvider: String?
    let altLlmModel: String?
    let alt2LlmProvider: String?
    let alt2LlmModel: String?
    let hotkeyEnabled: Bool
    let hotkey: String
    let selectionHotkeyEnabled: Bool?
    let selectionHotkey: String?
    let windowWidth: Double?
    let windowHeight: Double?
    let monitorSidebarExpanded: Bool?
    let settingsExpanded: Bool?
    let selectedMonitorTab: String?
    let selectedEventsFilter: String?
    let compactWindow: Bool?
    let appearance: String?
    let overlayAlwaysVisible: Bool?
    let pushToAct: PushToActPreferences?
    let overlayPosition: UntypeOverlayPosition?
    let experimentalOperators: Bool?
    let pushToTalkWarmSeconds: Int?
    let meeting: MeetingPreferences?
    let handsFree: HandsFreePreferences?
    let voiceFilter: VoiceFilterPreferences?
    let balanceAlert: BalanceAlertPreferences?
    let pinnedOperators: [String]?

    enum CodingKeys: String, CodingKey {
        case provider
        case model
        case languages
        case sampleRate
        case endpointDetection
        case quickClose
        case protocolMode
        case refine
        case translate
        case clipboard
        case focusedInput
        case ask
        case followup
        case selection
        case alternative
        case screenshot
        case windowText
        case selectionRole
        case perTurnOperators
        case translationPolicy
        case llmEnabled
        case llmProvider
        case llmModel
        case llmStreaming
        case voiceCommands
        case altLlmProvider
        case altLlmModel
        case alt2LlmProvider
        case alt2LlmModel
        case hotkeyEnabled
        case hotkey
        case selectionHotkeyEnabled
        case selectionHotkey
        case windowWidth
        case windowHeight
        case monitorSidebarExpanded
        case settingsExpanded
        case selectedMonitorTab
        case selectedEventsFilter
        case compactWindow
        case appearance
        case overlayAlwaysVisible
        case pushToAct
        case overlayPosition
        case experimentalOperators
        case pushToTalkWarmSeconds
        case meeting
        case handsFree
        case voiceFilter
        case balanceAlert
        case pinnedOperators
    }

    init(settings: UntypeUISettings) {
        self.provider = settings.provider
        self.model = settings.model
        self.languages = settings.languages
        self.sampleRate = settings.sampleRate
        self.endpointDetection = settings.endpointDetection
        self.quickClose = settings.quickClose
        self.protocolMode = settings.protocolMode
        self.refine = settings.refine
        self.translate = settings.translate
        self.clipboard = settings.clipboard
        self.focusedInput = settings.focusedInput
        self.ask = settings.ask
        self.followup = settings.followup
        self.selection = settings.selection
        self.alternative = settings.alternative
        self.screenshot = settings.screenshot
        self.windowText = settings.windowText
        self.selectionRole = settings.selectionRole
        self.perTurnOperators = settings.perTurnOperators
        self.translationPolicy = settings.translationPolicy
        self.llmEnabled = settings.llmEnabled
        self.llmProvider = settings.llmProvider
        self.llmModel = settings.llmModel
        self.llmStreaming = settings.llmStreaming
        self.voiceCommands = settings.voiceCommands
        self.altLlmProvider = settings.altLlmProvider
        self.altLlmModel = settings.altLlmModel
        self.alt2LlmProvider = settings.alt2LlmProvider
        self.alt2LlmModel = settings.alt2LlmModel
        self.hotkeyEnabled = settings.hotkeyEnabled
        self.hotkey = settings.hotkey
        self.selectionHotkeyEnabled = settings.selectionHotkeyEnabled
        self.selectionHotkey = settings.selectionHotkey
        self.windowWidth = settings.windowWidth
        self.windowHeight = settings.windowHeight
        self.monitorSidebarExpanded = settings.monitorSidebarExpanded
        self.settingsExpanded = settings.settingsExpanded
        self.selectedMonitorTab = settings.selectedMonitorTab
        self.selectedEventsFilter = settings.selectedEventsFilter
        self.compactWindow = settings.compactWindow
        self.appearance = settings.appearance
        self.overlayAlwaysVisible = settings.overlayAlwaysVisible
        self.pushToAct = settings.pushToAct
        self.overlayPosition = settings.overlayPosition
        self.experimentalOperators = settings.experimentalOperators
        self.pushToTalkWarmSeconds = settings.pushToTalkWarmSeconds
        self.meeting = settings.meeting
        self.handsFree = settings.handsFree
        self.voiceFilter = settings.voiceFilter
        self.balanceAlert = settings.balanceAlert
        self.pinnedOperators = settings.pinnedOperators
    }

    func toRuntimeSettings(path: String) throws -> UntypeUISettings {
        let defaults = UntypeUISettings.default
        do {
            return try UntypeUISettings.default.merged(UntypeUISettingsPatch(
                provider: provider,
                model: model,
                languages: languages,
                sampleRate: sampleRate,
                endpointDetection: endpointDetection,
                quickClose: quickClose ?? defaults.quickClose,
                protocolMode: protocolMode,
                refine: refine,
                translate: translate,
                clipboard: clipboard,
                focusedInput: focusedInput,
                ask: ask ?? defaults.ask,
                followup: followup ?? defaults.followup,
                selection: selection ?? defaults.selection,
                alternative: alternative ?? defaults.alternative,
                screenshot: screenshot ?? defaults.screenshot,
                windowText: windowText ?? defaults.windowText,
                selectionRole: selectionRole ?? defaults.selectionRole,
                perTurnOperators: perTurnOperators ?? defaults.perTurnOperators,
                translationPolicy: translationPolicy,
                llmEnabled: llmEnabled,
                llmProvider: llmProvider,
                llmModel: llmModel,
                llmStreaming: llmStreaming ?? defaults.llmStreaming,
                voiceCommands: voiceCommands ?? defaults.voiceCommands,
                altLlmProvider: altLlmProvider ?? defaults.altLlmProvider,
                altLlmModel: altLlmModel ?? defaults.altLlmModel,
                alt2LlmProvider: alt2LlmProvider ?? defaults.alt2LlmProvider,
                alt2LlmModel: alt2LlmModel ?? defaults.alt2LlmModel,
                hotkeyEnabled: hotkeyEnabled,
                hotkey: hotkey,
                selectionHotkeyEnabled: selectionHotkeyEnabled ?? defaults.selectionHotkeyEnabled,
                selectionHotkey: selectionHotkey ?? defaults.selectionHotkey,
                windowWidth: windowWidth ?? defaults.windowWidth,
                windowHeight: windowHeight ?? defaults.windowHeight,
                monitorSidebarExpanded: monitorSidebarExpanded ?? defaults.monitorSidebarExpanded,
                settingsExpanded: settingsExpanded ?? defaults.settingsExpanded,
                selectedMonitorTab: selectedMonitorTab ?? defaults.selectedMonitorTab,
                selectedEventsFilter: selectedEventsFilter ?? defaults.selectedEventsFilter,
                compactWindow: compactWindow ?? defaults.compactWindow,
                appearance: appearance ?? defaults.appearance,
                overlayAlwaysVisible: overlayAlwaysVisible ?? defaults.overlayAlwaysVisible,
                pushToAct: pushToAct,
                overlayPosition: overlayPosition,
                experimentalOperators: experimentalOperators ?? defaults.experimentalOperators,
                pushToTalkWarmSeconds: max(UntypeUISettings.alwaysWarm, pushToTalkWarmSeconds ?? defaults.pushToTalkWarmSeconds),
                meeting: meeting ?? MeetingPreferences(),
                pinnedOperators: pinnedOperators ?? [],
                handsFree: handsFree ?? HandsFreePreferences(),
                voiceFilter: voiceFilter ?? VoiceFilterPreferences(),
                balanceAlert: balanceAlert ?? BalanceAlertPreferences()
            ))
        } catch {
            throw UntypeError.invalidConfiguration("Invalid UI settings state at \(path): \(error.localizedDescription). Delete or fix \(path).")
        }
    }
}

private func normalizeProvider(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return try sttProvider(normalized).rawValue
}

private func sttProvider(_ value: String) throws -> STTProvider {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard let provider = STTProvider(rawValue: normalized) else {
        throw UntypeError.invalidConfiguration("Unsupported STT provider: \(value).")
    }
    return provider
}

private func normalizeProtocolMode(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if InteractionMode(rawValue: normalized) != nil {
        return normalized
    }
    throw UntypeError.invalidConfiguration("Unsupported protocol mode: \(value).")
}

private func normalizeTranslationPolicy(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if TranslationPolicy(rawValue: normalized) != nil {
        return normalized
    }
    throw UntypeError.invalidConfiguration("Unsupported translation policy: \(value).")
}

private func normalizeLLMProvider(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if LLMProvider(rawValue: normalized) != nil {
        return normalized
    }
    throw UntypeError.invalidConfiguration("Unsupported LLM provider: \(value).")
}

private func normalizeLanguages(_ values: [String]) throws -> [String] {
    let normalized = values
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    guard !normalized.isEmpty else {
        throw UntypeError.invalidConfiguration("At least one language hint is required.")
    }
    return normalized
}

private func normalizeNonEmpty(_ value: String, field: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else {
        throw UntypeError.invalidConfiguration("\(field) must not be empty.")
    }
    return normalized
}

private func normalizeHotkey(_ value: String) throws -> String {
    let separator: Character = value.contains("+") ? "+" : "-"
    let parts = value
        .split(separator: separator)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    guard !parts.isEmpty else {
        throw UntypeError.invalidConfiguration("hotkey must not be empty.")
    }
    var seenModifiers: Set<String> = []
    var modifiers: [String] = []
    var key: String?
    for part in parts {
        let modifier: String?
        switch part.lowercased() {
        case "commandorcontrol", "cmdorctrl", "commandorctrl":
            modifier = "CommandOrControl"
        case "control", "ctrl":
            modifier = "Control"
        case "command", "cmd", "meta", "super":
            modifier = "Command"
        case "option", "alt":
            modifier = "Option"
        case "shift":
            modifier = "Shift"
        default:
            modifier = nil
        }
        if let modifier {
            guard !seenModifiers.contains(modifier) else {
                throw UntypeError.invalidConfiguration("Duplicate hotkey modifier: \(part).")
            }
            seenModifiers.insert(modifier)
            modifiers.append(modifier)
            continue
        }
        guard key == nil else {
            throw UntypeError.invalidConfiguration("hotkey must contain exactly one non-modifier key: \(value).")
        }
        key = try normalizeHotkeyKey(part)
    }
    guard let key else {
        throw UntypeError.invalidConfiguration("hotkey must include a non-modifier key: \(value).")
    }
    if seenModifiers.contains("CommandOrControl") &&
        (seenModifiers.contains("Control") || seenModifiers.contains("Command"))
    {
        throw UntypeError.invalidConfiguration("CommandOrControl cannot be combined with explicit Command or Control modifiers.")
    }
    return (modifiers + [key]).joined(separator: "+")
}

/// Order-independent form of a normalized hotkey, for collision checks.
private func hotkeyIdentity(_ normalized: String) -> String {
    var parts = normalized.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
    let key = parts.removeLast()
    return (parts.sorted() + [key]).joined(separator: "+")
}

private func normalizeHotkeyKey(_ value: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    switch lower {
    case " ", "space", "spacebar":
        return "Space"
    case "`", "grave", "backquote":
        return "`"
    case "'", "apostrophe", "quote", "singlequote":
        return "'"
    case "esc", "escape":
        return "Escape"
    case "return", "enter":
        return "Enter"
    case "tab":
        return "Tab"
    case "del", "delete":
        return "Delete"
    case "backspace":
        return "Backspace"
    case "up", "arrowup":
        return "ArrowUp"
    case "down", "arrowdown":
        return "ArrowDown"
    case "left", "arrowleft":
        return "ArrowLeft"
    case "right", "arrowright":
        return "ArrowRight"
    case "pageup":
        return "PageUp"
    case "pagedown":
        return "PageDown"
    default:
        break
    }
    if trimmed.count == 1,
       let scalar = trimmed.unicodeScalars.first,
       !CharacterSet.whitespacesAndNewlines.contains(scalar)
    {
        return String(trimmed).uppercased()
    }
    let upper = trimmed.uppercased()
    if upper.range(of: #"^F(?:[1-9]|1[0-9]|2[0-4])$"#, options: .regularExpression) != nil {
        return upper
    }
    if trimmed.capitalized == "Home" || trimmed.capitalized == "End" {
        return trimmed.capitalized
    }
    throw UntypeError.invalidConfiguration("Unsupported hotkey key: \(value).")
}

private func normalizeMonitorTab(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalized == "history" || normalized == "events" {
        return normalized
    }
    // The Transcript tab was removed in build 93; History shows the same
    // turns, so a file saved with it opens there.
    if normalized == "transcript" {
        return "history"
    }
    throw UntypeError.invalidConfiguration("selectedMonitorTab must be history or events. Got: \(value).")
}

private func normalizeEventsFilter(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let allowed: Set<String> = ["all", "warnings", "provider", "audio", "hotkey", "protocol"]
    if allowed.contains(normalized) {
        return normalized
    }
    throw UntypeError.invalidConfiguration("selectedEventsFilter must be one of \(allowed.sorted().joined(separator: ", ")). Got: \(value).")
}

extension UntypeUISettings {
    public static let defaultPerTurnOperators = [
        OperatorKey.ask.rawValue,
        OperatorKey.followup.rawValue,
        OperatorKey.selection.rawValue
    ]

    public func isPerTurn(_ key: OperatorKey) -> Bool {
        perTurnOperators.contains(key.rawValue)
    }

    public var selectionRoleValue: SelectionRole {
        SelectionRole(rawValue: selectionRole) ?? .material
    }

    /// Whether the operator is offered to the user: the experimental ones
    /// only while their master switch is on.
    public func isAvailable(_ key: OperatorKey) -> Bool {
        experimentalOperators || !key.isExperimental
    }

    public func value(of key: OperatorKey) -> Bool {
        switch key {
        case .refine: return refine
        case .translate: return translate
        case .clipboard: return clipboard
        case .input: return focusedInput
        case .ask: return ask
        case .followup: return followup
        case .selection: return selection
        case .alternative: return alternative
        case .screenshot: return screenshot
        case .windowText: return windowText
        }
    }

    /// The patch that switches off every per-turn operator that is on, or nil.
    public func perTurnResetPatch() -> UntypeUISettingsPatch? {
        let reset = OperatorKey.allCases.filter { isPerTurn($0) && value(of: $0) }
        guard !reset.isEmpty else {
            return nil
        }
        return UntypeUISettingsPatch(
            refine: reset.contains(.refine) ? false : nil,
            translate: reset.contains(.translate) ? false : nil,
            clipboard: reset.contains(.clipboard) ? false : nil,
            focusedInput: reset.contains(.input) ? false : nil,
            ask: reset.contains(.ask) ? false : nil,
            followup: reset.contains(.followup) ? false : nil,
            selection: reset.contains(.selection) ? false : nil,
            alternative: reset.contains(.alternative) ? false : nil,
            screenshot: reset.contains(.screenshot) ? false : nil,
            windowText: reset.contains(.windowText) ? false : nil
        )
    }

    public static func operatorPatch(_ key: OperatorKey, _ value: Bool) -> UntypeUISettingsPatch {
        switch key {
        case .refine: return UntypeUISettingsPatch(refine: value)
        case .translate: return UntypeUISettingsPatch(translate: value)
        case .clipboard: return UntypeUISettingsPatch(clipboard: value)
        case .input: return UntypeUISettingsPatch(focusedInput: value)
        case .ask: return UntypeUISettingsPatch(ask: value)
        case .followup: return UntypeUISettingsPatch(followup: value)
        case .selection: return UntypeUISettingsPatch(selection: value)
        case .alternative: return UntypeUISettingsPatch(alternative: value)
        case .screenshot: return UntypeUISettingsPatch(screenshot: value)
        case .windowText: return UntypeUISettingsPatch(windowText: value)
        }
    }

    public func settingPerTurn(_ key: OperatorKey, _ perTurn: Bool) -> [String] {
        var keys = Set(perTurnOperators)
        if perTurn {
            keys.insert(key.rawValue)
        } else {
            keys.remove(key.rawValue)
        }
        return OperatorKey.allCases.map(\.rawValue).filter { keys.contains($0) }
    }
}

private func normalizeSelectionRole(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard SelectionRole(rawValue: normalized) != nil else {
        throw UntypeError.invalidConfiguration("Unsupported selection role: \(value). Expected material or context.")
    }
    return normalized
}

private func normalizePerTurnOperators(_ values: [String]) throws -> [String] {
    for value in values where OperatorKey(rawValue: value) == nil {
        throw UntypeError.invalidConfiguration("Unknown operator in perTurnOperators: \(value).")
    }
    return OperatorKey.allCases.map(\.rawValue).filter { values.contains($0) }
}

private func normalizeAppearance(_ value: String) throws -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalized == "system" || normalized == "light" || normalized == "dark" {
        return normalized
    }
    throw UntypeError.invalidConfiguration("appearance must be system, light, or dark. Got: \(value).")
}

private func nonEmptyStatus(_ value: String, fallback: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? fallback : trimmed
}

private func uiSourceLabel(_ source: EnvSource) -> String {
    switch source {
    case .flag:
        return "CLI flag"
    case .localEnv:
        return "local .env"
    case .userEnv:
        return "user .env"
    case .shellEnv:
        return "shell env"
    }
}

private func settingsDiagnosticLine(_ error: Error) -> String {
    if let error = error as? UntypeError {
        return error.diagnosticLine
    }
    return "unknown: \(error.localizedDescription)"
}

private func iso8601Now() -> String {
    ISO8601DateFormatter().string(from: Date())
}

/// Meeting recording settings (Settings → Meetings).
public struct MeetingPreferences: Codable, Equatable, Sendable {
    public static let defaultSilenceMinutes = 3

    /// `MeetingTranscriptLanguage` raw value.
    public var language: String
    /// Auto-stop after this many minutes without speech (0: never).
    public var silenceMinutes: Int
    /// Folder of the meeting folders (nil: `~/Documents/untype Meetings`).
    public var folder: String?
    /// The calendar command (FR-87): a shell command line that prints the
    /// calendar of `{from}`…`{to}` (days, YYYY-MM-DD) as JSON — the format
    /// of `m365mail calendar export`, see `CalendarCommand`. Nil or empty:
    /// the calendar is not used — no meeting names from the calendar, no
    /// reminders.
    public var calendarCommand: String?
    /// `MeetingAudioSources` raw value: which audio is saved next to the
    /// transcript (nil: the default, the microphone and the system audio).
    public var audioSources: String?
    /// `MeetingAudioLayout` raw value, used when both sides are saved (nil:
    /// separate files).
    public var audioLayout: String?
    /// While the user dictates (a push-to-talk turn) during a recording,
    /// the meeting gets silence from the microphone instead of the
    /// dictation (nil: the default, on).
    public var muteWhileDictating: Bool?
    /// The sound of the loudspeakers is removed from the microphone of a
    /// meeting recording (`MeetingEchoCanceller`, with the system audio as
    /// the reference; the microphone itself is not changed; nil: the
    /// default, off).
    public var echoCancellation: Bool?
    /// The microphone's transcript of a meeting keeps only the user's
    /// words, recognised by the saved voice sample (nil: the default, off).
    public var onlyMyVoice: Bool?
    /// The finished transcript of a meeting is also written as a note in
    /// Apple Notes, in the folder "untype" (nil: the default, off).
    public var appleNotes: Bool?

    public init(
        language: String = MeetingTranscriptLanguage.english.rawValue,
        silenceMinutes: Int = Self.defaultSilenceMinutes,
        folder: String? = nil,
        calendarCommand: String? = nil,
        audioSources: String? = nil,
        audioLayout: String? = nil,
        muteWhileDictating: Bool? = nil,
        echoCancellation: Bool? = nil,
        onlyMyVoice: Bool? = nil,
        appleNotes: Bool? = nil
    ) {
        self.onlyMyVoice = onlyMyVoice
        self.appleNotes = appleNotes
        self.language = language
        self.silenceMinutes = silenceMinutes
        self.folder = folder
        self.calendarCommand = calendarCommand
        self.audioSources = audioSources
        self.audioLayout = audioLayout
        self.muteWhileDictating = muteWhileDictating
        self.echoCancellation = echoCancellation
    }

    /// Whether a meeting recording removes the loudspeakers' sound from
    /// the microphone.
    public var removesSpeakerSound: Bool {
        echoCancellation ?? false
    }

    /// Whether the finished transcript also goes to Apple Notes.
    public var savesToAppleNotes: Bool {
        appleNotes ?? false
    }

    /// Whether the microphone's transcript keeps only the user's words.
    /// Off, everyone the microphone hears is written and told apart ("You",
    /// "Person 2", …).
    public var keepsOnlyMyVoice: Bool {
        onlyMyVoice ?? false
    }

    /// Whether a dictation turn is kept out of the meeting being recorded.
    public var mutesMicrophoneWhileDictating: Bool {
        muteWhileDictating ?? true
    }

    /// Which audio a meeting recording saves.
    public var audioSettings: MeetingAudioSettings {
        get throws {
            let sourcesValue = audioSources ?? MeetingAudioSources.both.rawValue
            let layoutValue = audioLayout ?? MeetingAudioLayout.separate.rawValue
            guard let sources = MeetingAudioSources(rawValue: sourcesValue) else {
                throw UntypeError.invalidConfiguration("Unknown meeting audio sources '\(sourcesValue)'. Use 'none', 'both', 'microphone' or 'system'.")
            }
            guard let layout = MeetingAudioLayout(rawValue: layoutValue) else {
                throw UntypeError.invalidConfiguration("Unknown meeting audio layout '\(layoutValue)'. Use 'separate' or 'mixed'.")
            }
            return MeetingAudioSettings(sources: sources, layout: layout)
        }
    }

    /// The calendar command line when the calendar is on (nil: off).
    public var calendarCommandLine: String? {
        let line = calendarCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return line.isEmpty ? nil : line
    }

    public var transcriptLanguage: MeetingTranscriptLanguage {
        get throws {
            guard let value = MeetingTranscriptLanguage(rawValue: language) else {
                throw UntypeError.invalidConfiguration("Unknown meeting transcript language '\(language)'. Use 'en' or 'original'.")
            }
            return value
        }
    }

    public static var defaultFolder: URL {
        FileManager.default.untypeHomeDirectory
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("untype Meetings", isDirectory: true)
    }

    public var folderURL: URL {
        guard let folder, !folder.isEmpty else {
            return Self.defaultFolder
        }
        return URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
    }
}
#endif
