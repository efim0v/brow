// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

final class LaunchSettingsTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("state/one.settings.json") }

    override func setUpWithError() throws { root = try Fixture.tempDir("launch-settings") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func adding(_ arguments: String...) throws -> [String] {
        try LaunchSettings.adding(LaunchSettings.whenQueued, to: arguments, in: root.path, file: file)
    }

    func testAQuestionClosesByItselfInASessionWithAQueue() throws {
        XCTAssertEqual(try adding("--verbose"), ["--verbose", "--settings", #"{"askUserQuestionTimeout":"10m"}"#])
    }

    func testWhatTheSessionCarriesStays() throws {
        let merged = #"{"askUserQuestionTimeout":"10m","hooks":{"Stop":[]}}"#
        XCTAssertEqual(try adding("--settings", #"{"hooks":{"Stop":[]}}"#, "--verbose"), ["--settings", merged, "--verbose"])
        XCTAssertEqual(try adding(#"--settings={"hooks":{"Stop":[]}}"#), ["--settings", merged])
        XCTAssertEqual(try adding("--settings", #"{"askUserQuestionTimeout":"60s"}"#), ["--settings", #"{"askUserQuestionTimeout":"60s"}"#],
                       "the user's own word on it")
    }

    /// A settings file may hold keys: they stay out of the command line, which any process can read.
    func testAFileIsCopiedForTheUserAlone() throws {
        let own = root.appendingPathComponent("mine.json")
        try Data(#"{"env":{"HARBOR":"1"}}"#.utf8).write(to: own)
        XCTAssertEqual(try adding("--settings", "mine.json"), ["--settings", file.path], "as seen from the session's folder")
        PrivateFile.remove(file)
        XCTAssertEqual(try adding("--settings", own.path), ["--settings", file.path])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"askUserQuestionTimeout":"10m","env":{"HARBOR":"1"}}"#)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try String(contentsOf: own, encoding: .utf8), #"{"env":{"HARBOR":"1"}}"#)
    }

    func testWhatCannotBeReadIsLeftToClaudeCode() throws {
        for value in ["/nowhere/settings.json", "{oops"] { XCTAssertEqual(try adding("--settings", value), ["--settings", value]) }
        XCTAssertEqual(try adding("--settings"), ["--settings"])
    }
}
