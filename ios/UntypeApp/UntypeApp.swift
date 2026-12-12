import SwiftUI

@main
struct UntypeApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var engine = DictationEngine()
    @StateObject private var meetings = MeetingSession.shared
    @StateObject private var videos = VideoDigestPhone()

    init() {
        // The "Record meeting" action (Siri, Shortcuts, Control Center).
        RecordMeetingIntent.start = {
            MeetingSession.shared.quickStartRequested = true
        }
        // Setting the app up from the Mac it is paired with, so that keys and
        // model names need no typing on the phone:
        // `xcrun devicectl device process launch --environment-variables '{…}' com.biks2013.untype`
        // with `UNTYPE_KEY_<name>` (stored in the Keychain under <name>) and
        // `UNTYPE_PREF_<key>` (a preference of Settings, e.g. talk__geminiModel for talk.geminiModel).
        // Only a developer tool on a trusted Mac can give a launch environment.
        var stored: [String] = []
        for (name, value) in ProcessInfo.processInfo.environment where !value.isEmpty {
            if name.hasPrefix("UNTYPE_KEY_"), (try? KeychainStore.write(String(name.dropFirst(11)), value)) != nil {
                stored.append(String(name.dropFirst(11)))
            } else if name.hasPrefix("UNTYPE_PREF_") {
                // A launch environment's names cannot have dots: `talk__provider` is `talk.provider`.
                let key = String(name.dropFirst(12)).replacingOccurrences(of: "__", with: ".")
                UserDefaults.standard.set(value, forKey: key)
                stored.append(key)
            }
        }
        if !stored.isEmpty {
            // Names only, never a value: what the last setup from the Mac stored.
            UserDefaults.standard.set(stored.sorted().joined(separator: ", "), forKey: "setup.lastStored")
        }
        #if DEBUG && targetEnvironment(simulator)
        // Simulator runs only: keys given in the launch environment
        // (`SIMCTL_CHILD_SONIOX_API_KEY=… xcrun simctl launch …`) are stored,
        // so a test run needs no typing of keys.
        for provider in ModelProvider.allCases.map(\.keyName) + [AppSettings.sonioxKeyName] {
            if let value = ProcessInfo.processInfo.environment[provider], !value.isEmpty {
                try? KeychainStore.write(provider, value)
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(engine)
                .environmentObject(meetings)
                .environmentObject(videos)
                #if DEBUG && targetEnvironment(simulator)
                // Simulator runs only: `UNTYPE_TEST_DICTATE_SECONDS=8` starts
                // a dictation at launch and finishes it after that long;
                // `UNTYPE_TEST_MEETING_SECONDS=20` records a meeting that long
                // (`UNTYPE_TEST_MEETING_TRANSCRIPT=0`: audio only).
                .task {
                    let environment = ProcessInfo.processInfo.environment
                    if let seconds = environment["UNTYPE_TEST_DICTATE_SECONDS"].flatMap(Double.init) {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        engine.toggle(settings: settings)
                        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                        engine.toggle(settings: settings)
                    }
                    if let seconds = environment["UNTYPE_TEST_MEETING_SECONDS"].flatMap(Double.init) {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        await meetings.start(settings: settings, transcribe: environment["UNTYPE_TEST_MEETING_TRANSCRIPT"] != "0")
                        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                        await meetings.stop()
                    }
                }
                #endif
        }
    }
}

/// Four tabs: Assistant first, then Dictate, Meetings and Videos. A meeting
/// being recorded covers the whole screen.
struct RootView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engine: DictationEngine
    @EnvironmentObject private var meetings: MeetingSession
    @EnvironmentObject private var videos: VideoDigestPhone
    @Environment(\.scenePhase) private var scenePhase
    // The assistant is the first thing on the screen (FR-114); the key is
    // new, so that the tab remembered by earlier builds does not hide it.
    @SceneStorage("tab.v2") private var tab = "assistant"
    /// The assistant's conversation: it goes on while another tab is in front.
    @StateObject private var assistant = VideoTalkPhone()

    var body: some View {
        TabView(selection: $tab) {
            AssistantView(talk: assistant) { tab = "videos" }
                .tabItem { Label("Assistant", systemImage: "sparkle") }
                .badge(assistant.isTalking ? Text("on") : nil)
                .tag("assistant")
            DictateView()
                .tabItem { Label("Dictate", systemImage: "mic") }
                .tag("dictate")
            MeetingsView()
                .tabItem { Label("Meetings", systemImage: "person.2.wave.2") }
                .tag("meetings")
            VideosView()
                .tabItem { Label("Videos", systemImage: "play.rectangle") }
                .tag("videos")
        }
        .fullScreenCover(isPresented: Binding(
            get: { meetings.isActive },
            set: { _ in }
        )) {
            MeetingRecordingView()
                .environmentObject(settings)
                .environmentObject(meetings)
        }
        .onChange(of: meetings.lastSaved) { _, saved in
            if saved != nil {
                tab = "meetings"
            }
        }
        // Videos shared to untype (the share extension) start when the app opens.
        .onChange(of: scenePhase, initial: true) { _, phase in
            #if DEBUG
            if phase == .active { Task { await WorkMailCheck.runIfAsked() } }
            #endif
            guard phase == .active, !meetings.isActive else {
                return
            }
            if videos.processPending(settings: settings) {
                tab = "videos"
            }
            if videos.takeSharedChannelsText() {
                tab = "videos"
            }
        }
        .onChange(of: meetings.quickStartRequested, initial: true) { _, requested in
            guard requested else {
                return
            }
            meetings.quickStartRequested = false
            tab = "meetings"
            // A spoken conversation about a video has the microphone.
            guard !meetings.isActive, !engine.isBusy, !VideoTalkPhone.isActive else {
                return
            }
            Task { await meetings.start(settings: settings, transcribe: settings.meetingTranscript) }
        }
    }
}
