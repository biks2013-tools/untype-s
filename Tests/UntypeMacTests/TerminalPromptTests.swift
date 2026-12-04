import Foundation
import Testing
@testable import UntypeCore
@testable import UntypeMac

private let rule = String(repeating: "─", count: 40)

private func screen(_ prompt: [String]) -> String {
    ([
        "⏺ Done.",
        "",
        "✻ Cooked for 8s",
        "",
        rule
    ] + prompt + [
        rule,
        "  Opus 5.5 · effort medium │ ██░░ 9%",
        "  ⏵⏵ bypass permissions on (shift+tab to cycle)"
    ]).joined(separator: "\n")
}

@Test func terminalPromptIsReadFromTheClaudeCodeBox() {
    #expect(TerminalPromptParser.prompt(in: screen(["❯ κάνε commit και push το yazi"])) == "κάνε commit και push το yazi")
}

@Test func emptyTerminalPromptOrNoBoxIsNil() {
    #expect(TerminalPromptParser.prompt(in: screen(["❯ "])) == nil)
    #expect(TerminalPromptParser.prompt(in: "$ ls\nfile.txt\n$ ") == nil)
}

@Test func wrappedTerminalPromptLinesAreJoinedWithASpace() {
    // Width 40: 38 columns for text after "❯ " / "  ".
    let prompt = TerminalPromptParser.prompt(in: screen([
        "❯ please rewrite this paragraph so that",
        "  it reads better",
        "  second line typed by the user"
    ]))
    #expect(prompt == "please rewrite this paragraph so that it reads better\nsecond line typed by the user")
}

@Test func terminalPromptBoxMayHaveALabelInItsTopRule() {
    let labeled = String(repeating: "─", count: 30) + " .biks-configurations ─"
    let text = ["⏺ Done.", labeled, "❯\u{00A0}κάνε commit και push το yazi", rule, "  status"].joined(separator: "\n")
    #expect(TerminalPromptParser.prompt(in: text) == "κάνε commit και push το yazi")
}

@Test func onlyTheLastPromptBoxCounts() {
    let text = screen(["❯ old"]) + "\n" + screen(["❯ new text"])
    #expect(TerminalPromptParser.prompt(in: text) == "new text")
}

// plan-085: iTerm2 reports the cells Claude Code's renderer moved over (the
// spaces between words) as U+0000. Read as they were, a dictation looked
// edited and, retyped after a failed translation, came back glued.

@MainActor @Test func emptyCellsBetweenWordsAreSpaces() {
    let box = TerminalPromptParser.prompt(in: screen(["❯\u{00A0}καλημέρα\u{0}τι\u{0}κάνεις\u{0}σήμερα"]))
    #expect(box == "καλημέρα τι κάνεις σήμερα")
    // What untype typed and what it reads back are the same words, so the
    // turn is not taken for one the user edited.
    #expect(LiveFocusedInputTyper.sameWords(box ?? "", "καλημέρα τι κάνεις σήμερα"))
}

@Test func emptyCellsAtTheEndsOfLinesDoNotBreakWrapping() {
    // Width 40, as in `wrappedTerminalPromptLinesAreJoinedWithASpace`, with
    // the words and the line ends as empty cells.
    let prompt = TerminalPromptParser.prompt(in: screen([
        "❯ please\u{0}rewrite\u{0}this\u{0}paragraph\u{0}so\u{0}that\u{0}",
        "  it\u{0}reads\u{0}better\u{0}\u{0}\u{0}"
    ]))
    #expect(prompt == "please rewrite this paragraph so that it reads better")
}

@Test func aRuleWithEmptyCellsIsStillARule() {
    let text = ["⏺\u{0}Done.", "\u{0}\u{0}" + rule, "❯ a\u{0}b", rule + "\u{0}", "  status"].joined(separator: "\n")
    #expect(TerminalPromptParser.prompt(in: text) == "a b")
}

@Test func noNULIsLeftInAPromptRead() {
    let box = TerminalPromptParser.box(in: screen(["❯ a\u{0}b\u{0}\u{0}c"])) ?? ""
    #expect(!box.unicodeScalars.contains { $0.value == 0 })
}

@Test func windowTextOfATerminalKeepsItsSpaces() {
    #expect(WindowTextCollector.ownText(role: "AXTextArea", subrole: nil, value: "Το\u{0}overlay\u{0}είναι\u{0}έτοιμο") == "Το overlay είναι έτοιμο")
}
