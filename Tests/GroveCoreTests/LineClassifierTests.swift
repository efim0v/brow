// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Foundation
import XCTest
@testable import GroveCore

/// The classifier on bytes against the one on characters it replaced (`ReferenceClassifier`).
final class LineClassifierTests: XCTestCase {

    private func assertSame(_ contents: Data, _ language: LanguageDefinition, file: StaticString = #filePath, line: UInt = #line) {
        let new = CodeStatsEngine.classify(contents, language: language)
        let old = ReferenceClassifier.classify(contents: String(decoding: contents, as: UTF8.self), language: language)
        XCTAssertEqual(new, old, "\(language.name): \(String(reflecting: String(decoding: contents, as: UTF8.self)))", file: file, line: line)
    }

    func testAgreesOnTheCasesThatGoWrong() {
        let cases = [
            "", "\n", "\n\n", "\r\n", "\r\n\r\n", "a", "a\n", "a\r\n", "a\r\n\r\nb\r\n", " \t \n", "a\n ", "\r", "a\rb\n",
            "/* one\n\n two */\n", "/* a */ x()\n", "x() /* a\n b */ y()\n", "/* a */ /* b */\n", "/* a */ // b\n", "/* a */ /* b\n c */\n",
            "x /* a */\n", "*/\n", "/*/\n*/\n", "/**/\n", "\"\"\"doc\"\"\"\n", "\"\"\"\ndoc\n\"\"\"\nx = 1\n", "'''a''' + b\n", "x = \"\"\"\n# no\n\"\"\"\n",
            "=begin\ntext\n=end\nputs 1\n", " =begin\nx\n =end\n", "=begin\n =end\n=end trailing\n", "=begin =end\nx\n",
            "--[[ a\n b ]]\n", "x = 1 --[[ a\n b ]]\n", "<!-- a\n\n--> <p>\n", "<p><!-- a --></p>\n", "# a\n  # b\n#\n",
            "\u{A0}\n", "\u{A0} \u{3000}\t\n", "\u{A0}// a\n", "\u{2003}\u{2003}x\n", "\u{FEFF}// a\n", "\u{200B}\n", "é\n", "/* é */ é\n", "漢字 // ×\n",
            "let s = \"/*\"\nlet t = 1\n", "a//b\n", "/ / a\n", "/\n*\n", "/*", "/*\n", "/* a\r\n b\r\n*/\r\n", "//\r\n", "\u{0B}\n", "\u{0C}\n",
        ]
        for language in CodeStatsEngine.languageTable {
            for text in cases { assertSame(Data(text.utf8), language) }
        }
    }

    /// Files put together at random from what the rules look at. Pieces are joined as they
    /// are, so tokens also meet, overlap and break across lines.
    func testAgreesOnRandomFiles() {
        var random = SplitMix(state: 20_261_222)
        let pieces = ["//", "/*", "*/", "/", "*", "#", "--", "--[[", "]]", "<!--", "-->", "\"\"\"", "'''", "\"", "=begin", "=end",
                      "\n", "\n", "\n", "\r\n", " ", "  ", "\t", "x", "let a = 1", "\u{A0}", "\u{3000}", "é", "漢", "🙂"]
        for _ in 0..<6000 {
            let text = (0..<Int.random(in: 0...24, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            assertSame(Data(text.utf8), CodeStatsEngine.languageTable.randomElement(using: &random)!)
        }
    }

    /// This package's own sources: real text, and enough of it.
    func testAgreesOnRealFiles() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GroveCore")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20)
        for file in files {
            let contents = try Data(contentsOf: file)
            XCTAssertEqual(CodeStatsEngine.classify(contents, language: CodeStatsEngine.languageTable[0]),
                           ReferenceClassifier.classify(contents: String(decoding: contents, as: UTF8.self), language: CodeStatsEngine.languageTable[0]),
                           file.lastPathComponent)
        }
    }

    func testLanguageOfAPath() {
        for path in ["a.swift", "A.SWIFT", "dir.d/b.test.ts", "Имя.kt", "x/.hidden.py", "a.xhtml", "a b.md", "x.tar.json"] {
            XCTAssertEqual(CodeStatsEngine.countedLanguage(of: path), ReferenceClassifier.language(forPath: path), path)
            XCTAssertNotNil(CodeStatsEngine.countedLanguage(of: path), path)
        }
        for path in ["", ".swift", "dir/.swift", "Makefile", "a.", "a.swift/x", "swift", "a.unknownextension", "a.txt", "dir.swift/Makefile"] {
            XCTAssertNil(CodeStatsEngine.countedLanguage(of: path), path)
            XCTAssertNil(ReferenceClassifier.language(forPath: path), path)
        }
        for path in ["build/a.swift", "x/node_modules/y/a.js", ".worktrees/w/a.swift", "app/.next/a.js"] {
            XCTAssertNil(CodeStatsEngine.countedLanguage(of: path), path)
        }
        XCTAssertNotNil(CodeStatsEngine.countedLanguage(of: "builds/a.swift"))
        XCTAssertNotNil(CodeStatsEngine.countedLanguage(of: "x/rebuild/a.swift"))
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
