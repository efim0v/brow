// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class PathsTests: XCTestCase {
    func testExpandTildeAlone() {
        XCTAssertEqual(expandTilde("~"), NSHomeDirectory())
    }

    func testExpandTildePrefix() {
        XCTAssertEqual(expandTilde("~/Projects/grove"), NSHomeDirectory() + "/Projects/grove")
    }

    func testExpandTildeAbsolutePathUnchanged() {
        XCTAssertEqual(expandTilde("/usr/local/bin"), "/usr/local/bin")
    }

    func testExpandTildeRelativePathUnchanged() {
        XCTAssertEqual(expandTilde("relative/path"), "relative/path")
    }

    func testShellQuotePlain() {
        XCTAssertEqual(shellQuote("plain"), "'plain'")
    }

    func testShellQuoteSpacesAndDollarStayLiteral() {
        XCTAssertEqual(shellQuote("a b $HOME"), "'a b $HOME'")
    }

    func testShellQuoteEmbeddedSingleQuote() {
        XCTAssertEqual(shellQuote("it's"), "'it'\\''s'")
    }

    func testShellQuoteRoundTripThroughShell() throws {
        let tricky = "it's a \"test\" with $HOME, spaces & 'quotes'"
        let out = try Fixture.sh("printf '%s' \(shellQuote(tricky))")
        XCTAssertEqual(out, tricky)
    }

    func testWhatWasQuotedIsReadBack() {
        for text in ["", "plain", "it's", "'", "\\", "\\'", "a\\012b", "two\nlines\tand 'quotes'\n", "\u{03}\\", "\u{7F}7", "ü 日本 🙂\u{1B}"] {
            XCTAssertEqual(shellUnquote(shellQuote(text) + "\nexport IT"), text)
        }
        for open in ["", "plain", "$HOME", "'open", "$'open", "$'open\\'", "$'\\"] { XCTAssertNil(shellUnquote(open), open) }
    }

    /// A name with ^C and Return in it, typed into a shell as every line of Brow's is: quotes do not
    /// hold those two, and what follows them would run.
    func testAFolderNameCannotRunACommandInTheTerminal() throws {
        let root = AccountReadiness.realPath(try Fixture.tempDir("typed").path)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let name = "shop\u{03}\rtouch pwned\r\u{1B}[200~\t it's \\n\n $(touch pwned) \u{7F}ü"
        let folder = root + "/" + name
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        XCTAssertFalse(shellQuote(folder).unicodeScalars.contains { $0.properties.generalCategory == .control })
        XCTAssertEqual(shellQuote("two\nlines"), "'two\nlines'", "every shell reads it, fish too")
        for shell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            XCTAssertEqual(try Fixture.sh("\(shell) -c \(shellQuote("printf %s " + shellQuote(folder)))"), folder, shell)
        }
        let terminal = try PtySession("/bin/zsh", ["-f", "-i"], environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm", "HOME": root], cwd: root)
        terminal.wait(for: "% ")
        terminal.send("cd \(shellQuote(folder)) && touch here && echo do''ne\r")
        terminal.wait(for: "done")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root), [name])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), ["here"])
    }

    func testWhatNobodySeesGoesAndTheRestStays() {
        XCTAssertEqual("Publish \u{202E}ton od\u{202C} it?\u{1B}]52;c;cm0=\u{07}\r".withoutHidden, "Publish ton od it?]52;c;cm0=")
        XCTAssertEqual("a\u{200B}\u{00AD}\u{3164}b\u{FE0F}\u{E0101}\u{E0102}\u{E0041}c\u{85}d".withoutHidden, "ab\u{FE0F}cd", "an emoji may need the one selector")
        for text in ["plain", "two\nlines\tand a tab", "Größe, выложить, 重要, سلام", "می\u{200C}خواهم", "❤️‍🔥 👨‍👩‍👧 1️⃣ 🇪🇺 👍🏽"] {
            XCTAssertEqual(text.withoutHidden, text)
        }
    }

    func testAccountKeyIsEightHexAndTrailingSlashInsensitive() {
        let a = accountKey("/Users/x/.claude-accounts/work")
        let b = accountKey("/Users/x/.claude-accounts/work/")
        XCTAssertEqual(a, b)                                  // trailing slash ignored
        XCTAssertEqual(a.count, 8)
        XCTAssertTrue(a.allSatisfy { $0.isHexDigit && ($0.isNumber || $0.isLowercase) })
    }

    func testTheDefaultAccountKeepsItsClaudeJSONInTheHomeFolder() {
        XCTAssertEqual(claudeJSONPath(configDir: "/Users/x/.claude/", home: "/Users/x"), "/Users/x/.claude.json")
        XCTAssertEqual(claudeJSONPath(configDir: "/Users/x/.claude-accounts/work", home: "/Users/x"),
                       "/Users/x/.claude-accounts/work/.claude.json")
    }

    func testAResolvedPathIsTheKernelsAndNilForWhatIsNotThere() {
        XCTAssertEqual(resolvedPath("/tmp"), "/private/tmp")
        XCTAssertNil(resolvedPath("/tmp/brow-nothing-is-here"))
    }

    func testAccountKeyMatchesKeychainServiceScheme() {
        let dir = "/Users/x/.claude-accounts/work"
        XCTAssertEqual(KeychainCredentialsReader.serviceName(configDir: dir),
                       "Claude Code-credentials-\(accountKey(dir))")
    }
}
