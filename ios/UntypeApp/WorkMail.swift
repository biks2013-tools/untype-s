import Foundation
import UntypeCore
#if canImport(M365Kit)
import M365Kit
#endif

/// The user's work mail and calendar (Microsoft 365) for the video agent (FR-111).
///
/// untype has no sign-in of its own: the M365Mail app on the same phone keeps its
/// tokens and its settings in a keychain group both apps name in their
/// entitlements, and untype reads them there. The commands are M365Kit's, run
/// as an agent: sending and answering are refused by M365Kit itself.
///
/// M365Kit comes from a private repository, so it is linked only by
/// `project-m365.yml` (see ios/README.md); without it this file leaves the
/// feature out of the build.
enum WorkMail {
    /// The keychain group shared with M365Mail, after the team's prefix.
    static let group = "com.biks2013.m365"

    #if canImport(M365Kit)
    static let isBuilt = true
    #else
    static let isBuilt = false
    #endif

    /// The tools of a conversation, or nil in a build without M365Kit.
    static func tools() -> WorkMailTools? {
        #if canImport(M365Kit)
        return WorkMailTools(host: M365MailHost())
        #else
        return nil
        #endif
    }

    /// Whether mail can be reached now, in words for the Settings screen.
    static func state() async -> (ready: Bool, text: String) {
        #if canImport(M365Kit)
        do {
            _ = try await M365MailHost.signedIn()
            return (true, "Connected through the M365Mail app.")
        } catch {
            return (false, error.localizedDescription)
        }
        #else
        return (false, "This build of untype was made without Microsoft 365 (see ios/README.md).")
        #endif
    }
}

#if canImport(M365Kit)
struct M365MailHost: WorkMailHost {
    /// The session and the settings of M365Mail, read anew each time: the user
    /// may sign in or out there while a conversation goes on.
    static func signedIn() async throws -> (session: Session, sending: SendingConfig?) {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty else {
            throw AppError("This build of untype has no AppIdentifierPrefix in its Info.plist: build it from ios/project-m365.yml.")
        }
        let access = SharedAccess(accessGroup: prefix + WorkMail.group)
        guard let settings = try access.settings() else {
            throw AppError("M365Mail is not set up on this phone. Open the M365Mail app, fill in its settings and sign in.")
        }
        let session = access.session(for: settings.auth)
        guard await session.isSignedIn else {
            throw AppError("M365Mail is not signed in. Open the M365Mail app and sign in.")
        }
        return (session, settings.sending)
    }

    func run(_ words: [String]) async -> WorkMailOutput {
        do {
            let (session, sending) = try await Self.signedIn()
            // Always as an agent: M365Kit refuses to send or to answer for it.
            let output = await M365Commands(session: session, caller: .agent, sending: sending).run(words)
            return WorkMailOutput(exitCode: output.exitCode, stdout: output.stdout, stderr: output.stderr)
        } catch {
            let failure: [String: Any] = ["error": ["message": error.localizedDescription, "kind": "notReady"]]
            let data = (try? JSONSerialization.data(withJSONObject: failure)) ?? Data()
            return WorkMailOutput(exitCode: 1, stdout: "", stderr: String(decoding: data, as: UTF8.self))
        }
    }
}
#endif

#if DEBUG
/// Debug builds only: checks the work mail tools on the phone from the Mac.
/// Push `Documents/workmail-check.json` (an array of `{"tool", "arguments"}`)
/// with `devicectl device copy to`; when untype becomes active it runs them
/// and writes `Documents/workmail-check-results.json` with the shape of each
/// answer (its keys and how many items), or its error. No mail is written.
enum WorkMailCheck {
    static func runIfAsked() async {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let asked = documents.appendingPathComponent("workmail-check.json")
        guard let data = try? Data(contentsOf: asked),
              let calls = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        try? FileManager.default.removeItem(at: asked)
        var results: [[String: Any]] = []
        let state = await WorkMail.state()
        results.append(["state": state.text, "ready": state.ready])
        if let tools = WorkMail.tools() {
            for call in calls {
                let name = call["tool"] as? String ?? ""
                let arguments = (try? JSONSerialization.data(withJSONObject: call["arguments"] ?? [:])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                let answer = (try? JSONSerialization.jsonObject(with: Data(await tools.run(name: name, arguments: arguments).utf8))) as? [String: Any] ?? [:]
                var shape: [String: Any] = ["tool": name]
                if let error = answer["error"] { shape["error"] = error }
                for (key, value) in answer where key != "error" {
                    if let list = value as? [Any] {
                        shape[key] = "\(list.count) items" + ((list.first as? [String: Any]).map { ": " + $0.keys.sorted().joined(separator: ",") } ?? "")
                    } else if let text = value as? String {
                        shape[key] = ["done", "note", "part", "more", "from", "all_day", "start", "end", "received"].contains(key) && key != "from" ? text : "\(text.count) characters"
                    } else {
                        shape[key] = value
                    }
                }
                results.append(shape)
            }
        }
        let written = (try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? written.write(to: documents.appendingPathComponent("workmail-check-results.json"))
    }
}
#endif
