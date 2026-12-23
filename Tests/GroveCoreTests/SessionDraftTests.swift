// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// The input box on screens as Claude Code 2.1.357 draws them, in both of its renderers.
final class SessionDraftTests: XCTestCase {
    /// `box`: its rows as they stand there, the marker with its hard space.
    private func screen(_ box: [String], columns: Int = 100, top: String? = nil, above: [String] = [], bottom: String? = nil,
                        below: [String] = ["  ⏵⏵ auto mode on (shift+tab to cycle)"]) -> String {
        let border = String(repeating: "─", count: columns)
        return (["❯ Say OK.", "", "⏺ OK", "", "✻ Crunched for 0s · done 9:24 AM", ""] + above + [top ?? border] + box + [bottom ?? border] + below)
            .joined(separator: "\n") + "\n"
    }

    private func read(_ box: String..., columns: Int = 100) -> SessionDraft { SessionDraft(screen: screen(box, columns: columns)) }

    func testWhatIsTypedIsRead() {
        XCTAssertEqual(read("❯\u{A0}make the button green"), .text("make the button green"))
        XCTAssertEqual(read("❯\u{A0}first line", "    second, indented", "", "  fourth after an empty one"),
                       .text("first line\n  second, indented\n\nfourth after an empty one"))
        XCTAssertEqual(read("!\u{A0}ls -la"), .text("!ls -la"), "a command for the shell")
        // The terminal's own padding, and the empty rows under everything.
        let padded = screen(["❯\u{A0}make the button green"]).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.padding(toLength: 104, withPad: " ", startingAt: 0) }.joined(separator: "\r\n")
        XCTAssertEqual(SessionDraft(screen: padded + "\n\n\n"), .text("make the button green"))
    }

    func testWhatStandsAroundTheBoxIsNoneOfIt() {
        let named = String(repeating: "─", count: 80) + " checkout redesign ─"
        XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}typed words"], top: named)), .text("typed words"))
        let menu = ["  ❯ /model                            Switch model (currently Haiku 5.5)", "    /update-config                    Change settings"]
        XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}/mod"], above: menu)), .text("/mod"), "full screen: the menu is above")
        XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}/mod"], below: menu)), .text("/mod"), "and below in the other")
        let status = ["  acme-shop · Haiku 5.5   vim INSERT", "  ctx ▎░░ 9%   7d ▌░░ 20%   $0.00", "  -- INSERT -- ⏸ manual mode on"]
        XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}typed words"], above: ["      ctrl+g to edit in Vim"], below: status)), .text("typed words"))
        // Another box, printed into the conversation.
        XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}an old one"]) + screen(["❯\u{A0}typed words"])), .text("typed words"))
    }

    func testRowsTheBoxHasWrappedAreOneLineAgain() {
        let words = "word0 word1 word2 word3 word4 word5 word6 word7 word8 word9 word10 word11 word12 word13 word14"
        XCTAssertEqual(read("❯\u{A0}" + words, "  word15 word16", "  word17"), .text(words + " word15 word16\nword17"))
        // A word wider than the box is cut where the row is full.
        let row = String(repeating: "x", count: 96)
        XCTAssertEqual(read("❯\u{A0}" + row, "  " + row, "  xx"), .text(row + row + "xx"))
        // One that ends there is whole.
        let full = "then see whether the page still loads in under two seconds on a slow phone, and tell me what you"
        XCTAssertEqual(full.count, 96)
        XCTAssertEqual(read("❯\u{A0}" + full, "  have changed there"), .text(full + " have changed there"))
        XCTAssertEqual(read("❯\u{A0}" + full, "    indented"), .text(full + "\n  indented"))
        XCTAssertEqual(read("❯\u{A0}narrow window: some words that will be wrapped when", "  there is less room for them, https://example.com/a/very/",
                            "  long/path/that/does/not/fit/into/one/line/of/it", columns: 60),
                       .text("narrow window: some words that will be wrapped when there is less room for them, "
                             + "https://example.com/a/very/long/path/that/does/not/fit/into/one/line/of/it"))
        XCTAssertEqual(read("❯\u{A0}short", "  next one is here", "  - a list", "  - of two points, the second of which is a good deal", "  longer than the window", columns: 60),
                       .text("short\nnext one is here\n- a list\n- of two points, the second of which is a good deal longer than the window"))
        // Two columns each.
        XCTAssertEqual(read("❯\u{A0}a请检查结账页面是否可以打开并告诉我你发现了什么问题然后", "  把所有的测试再运行一次", columns: 60),
                       .text("a请检查结账页面是否可以打开并告诉我你发现了什么问题然后把所有的测试再运行一次"))
        XCTAssertEqual(read("❯\u{A0}결제 페이지가 처음부터 열리는지 확인하고 무엇을 찾았는지", "  알려 주세요", columns: 60),
                       .text("결제 페이지가 처음부터 열리는지 확인하고 무엇을 찾았는지 알려 주세요"))
    }

    func testWhatClaudeCodeWritesIntoAnEmptyBoxIsNothing() {
        for words in ["", "\u{A0}", "\u{A0}Try \"create a util logging.py that…\"", "\u{A0}Press up to edit queued messages"] {
            XCTAssertEqual(read("❯" + words), .nothing, words)
        }
        // What the next prompt might be, in a grey a terminal's text does not show.
        for hint in ["  ⏵⏵ auto mode on (shift+tab to cycle) · ← for agents", "  ⏸ manual mode on · ? for shortcuts · ← 1 agent"] {
            XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}yes, write the tests"], below: [hint])), .nothing, hint)
        }
    }

    func testWhatIsNotAllOnTheScreenIsNotKnown() {
        XCTAssertEqual(read("❯\u{A0}[Pasted text #1 +29 lines]"), .unknown)
        XCTAssertEqual(read("❯\u{A0}look at [Image #2] and say"), .unknown)
        XCTAssertEqual(read("❯\u{A0}see issue #12 [urgent]"), .text("see issue #12 [urgent]"))
        // Higher than the terminal: the full-screen renderer says so, the other shows the end.
        let border = String(repeating: "─", count: 86)
        XCTAssertEqual(SessionDraft(screen: screen(["❯\u{A0}line number 52", "  the end"], top: border + " ↑ 51 more ───")), .unknown)
        XCTAssertEqual(SessionDraft(screen: "  line number 68\n  line number 69\n  the end\n\(border)\n  ⏵⏵ auto mode on (shift+tab to cycle)\n"), .unknown)
    }

    func testAQuestionInFrontIsNoBox() {
        let border = String(repeating: "─", count: 100), named = String(repeating: "─", count: 80) + " checkout redesign ─"
        let permission = ["⏺ Write(box.txt)", "", border, " Create file", " box.txt", " Do you want to create box.txt?", " ❯ 1. Yes", "   2. No", "",
                          " tab to amend · esc to cancel", named]
        let question = [border, "  Ask · Color", "", "  Do you like red or blue?", "", "  ❯ 1. Red", "    2. Blue", "", "  ↑/↓ to navigate · esc to cancel", named]
        for lines in [permission, question, ["% ls", "notes.txt", "% "], [], [border, border]] {
            XCTAssertEqual(SessionDraft(screen: lines.joined(separator: "\n")), .unknown, lines.first ?? "nothing")
        }
    }

    func testTheKeysThatWriteItSendNothing() {
        func keys(_ text: String) -> String { String(decoding: SessionDraft.keys(for: text), as: UTF8.self) }
        XCTAssertEqual(keys("one\n\ntwo"), "\u{1B}[200~one\u{1B}[201~\n\n\u{1B}[200~two\u{1B}[201~")
        // More than 800 characters in one paste would be "[Pasted text #1]" there.
        let long = String(repeating: "x", count: 900)
        XCTAssertEqual(keys(long).components(separatedBy: "\u{1B}[200~").dropFirst().map(\.count), [406, 406, 106])
        XCTAssertFalse(keys("one\ntwo").contains("\r"))
        // No text on a screen ends the paste, or is a key.
        XCTAssertEqual(keys("one\u{1B}[201~\rtwo\tthree\u{7F}"), "\u{1B}[200~one [201~ two three \u{1B}[201~")
    }
}
