// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import XCTest
@testable import GroveCore

/// `brow run`, the real tool on a real terminal: what the session under it sees must be what
/// it would see without it.
final class SessionSupervisorTests: XCTestCase {
    private var folder: URL!
    private var folders: SessionFolders!
    private var runs: SupervisorRuns!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("supervisor-\(UUID().uuidString)")
        folders = SessionFolders(root: folder)
        runs = SupervisorRuns(folders: folders)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var environment: [String: String] { ["PATH": "/usr/bin:/bin", "BROW_STATE_DIR": folder.path, "TERM": "xterm"] }

    private func supervise(_ script: String) throws -> PtySession {
        try PtySession(browTool().path, ["run", "--", "/bin/sh", "-c", script], environment: environment)
    }

    private func onlyRun(file: StaticString = #filePath, line: UInt = #line) throws -> SupervisorRuns.Run {
        eventually(file: file, line: line) { runs.live().first?.child != nil }
        return try XCTUnwrap(runs.live().first, file: file, line: line)
    }

    private func hold(_ id: String, fallback: String, mover: ProcessIdentity = .current) throws {
        try runs.setHold(.init(mover: mover, message: "Moving…", fallback: shell(fallback)), for: id)
    }

    private func shell(_ script: String) -> SupervisedCommand {
        SupervisedCommand(executable: "/bin/sh", arguments: ["-c", script])
    }

    /// Its mover has let go of it before there was anything to run, and says why where it was asked.
    func testAnOpeningThatIsCalledOffGivesTheTerminalBack() throws {
        try hold("ab12", fallback: "echo never")
        let terminal = try PtySession("/bin/sh", ["-c", #""$0" run ab12; stty -a"#, browTool().path], environment: environment)
        terminal.wait(for: "Moving…")
        runs.clearHold("ab12")
        _ = terminal.waitForEnd()
        XCTAssertTrue(terminal.output.contains(" icanon"), terminal.output)
        XCTAssertFalse(terminal.output.contains("-echo "), terminal.output)
        XCTAssertFalse(terminal.output.contains("nothing to run"), terminal.output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folders.runs.path), [])
    }

    /// Brow went away before the terminal it had asked for was there, and none came.
    func testAHoldNobodyCameForGoes() throws {
        let nobody = ProcessIdentity(pid: 99_999, startedAt: 1)
        for (id, age, mover) in [("old1", 200.0, nobody), ("old2", 200, .current), ("new1", 5, nobody)] {
            try runs.setHold(.init(mover: mover, at: Date(timeIntervalSinceNow: -age), message: "Opening…", fallback: shell("true")), for: id)
            try Data("{}".utf8).write(to: runs.settingsFile(id, session: "made-up"))
        }
        XCTAssertEqual(runs.live(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folders.runs.path).sorted(),
                       ["new1.hold.json", "new1.made-up.settings.json", "old2.hold.json", "old2.made-up.settings.json"])
    }

    // MARK: - Nothing in the way

    func testTheExitCodeIsTheChilds() throws {
        let terminal = try supervise("exit 7")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 7)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folders.runs.path), [], "nothing is left behind")
    }

    func testAChildEndedByASignalEndsTheSupervisorByTheSameOne() throws {
        let terminal = try supervise("kill -TERM $$")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) & 0x7F, SIGTERM)
    }

    func testKeysAndTheWindowsSizeReachTheChild() throws {
        let terminal = try supervise("stty size; trap 'stty size' WINCH; echo ready; read a; echo got:$a; read b; echo then:$b")
        terminal.wait(for: "30 100")
        terminal.wait(for: "ready")
        terminal.resize(columns: 133, rows: 44)
        terminal.send("mango\n")
        terminal.wait(for: "got:mango")
        terminal.send("papaya\n")
        terminal.wait(for: "then:papaya")
        terminal.wait(for: "44 133")
        XCTAssertEqual(terminal.waitForEnd(), 0)
    }

    func testCtrlCGoesToTheChildAndLeavesTheSupervisorWaitingForIt() throws {
        let terminal = try supervise(#"exec perl -e '$|=1; $SIG{INT}=sub{print "caught\n"}; print "ready\n"; <STDIN>; exit 3'"#)
        terminal.wait(for: "ready")
        terminal.send("\u{3}")
        terminal.wait(for: "caught")
        terminal.send("x\n")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 3)
    }

    /// Under a shell with job control, as a user has it: Ctrl-Z gives the shell back, `fg` the
    /// session.
    func testCtrlZStopsBothAndForegroundWakesBoth() throws {
        let terminal = try PtySession("/bin/zsh", ["-f", "-i"], environment: environment)
        terminal.wait(for: "% ")
        terminal.send("\(try browTool().path) run -- /bin/sh -c 'echo up; read a; echo got:$a; exit 5'\r")
        terminal.wait(for: "up\r\n")
        let run = try onlyRun()
        terminal.send("\u{1A}")
        terminal.wait(for: "suspended")
        XCTAssertEqual(ProcessTable.kin(of: run.supervisor.pid)?.isStopped, true)
        XCTAssertEqual(try ProcessTable.kin(of: XCTUnwrap(run.child).pid)?.isStopped, true)
        terminal.send("fg\r")
        terminal.wait(for: "continued")
        terminal.send("kiwi\n")
        terminal.wait(for: "got:kiwi")
        terminal.send("echo code:$?\r")
        terminal.wait(for: "code:5")
    }

    /// Signals that come while the numbers they go by are being set: they end the run as signals do.
    func testASignalAtTheWorstMomentIsStillOnlyASignal() throws {
        for _ in 0..<12 {
            let terminal = try supervise("exec sleep 20")
            eventually { runs.live().first?.child != nil }
            // Until it has ended and not beyond: its number is nobody else's before `waitForEnd`.
            var info = siginfo_t()
            while waitid(P_PID, id_t(terminal.pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == 0 {
                for _ in 0..<50 { kill(terminal.pid, SIGTERM); kill(terminal.pid, SIGHUP) }
            }
            let status = try XCTUnwrap(terminal.waitForEnd())
            XCTAssertTrue([SIGTERM, SIGHUP].contains(status & 0x7F), "it ended with \(status): \(terminal.output.suffix(300))")
        }
    }

    /// A session that ends, or stops, before it has read what its user had typed: the shell reads
    /// next, and would run every line.
    func testADraftTheSessionHasNotReadNeverReachesTheShell() throws {
        let session = "aaaaaaaa-0000-4000-8000-000000000001", account = folder.appendingPathComponent("plum").path
        try FileManager.default.createDirectory(atPath: account + "/sessions", withIntermediateDirectories: true)
        for end in ["exit 5", "kill -STOP $$; exit 5"] {
            let record = #"{\"pid\":$$,\"sessionId\":\"\#(session)\",\"cwd\":\"/\",\"kind\":\"interactive\",\"startedAt\":$(date +%s)000,\"status\":\"idle\"}"#
            var command = shell("stty -icanon -echo; echo \"\(record)\" > $CLAUDE_CONFIG_DIR/sessions/$$.json; echo up; sleep 1; stty icanon echo; \(end)")
            command.arguments += ["--resume", session]
            command.set = ["CLAUDE_CONFIG_DIR": account]
            command.draft = "echo ran:$((2 * 3))\necho ran:$((3 * 3))"
            try runs.setNext(command, for: "ab12")
            let terminal = try PtySession("/bin/zsh", ["-f", "-i"], environment: environment)
            terminal.wait(for: "% ")
            terminal.send("\(try browTool().path) run ab12\r")
            terminal.wait(for: "up\r\n")
            if end.hasPrefix("kill") { terminal.wait(for: "suspended") } else { eventually { runs.live().isEmpty } }
            terminal.send("echo here:$((6 * 7))\r")
            terminal.wait(for: "here:42")
            XCTAssertFalse(terminal.output.contains("ran:6") || terminal.output.contains("ran:9"), terminal.output)
            terminal.send("fg\r")
            eventually { runs.live().isEmpty }
        }
    }

    func testAMissingCommandIsSaidAndCountsAsNotFound() throws {
        let terminal = try PtySession(browTool().path, ["run", "--", "/no/such/program"], environment: environment)
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 127)
        XCTAssertTrue(terminal.output.contains("/no/such/program"), terminal.output)
    }

    // MARK: - One session after another

    func testUnderAHoldTheNextCommandTakesTheTerminal() throws {
        let command = "\(try browTool().path) run -- /bin/sh -c 'stty -echo -icanon; echo first; exec sleep 100'"
        let terminal = try PtySession("/bin/sh", ["-c", command + "; code=$?; stty -a; echo code:$code"], environment: environment)
        terminal.wait(for: "first")
        let run = try onlyRun()
        XCTAssertEqual(try runs.supervising(XCTUnwrap(run.child).pid)?.id, run.id)
        try hold(run.id, fallback: "echo wrong")
        kill(try XCTUnwrap(run.child).pid, SIGTERM)
        terminal.wait(for: "Moving…")
        // Typed while nothing runs: kept for the next one, and not shown twice.
        terminal.send("early")
        usleep(200_000)
        XCTAssertFalse(terminal.output.contains("early"))
        try runs.setNext(SupervisedCommand(executable: "/bin/sh",
                                           arguments: ["-c", "echo second:$FRUIT:$GONE:$PWD; read a; echo got:$a; exit 4"],
                                           set: ["FRUIT": "fig"], unset: ["GONE"], cwd: "/usr/share"), for: run.id)
        terminal.wait(for: "second:fig::/usr/share")
        eventually { runs.run(run.id)?.starts == 2 && runs.run(run.id)?.child != nil }
        runs.clearHold(run.id)
        terminal.send("\n")
        terminal.wait(for: "got:early")
        terminal.wait(for: "code:4")        // with the hold gone, the end is the end
        XCTAssertTrue(terminal.output.contains("lflags: icanon isig iexten echo "), "the shell gets its terminal back")
    }

    func testWhenTheMoverIsGoneTheSessionComesBackByItself() throws {
        let terminal = try supervise("echo first; exec sleep 100")
        terminal.wait(for: "first")
        let run = try onlyRun()
        try hold(run.id, fallback: "echo back; read a; exit 6", mover: ProcessIdentity(pid: 99_999, startedAt: 1))
        kill(try XCTUnwrap(run.child).pid, SIGTERM)
        terminal.wait(for: "back")
        XCTAssertNil(runs.hold(run.id))
        terminal.send("\n")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 6)
    }

    /// The mover died before it had ended the session. Its user leaves it, minutes later: that is
    /// an end, and the session does not come back.
    func testASessionItsUserLeavesStaysClosed() throws {
        let terminal = try supervise("echo first; read a; exit 9")
        terminal.wait(for: "first")
        let run = try onlyRun()
        try hold(run.id, fallback: "echo wrong", mover: ProcessIdentity(pid: 99_999, startedAt: 1))
        terminal.send("\n")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 9)
        XCTAssertFalse(terminal.output.contains("wrong"))
    }

    /// The copy does not start, and nobody is there to go back: the supervisor does.
    func testWhenTheNextOneDoesNotStartAndTheMoverIsGoneTheSessionComesBack() throws {
        let terminal = try supervise("echo first; exec sleep 100")
        terminal.wait(for: "first")
        let run = try onlyRun()
        try hold(run.id, fallback: "echo back; exit 6", mover: ProcessIdentity(pid: 99_999, startedAt: 1))
        try runs.setNext(SupervisedCommand(executable: "/no/such/program", arguments: []), for: run.id)
        kill(try XCTUnwrap(run.child).pid, SIGTERM)
        terminal.wait(for: "back")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 6)
    }

    /// With no room for another file the session can still be started as it was.
    func testTheFallbackIsStartedByANameAlone() throws {
        let terminal = try supervise("echo first; exec sleep 100")
        terminal.wait(for: "first")
        let run = try onlyRun()
        try hold(run.id, fallback: "echo back; exit 6")
        kill(try XCTUnwrap(run.child).pid, SIGTERM)
        terminal.wait(for: "Moving…")
        XCTAssertTrue(runs.fallBack(run.id))
        terminal.wait(for: "back")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 6)
    }

    /// The mover died after its new session was up. That session's own end, hours later, is an
    /// end, and not the moment to start the old one.
    func testAHoldLeftBehindDoesNotBringTheOldSessionBackLater() throws {
        let terminal = try supervise("echo first; exec sleep 100")
        terminal.wait(for: "first")
        let run = try onlyRun()
        try hold(run.id, fallback: "echo wrong")
        kill(try XCTUnwrap(run.child).pid, SIGTERM)
        try runs.setNext(shell("echo second; read a; exit 9"), for: run.id)
        terminal.wait(for: "second")
        try runs.setHold(.init(mover: ProcessIdentity(pid: 99_999, startedAt: 1), at: Date(timeIntervalSinceNow: -5),
                               message: "Moving…", fallback: shell("echo wrong")), for: run.id)
        terminal.send("\n")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 9)
        XCTAssertFalse(terminal.output.contains("wrong"))
    }

    /// What a mover types into a shell: the supervisor comes up holding, with nothing run yet.
    func testARunTypedBeforeItsCommandWaitsForIt() throws {
        try hold("abc123", fallback: "echo wrong")
        let terminal = try PtySession(browTool().path, ["run", "abc123"], environment: environment)
        terminal.wait(for: "Moving…")
        eventually { runs.run("abc123")?.supervisor.isRunning == true }
        try runs.setNext(shell("echo started; exit 2"), for: "abc123")
        runs.clearHold("abc123")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 2)
        XCTAssertTrue(terminal.output.contains("started"))
    }

    func testARunNobodyKnowsSaysSo() throws {
        let terminal = try PtySession(browTool().path, ["run", "abc123"], environment: environment)
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 1)
    }

    // MARK: - The tool under it

    /// Brow is updated while sessions run: the copy they run under is not the one in the app.
    func testASessionOutlivesTheToolItWasStartedWith() throws {
        let shipped = folder.appendingPathComponent("app/brow")
        try FileManager.default.createDirectory(at: shipped.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: browTool(), to: shipped)
        let copy = try SupervisorTool.install(shipped, in: folders)
        XCTAssertEqual(try SupervisorTool.install(shipped, in: folders), copy, "the same tool, the same copy")
        XCTAssertEqual(SupervisorTool.folders(ofCopyAt: copy.path)?.runs.path, folders.runs.path)

        let command = SupervisorTool.supervised("FRUIT='a b' /bin/sh -c 'echo first:$FRUIT; exec sleep 100'", tool: copy)
        // Started where the environment says nothing of the test's folder.
        let terminal = try PtySession("/bin/sh", ["-c", "exec \(command)"], environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm"])
        terminal.wait(for: "first:a b")
        let run = try onlyRun()

        // The update: another tool in the app, and the copies nothing uses cleared out.
        try Data("#!/bin/sh\necho new version\n".utf8).write(to: shipped)
        let old = folders.bin.appendingPathComponent("brow-000000000000")
        try Data("x".utf8).write(to: old)
        let later = Date(timeIntervalSinceNow: 40 * 24 * 3600)
        let next = try SupervisorTool.install(shipped, in: folders, now: later)
        XCTAssertNotEqual(next, copy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "a session still runs under it")

        try hold(run.id, fallback: "echo wrong")
        kill(try XCTUnwrap(run.child).pid, SIGTERM)
        try runs.setNext(shell("echo second"), for: run.id)
        runs.clearHold(run.id)
        terminal.wait(for: "second")
        XCTAssertEqual(terminal.waitForEnd(), 0)
    }

    func testFilesAreTheUsersOwn() throws {
        try hold("abc123", fallback: "echo")
        try runs.setNext(shell("echo"), for: "abc123")
        for file in [runs.holdFile("abc123"), runs.nextFile("abc123")] {
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
        }
        let mode = try FileManager.default.attributesOfItem(atPath: folders.runs.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
    }
}
