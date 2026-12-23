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

    func testListsAndObjectsAreJoined() throws {
        let added: [String: Any] = ["permissions": ["additionalDirectories": ["/x/field-notes", "/x/gulls"]], "ultracode": true]
        let own = #"{"permissions":{"additionalDirectories":["/x/gulls"],"allow":["Bash(ls)"]},"ultracode":false}"#
        XCTAssertEqual(try LaunchSettings.adding(added, to: ["--settings", own], in: root.path, file: file).last,
                       #"{"permissions":{"additionalDirectories":["/x/gulls","/x/field-notes"],"allow":["Bash(ls)"]},"ultracode":false}"#)
    }

    // MARK: - What another account would do otherwise

    private func settings(_ account: String, _ own: [String: Any] = [:], started arguments: [String] = []) throws -> SessionSettings {
        let dir = root.appendingPathComponent(account)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: own).write(to: dir.appendingPathComponent("settings.json"))
        return SessionSettings(configDir: dir.path, folder: root.path, given: .init(arguments: arguments, folder: root.path))
    }

    private func added(_ mine: SessionSettings, _ theirs: SessionSettings, _ now: ClaudeLaunchFlags.Now = .init(model: "claude-opus-5-5[1m]"))
        throws -> [String] {
        let added = mine.added(to: theirs, now: now, folders: [])
        let settings = String(decoding: try JSONSerialization.data(withJSONObject: added.settings, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        return [settings] + added.flags
    }

    func testTwoAccountsThatSayTheSameNeedNoWord() throws {
        XCTAssertEqual(try added(settings("work"), settings("spare")), ["{}"])
        let same: [String: Any] = ["ultracode": true, "autoCompactWindow": 400_000]
        XCTAssertEqual(try added(settings("work", same), settings("spare", same)), ["{}"])
    }

    func testTheWindowBeforeACompactionGoesAlong() throws {
        let own: [String: Any] = ["autoCompactWindow": 300_000, "modelSettings": ["claude-opus-5-5": ["autoCompactWindow": 1_000_000]]]
        XCTAssertEqual(try added(settings("work", own), settings("spare")), ["{}", "--autocompact", "1000000"])
        XCTAssertEqual(try added(settings("work", own), settings("spare"), .init(model: "claude-haiku-4-5-20251001")), ["{}", "--autocompact", "300000"])
        XCTAssertEqual(try added(settings("work"), settings("spare", own)), ["{}", "--autocompact", "auto"])
        // Given by an earlier move, it holds in this process and is no setting of the account's.
        XCTAssertEqual(try added(settings("work", started: ["--autocompact", "500000"]), settings("spare", own)), ["{}", "--autocompact", "500000"])
        XCTAssertEqual(try added(settings("work", started: ["--autocompact", "1000000"]), settings("spare", own)), ["{}"])
        XCTAssertEqual(try added(settings("work", own, started: ["--autocompact=200000"]), settings("spare", started: ["--autocompact=200000"])), ["{}"],
                       "the user's own flag goes along by itself")
    }

    /// Notes are kept by account, under the name of the project: one folder of them goes from
    /// account to account with the conversation, and needs no word where it is at home.
    func testTheNotesAreTheOnesTheSessionHasUsedSoFar() throws {
        let notes = try settings("work").memory
        XCTAssertTrue(notes.hasPrefix(root.path + "/work/projects/"))
        XCTAssertEqual(try added(settings("work"), settings("spare")), ["{}"], "there are none")
        try FileManager.default.createDirectory(atPath: notes, withIntermediateDirectories: true)
        let given = #"{"autoMemoryDirectory":"\#(notes)"}"#
        XCTAssertEqual(try added(settings("work"), settings("spare")), [given])
        XCTAssertEqual(try added(settings("spare", started: ["--settings", given]), settings("personal")), [given])
        XCTAssertEqual(try added(settings("spare", started: ["--settings", given]), settings("work")), ["{}"])
        XCTAssertEqual(try added(settings("work"), settings("spare", ["autoMemoryDirectory": notes])), ["{}"])
    }

    func testUltracodeStaysAsItIs() throws {
        var now = ClaudeLaunchFlags.Now()
        now.ultracode = true
        XCTAssertEqual(try added(settings("work"), settings("spare"), now), [#"{"ultracode":true}"#])
        XCTAssertEqual(try added(settings("work"), settings("spare", ["ultracode": true]), now), ["{}"])
        now.ultracode = false
        XCTAssertEqual(try added(settings("work"), settings("spare", ["ultracode": true]), now), [#"{"ultracode":false}"#])
        now.ultracode = nil
        XCTAssertEqual(try added(settings("work", started: ["--settings", #"{"ultracode":true}"#]), settings("spare"), now), [#"{"ultracode":true}"#],
                       "moved again before it has said anything")
    }

    func testFoldersBesideTheSessionsOwn() throws {
        let own: [String: Any] = ["permissions": ["additionalDirectories": ["/x/gulls"]]]
        var now = ClaudeLaunchFlags.Now()
        now.newFolders = ["/x/tides"]
        let spare = try settings("spare", own, started: ["--add-dir", "/x/pier"])
        XCTAssertEqual(try settings("work", own, started: ["--add-dir", "/x/pier"]).folders(missingFrom: spare, now: now), ["/x/tides"])
        now.folders = ["/x/pier", "/x/field-notes"]
        XCTAssertEqual(try settings("work", own).folders(missingFrom: spare, now: now), ["/x/field-notes", "/x/tides"], "as the session has them now")
    }

    func testWhatCannotBeReadIsLeftToClaudeCode() throws {
        for value in ["/nowhere/settings.json", "{oops"] { XCTAssertEqual(try adding("--settings", value), ["--settings", value]) }
        XCTAssertEqual(try adding("--settings"), ["--settings"])
    }
}
