// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import XCTest
@testable import GroveCore

/// `brow queue` and `brow move` as a script runs them, in a home of the test's own.
final class SessionCommandsTests: XCTestCase {
    private var home: URL!
    private let first = "aaaaaaaa-0000-4000-8000-000000000001"
    private let copy = "bbbbbbbb-0000-4000-8000-000000000002"

    override func setUpWithError() throws {
        home = URL(fileURLWithPath: AccountReadiness.realPath(try Fixture.tempDir("commands").path))
        for (account, lines) in [("pear", (first, #"{"type":"user","message":{"role":"user","content":"Paint the boat"}}"#)),
                                 ("plum", (copy, #"{"type":"derived-from","v":1,"sessions":[{"id":"\#(first)","via":"fork"}]}"#))] {
            let project = home.appendingPathComponent(".claude-accounts/\(account)/projects/-harbor")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: home.appendingPathComponent(".claude-accounts/\(account)/.claude.json"))
            try Data((lines.1 + "\n").utf8).write(to: project.appendingPathComponent(lines.0 + ".jsonl"))
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func brow(_ arguments: String...) throws -> (code: Int32, output: String, error: String) {
        try brow(arguments, ["BROW_STATE_DIR": home.appendingPathComponent("state").path])
    }

    private func brow(_ arguments: [String], _ variables: [String: String]) throws -> (code: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = try browTool()
        process.arguments = arguments
        process.environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": "/usr/bin:/bin"].merging(variables) { $1 }
        let (out, err) = (Pipe(), Pipe())
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let error = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: error, as: UTF8.self))
    }

    /// A branch the user has made says it comes from the first one too, and is no move of Brow's.
    func testAQueueIsTheConversationsAndNotABranchsOfIt() throws {
        XCTAssertEqual(try brow("queue", "aaaaaaaa", "--set", "plum,pear").output, "\(first)  plum → pear\n")
        XCTAssertEqual(try brow("queue", copy).output, "\(copy)  no queue\n")
        let state = home.appendingPathComponent("state")
        try HarnessStore(folder: HarnessFolder(root: state)).recordMove(from: first, to: copy)
        try AccountQueueStore(folders: SessionFolders(root: state)).follow(from: first, to: copy)
        XCTAssertEqual(try brow("queue", copy).output, "\(copy)  plum → pear\n")
        XCTAssertEqual(try brow("queue", first).output, "\(copy)  plum → pear\n", "by its old name too")
        XCTAssertEqual(try brow("queue").output, "\(copy)  plum → pear\n")

        let readings = home.appendingPathComponent("readings.json")
        try Data(#"[{"account":"plum","windows":[{"kind":"week","used":96,"resetsAt":"2100-01-01T00:00:00Z"}]}]"#.utf8).write(to: readings)
        XCTAssertEqual(try brow("queue", first, "--next", "--readings", readings.path).output, "wait to plum until 2100-01-01T00:00:00Z\n")
        try Data(#"[{"account":"pear","windows":[{"kind":"week","used":9}]}]"#.utf8).write(to: readings)
        XCTAssertEqual(try brow("queue", first, "--next", "--readings", readings.path).output, "move to pear\n", "it is under plum now")

        XCTAssertEqual(try brow("queue", first, "--set", "pear,plum,credits").output, "\(copy)  pear → plum → usage credits\n")
        try Data(#"[{"account":"pear","credits":"on","windows":[{"kind":"week","used":9}]}]"#.utf8).write(to: readings)
        XCTAssertTrue(try brow("queue", first, "--next", "--readings", readings.path).error.hasPrefix("note: pear has usage credits switched on"))

        XCTAssertEqual(try brow("queue", copy, "--clear").code, 0)
        XCTAssertEqual(try brow("queue").output, "")
    }

    /// Neither the account a conversation goes on under nor its usage credits are an agent's to
    /// choose, and least of all another session's.
    func testAnAgentMovesNoSessionAndSetsNoQueue() throws {
        let inside = ["CLAUDE_CODE_SESSION_ID": "cccccccc-0000-4000-8000-000000000003"]
        let state = home.appendingPathComponent("Library/Application Support/Brow")
        for arguments in [["move", first, "--to", "plum"], ["move", first], ["move", "--recover"], ["queue", first, "--set", "plum,credits"],
                          ["queue", first, "--clear"]] {
            let refused = try brow(arguments, inside)
            XCTAssertEqual(refused.code, 1, "\(arguments)")
            XCTAssertEqual(refused.error, "Only the user moves sessions and sets their accounts, in Brow or in a terminal of their own.\n")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path), "nothing was begun")
        XCTAssertEqual(try brow(["queue", first], inside).output, "\(first)  no queue\n", "it may look")

        XCTAssertEqual(try brow(["queue", first, "--set", "plum,credits"], [:]).output, "\(first)  plum → usage credits\n", "a person's terminal")
        XCTAssertEqual(try brow(["queue", first, "--clear"], [:]).code, 0)
    }

    func testWhatItDoesNotKnowIsSaid() throws {
        let unknown = try brow("queue", first, "--set", "fig")
        XCTAssertEqual(unknown.code, 2)
        XCTAssertTrue(unknown.error.contains("no account called fig. There are: "), unknown.error)
        let still = try brow("move", first, "--to", "plum")
        XCTAssertEqual(still.code, 1)
        XCTAssertEqual(still.error, "There is no transcript of this session that can be opened.\n", "it names no folder")
        XCTAssertEqual(try brow("move", first).code, 1)
        let none = try brow("move", "cccccccc", "--to", "plum")
        XCTAssertEqual(none.code, 1)
        XCTAssertEqual(none.error, "no session cccccccc, or more than one that starts so\n")
        XCTAssertEqual(try brow("move").code, 2)
        XCTAssertEqual(try brow("run").code, 2)
    }
}
