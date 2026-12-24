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

    func testEveryCommandAnswersHelp() throws {
        for command in ["scan", "create", "doctor", "session", "move", "queue", "run", "plugin", "mcp", "hook", "ask", "questions", "bus"] {
            for help in ["--help", "-h"] {
                let answer = try brow(command, help)
                XCTAssertEqual(answer.code, 0, "\(command) \(help)")
                XCTAssertTrue(answer.output.contains("brow \(command)"), "\(command) \(help)")
                XCTAssertEqual(answer.error, "", "\(command) \(help)")
            }
        }
        XCTAssertEqual(try brow("help", "bus").output, try brow("bus", "--help").output)
        XCTAssertEqual(try brow("help", "nothing").code, 1)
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

    /// The plugin of a newer Brow, until that has been opened once: a hook that ends with 2 wakes
    /// the session and hands it what the tool printed.
    func testAHookOfANewerPluginWakesNobody() throws {
        for call in [["bus", "wait-longer"], ["tomorrow", "wait"], ["hook", "tomorrow"]] {
            XCTAssertEqual(try brow(call[0], call[1]).code, 1, "\(call)")
        }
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

    /// Pear's session of a boat, closed, and a stand-in for `claude` in this home that opens it on Plum unless `mark` says otherwise.
    private func closedBoat(_ mark: String) throws -> String {
        let fm = FileManager.default
        let work = home.appendingPathComponent("harbor").path, bin = home.appendingPathComponent(".local/bin")
        for folder in [work, bin.path] { try fm.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try Data(SessionMoverTests.standIn.utf8).write(to: bin.appendingPathComponent("claude"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("claude").path)
        let boat = "dddddddd-0000-4000-8000-000000000004"
        for account in ["pear", "plum"] {
            let dir = home.appendingPathComponent(".claude-accounts/\(account)")
            try JSONSerialization.data(withJSONObject: ["hasCompletedOnboarding": true, "projects": [work: ["hasTrustDialogAccepted": true]]])
                .write(to: dir.appendingPathComponent(".claude.json"))
            try fm.createDirectory(at: dir.appendingPathComponent("projects/\(ClaudeService.mangle(work))"), withIntermediateDirectories: true)
        }
        try Data((#"{"type":"user","entrypoint":"cli","cwd":"\#(work)","message":{"role":"user","content":"Paint"},"timestamp":"2026-10-15T00:00:00.000Z"}"# + "\n").utf8)
            .write(to: home.appendingPathComponent(".claude-accounts/pear/projects/\(ClaudeService.mangle(work))/\(boat).jsonl"))
        try Data().write(to: home.appendingPathComponent(".claude-accounts/plum/" + mark))
        return boat
    }

    /// A session that was closed does not "still run" when it could not be opened.
    func testAClosedSessionThatCannotBeOpenedIsSaidToBeClosed() throws {
        let boat = try closedBoat("no-copy")
        let failed = try brow("move", boat, "--to", "plum")
        XCTAssertEqual(failed.code, 1)
        XCTAssertTrue(failed.output.hasPrefix("not moved: \(boat) is closed, as before\n"), failed.output + failed.error)
        XCTAssertTrue(failed.output.contains("Disk is full"), failed.output)
    }

    /// In a terminal the session opens right there. When it does not, the shell gets its terminal
    /// back as it was, and nothing of the start stays behind.
    func testAnOpeningInThisTerminalThatFailsGivesItBack() throws {
        let boat = try closedBoat("broken"), state = home.appendingPathComponent("state")
        let terminal = try PtySession("/bin/sh", ["-c", #""$0" "$@"; echo "ended $?"; stty -a"#, browTool().path, "move", boat, "--to", "plum"],
                                      environment: ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "xterm",
                                                    "BROW_STATE_DIR": state.path])
        _ = terminal.waitForEnd(60)
        XCTAssertTrue(terminal.output.contains("not moved: \(boat) is closed, as before"), terminal.output)
        XCTAssertTrue(terminal.output.contains("ended 1"), terminal.output)
        XCTAssertTrue(terminal.output.contains(" icanon"), terminal.output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: SessionFolders(root: state).runs.path), [])
    }

    /// A look changes nothing, and an agent may take one.
    func testALookSettlesNoMove() throws {
        let boat = try closedBoat("no-copy"), journals = MoveJournals(folders: SessionFolders(root: home.appendingPathComponent("state")))
        let nobody = ProcessIdentity(pid: 99_999, startedAt: 1)
        let left = MoveJournal(id: "left", step: .ending, at: Date().timeIntervalSince1970, times: [:], mover: nobody, root: first, oldSession: first,
                               newSession: copy, old: nobody, from: "/made-up/pear", to: "/made-up/plum", cwd: home.path, transcript: "/made-up/none",
                               place: nil, run: "ab12", wasWorking: false, original: nil, copy: nil)
        try journals.write(left)
        XCTAssertEqual(try brow("move", boat, "--to", "plum", "--dry-run").code, 0)
        XCTAssertEqual(journals.latest(left)?.step, .ending)
        XCTAssertEqual(try brow("move", "--recover").code, 0)
        XCTAssertEqual(journals.latest(left)?.step, .lost)
    }
}
