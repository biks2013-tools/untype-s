import Foundation
import Testing
@testable import UntypeCore

private func setup(_ message: String) -> [String: Any] {
    ((try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any])?["setup"] as? [String: Any] ?? [:]
}

@Test func theVoiceAndItsLanguageAreSentOnlyWhenChosen() {
    let plain = setup(LiveVoiceWire.geminiSetup(model: "gemini-example", instruction: "Talk.", tools: [], resumeHandle: nil))
    #expect((plain["generationConfig"] as? [String: Any])?.keys.sorted() == ["responseModalities"])

    let chosen = setup(LiveVoiceWire.geminiSetup(model: "gemini-example", instruction: "Talk.", tools: [], resumeHandle: nil, voice: "el-gr-example-1", voiceLanguage: "el-GR"))
    let speech = (chosen["generationConfig"] as? [String: Any])?["speechConfig"] as? [String: Any]
    #expect(speech?["languageCode"] as? String == "el-GR")
    #expect(((speech?["voiceConfig"] as? [String: Any])?["prebuiltVoiceConfig"] as? [String: Any])?["voiceName"] as? String == "el-gr-example-1")

    let languageOnly = setup(LiveVoiceWire.geminiSetup(model: "gemini-example", instruction: "Talk.", tools: [], resumeHandle: nil, voice: "", voiceLanguage: "el"))
    let alone = (languageOnly["generationConfig"] as? [String: Any])?["speechConfig"] as? [String: Any]
    #expect(alone?.keys.sorted() == ["languageCode"])
}

@Test func theVoicesAreReadPageByPageAndAnOddRecordIsLeftOut() async throws {
    let pages = [
        #"{"voices":[{"id":"el-gr-example-2","display_name":"Example 2","language_code":"el-GR","gender":"female","pitch":"low","description":"Calm."},{"display_name":"No id"},{"id":"kore"}],"nextPageToken":"p2"}"#,
        #"{"voices":[{"id":"el-gr-example-1","display_name":"Example 1","language_code":"el-GR","gender":"male","pitch":"low"},{"id":"kore","display_name":"Kore","language_code":"en-US"}]}"#
    ]
    nonisolated(unsafe) var asked: [URLRequest] = []
    let voices = try await GeminiVoices.list(apiKey: "k") { request in
        asked.append(request)
        let page = request.url!.query!.contains("pageToken=p2") ? pages[1] : pages[0]
        return (Data(page.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    #expect(asked.count == 2)
    #expect(asked.allSatisfy { $0.value(forHTTPHeaderField: "x-goog-api-key") == "k" && !$0.url!.absoluteString.contains("key=") })
    #expect(voices.map(\.id) == ["kore", "el-gr-example-1", "el-gr-example-2"])
    #expect(voices[0].name == "kore" && voices[0].language.isEmpty)
    #expect(voices[2].traits == "female, low")
    #expect(voices[2].matches("calm EL-gr") && !voices[2].matches("male"))

    // What is kept on the device (favourites, the list) reads back the same.
    #expect(try JSONDecoder().decode([GeminiVoice].self, from: JSONEncoder().encode(voices)) == voices)
}

@Test func aRefusalOfTheVoiceListSaysWhy() async {
    do {
        _ = try await GeminiVoices.list(apiKey: "k") { request in
            (Data(#"{"error":{"message":"API key not valid."}}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        }
        Issue.record("no error")
    } catch {
        #expect(error.localizedDescription.contains("HTTP 400") && error.localizedDescription.contains("API key not valid."))
    }
}
