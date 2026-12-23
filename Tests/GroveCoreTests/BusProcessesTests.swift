// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import SQLite3
import XCTest
@testable import GroveCore

/// `brow bus with` as it is used: real processes on one store.
final class BusProcessesTests: XCTestCase {
    private var fixture: HarnessFixture!

    override func setUpWithError() throws { fixture = try HarnessFixture() }
    override func tearDown() { fixture = nil }

    private func with(_ thing: String = "staging", for purpose: String = "e2e", _ command: String...) -> [String] {
        ["bus", "with", thing, "--minutes", "5", "--for", purpose, "--about", "one deploy at a time", "--"] + command
    }

    private func board() throws -> BusBoard { try Bus.open(folder: fixture.folder).look().board }

    /// Waits for what other processes are about to do.
    private func eventually(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () throws -> Bool) throws {
        for _ in 0..<600 {
            if try condition() { return }
            usleep(25_000)
        }
        XCTFail("not in 15 seconds: \(what)", file: file, line: line)
    }

    private func file(_ name: String) -> URL { fixture.root.appendingPathComponent(name) }
    private func text(_ name: String) -> String { (try? String(contentsOf: file(name), encoding: .utf8)) ?? "" }

    /// Twenty at once want the same thing, four times each. A folder only one can make at a time
    /// is the witness, and it knows nothing of the store.
    func testTwentyProcessesOneHolder() throws {
        let witness = """
            if mkdir "\(file("in-use").path)" 2>/dev/null; then echo ok >> "\(file("log").path)"; else echo double >> "\(file("log").path)"; fi
            sleep 0.01
            rmdir "\(file("in-use").path)"
            """
        let failed = NSLock(), queue = OperationQueue()
        var failures: [Int32] = []
        queue.maxConcurrentOperationCount = 20
        let (fixture, arguments) = (self.fixture!, with("staging", "/bin/sh", "-c", witness))
        for _ in 0..<20 {
            queue.addOperation {
                for _ in 0..<4 {
                    let status = (try? fixture.run(arguments).status) ?? -1
                    if status != 0 { failed.withLock { failures.append(status) } }
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        XCTAssertEqual(failures, [])
        XCTAssertEqual(text("log"), String(repeating: "ok\n", count: 80))
        let board = try board()
        XCTAssertEqual(board.holds, [:])
        XCTAssertEqual(board.line, [])
        XCTAssertEqual(try Bus.open(folder: fixture.folder).past(of: "staging", most: 200).count, 80)
    }

    func testInputOutputAndTheExitCodePassThrough() throws {
        let result = try fixture.run(with("staging", "/bin/sh", "-c", "cat; echo done; exit 7"), input: "from outside\n")
        XCTAssertEqual(result.status, 7)
        XCTAssertEqual(result.output, "from outside\ndone\n", "and nothing of brow's own")
        XCTAssertEqual(try fixture.run(with("staging", "no-such-command")).status, 127)
        XCTAssertEqual(try board().holds, [:])
    }

    func testASignalReachesTheCommandAndEndsBothTheSameWay() throws {
        let (process, output) = try fixture.launch(with("staging", "/bin/sh", "-c", "trap 'echo asked to end; exit 9' TERM; echo up; for i in $(seq 100); do sleep 0.05; done; echo not asked"))
        try eventually("the command runs") { try board().holds["staging"]?.run?.command != nil }
        XCTAssertEqual(output.fileHandleForReading.availableData, Data("up\n".utf8))
        kill(process.processIdentifier, SIGTERM)
        XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "asked to end\n")
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 9)

        let (other, _) = try fixture.launch(with("staging", "/bin/sh", "-c", "kill -KILL $$"))
        other.waitUntilExit()
        XCTAssertEqual(other.terminationReason, .uncaughtSignal)
        XCTAssertEqual(other.terminationStatus, SIGKILL)
        XCTAssertEqual(try board().holds, [:])
    }

    /// Ctrl-C goes to the whole group in front by itself. The command here is in a group of its
    /// own and hears only what `brow` would pass on: it must not be interrupted twice.
    func testCtrlCIsNotPassedOnASecondTime() throws {
        let script = """
            $| = 1; my $n = 0; setpgrp(0, 0); $SIG{INT} = sub { $n++ }; $SIG{TERM} = sub { print "TERM after $n INT\\n"; exit 0 };
            print "up\\n"; sleep 1 for 1..5; print "no TERM\\n";
            """
        let terminal = try Terminal(with("staging", "/usr/bin/perl", "-e", script), fixture)
        terminal.wait(for: "up")
        terminal.type("\u{3}")
        usleep(200_000)
        kill(terminal.pid, SIGTERM)
        terminal.wait(for: "TERM after 0 INT")
        XCTAssertEqual(terminal.end(), 0)
    }

    /// Ctrl-Z: the shell watches `brow`, so it has to stop when the command does, and wake it again.
    func testAStoppedCommandStopsBrowAndGoesOnWithIt() throws {
        let (process, output) = try fixture.launch(with("staging", "/bin/sh", "-c", "echo stops; kill -STOP $$; echo goes on"))
        try eventually("both stand") { ProcessTable.kin(of: process.processIdentifier)?.isStopped == true }
        XCTAssertEqual(try board().holds["staging"]?.state, .held)
        kill(process.processIdentifier, SIGCONT)
        XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "stops\ngoes on\n")
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testKillingBrowAloneFreesNothing() throws {
        let (process, _) = try fixture.launch(with("staging", for: "the long one", "/bin/sh", "-c", "sleep 1; echo first >> '\(file("log").path)'"))
        try eventually("the command runs") { try board().holds["staging"]?.run?.command != nil }
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        XCTAssertEqual(try board().holds["staging"]?.purpose, "the long one")
        // The next one waits for the command, and sees its end by itself.
        XCTAssertEqual(try fixture.run(with("staging", "/bin/sh", "-c", "echo second >> '\(file("log").path)'")).status, 0)
        XCTAssertEqual(text("log"), "first\nsecond\n")
    }

    /// Killed in line: its place is gone, and those behind do not wait for it.
    func testAKilledOneLosesItsPlace() throws {
        let (first, _) = try fixture.launch(with("staging", "/bin/sh", "-c", "while [ ! -e '\(file("go").path)' ]; do sleep 0.02; done"))
        try eventually("the first has it") { try board().holds["staging"]?.run?.command != nil }
        let (second, _) = try fixture.launch(with("staging", for: "killed", "/bin/sh", "-c", "echo killed >> '\(file("log").path)'"))
        try eventually("the second waits") { try board().line.count == 1 }
        let (third, _) = try fixture.launch(with("staging", for: "third", "/bin/sh", "-c", "echo third >> '\(file("log").path)'"))
        try eventually("the third waits") { try board().line.count == 2 }
        kill(second.processIdentifier, SIGKILL)
        second.waitUntilExit()
        try eventually("the place is gone") { try board().line.map(\.purpose) == ["third"] }
        try Data().write(to: file("go"))
        for process in [first, third] {
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }
        XCTAssertEqual(text("log"), "third\n")
    }

    /// Fifty kills at any moment: nothing stays held, and the file is whole.
    func testKilledAtAnyMomentNothingStaysHeld() throws {
        for round in 0..<50 {
            let (process, _) = try fixture.launch(with("staging", "/usr/bin/true"))
            usleep(UInt32(round * 1500))
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        try eventually("everything is free") { try board().holds.isEmpty && board().line.isEmpty }
        let bus = try Bus.open(folder: fixture.folder)
        XCTAssertEqual(try bus.store.db.rows("PRAGMA integrity_check").first?.text("integrity_check"), "ok")
        XCTAssertEqual(try fixture.run(with("staging", "/usr/bin/true")).status, 0)
    }

    /// Killed between the start of the command and the word that it may run: no half-started
    /// process stays behind, which nobody would ever see or end.
    ///
    /// In a session of its own, like everything Claude Code runs: elsewhere macOS itself ends a
    /// suspended process whose parent dies.
    func testACommandNobodyLetsGoEnds() throws {
        XCTAssertEqual(try fixture.run(with("staging", "/usr/bin/true")).status, 0)
        var store: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fixture.folder.database.path, &store), SQLITE_OK)
        defer { sqlite3_close(store) }
        /// The store is ours, and `brow` has its turn but has not written down its command.
        func isBetween() -> Bool {
            guard sqlite3_exec(store, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
            var row: OpaquePointer?
            sqlite3_prepare_v2(store, "SELECT 1 FROM hold WHERE state='held' AND command_pid IS NULL", -1, &row, nil)
            defer { sqlite3_finalize(row) }
            return sqlite3_step(row) == SQLITE_ROW
        }
        var ended = 0
        for _ in 0..<40 where ended < 3 {
            let brow = try launchAlone(with("staging", "/bin/sleep", "600"))
            var isCaught = isBetween(), command: ProcessIdentity?
            // Too late now and then: by then the command runs, and is ended below.
            let end = Date().addingTimeInterval(4)
            while !isCaught, Date() < end {
                sqlite3_exec(store, "ROLLBACK", nil, nil, nil)
                isCaught = isBetween()
            }
            for _ in 0..<200 where command == nil {
                command = ProcessTable.userProcesses().first { $0.ppid == brow }.flatMap { ProcessIdentity(pid: $0.pid) }
                usleep(5000)
            }
            kill(brow, SIGKILL)
            sqlite3_exec(store, "ROLLBACK", nil, nil, nil)
            waitpid(brow, nil, 0)
            guard let command else { continue }
            defer { if command.isRunning { kill(command.pid, SIGKILL) } }
            guard isCaught else { continue }
            try eventually("it has ended") { !command.isRunning }
            try eventually("free again") { try board().holds.isEmpty }
            ended += 1
        }
        XCTAssertEqual(ended, 3, "caught in between")
    }

    private func launchAlone(_ arguments: [String]) throws -> pid_t {
        var attributes: posix_spawnattr_t?, files: posix_spawn_file_actions_t?, pid: pid_t = 0
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&files) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        for end in 0..<3 { posix_spawn_file_actions_addopen(&files, Int32(end), "/dev/null", O_RDWR, 0) }
        let environment = ["BROW_STATE_DIR": fixture.folder.root.path, "HOME": fixture.root.path, "CFFIXED_USER_HOME": fixture.root.path, "PATH": "/usr/bin:/bin"]
        let argv = ([try HarnessFixture.tool().path] + arguments).map { strdup($0) } + [nil], envp = environment.map { strdup("\($0)=\($1)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&pid, argv[0]!, &files, &attributes, argv, envp), 0)
        return pid
    }

    func testAWaitingCommandGivesUpAfterAnHour() throws {
        let mac = try BusFixture()
        let bus = try mac.bus()
        let media = mac.session("media-1", folder: "media-upload"), sync = mac.session("sync-1", folder: "offline-sync")
        func staging(_ minutes: Int) -> Wish { Wish("staging", minutes: minutes, for: "e2e", about: "one deploy at a time") }
        guard case .held = try bus.reserve(staging(360), by: media) else { return XCTFail("not held") }
        let me = mac.process()
        let ended = expectation(description: "gave up")
        let command = BusCommand(staging(5), run: ["/usr/bin/true"], by: sync, folder: mac.harness.folder, context: mac.context, say: { _ in })
        Thread.detachNewThread {
            do {
                XCTFail("\(try command.wait(bus, me))")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("60 minutes"), "\(error)")
            }
            ended.fulfill()
        }
        for _ in 0..<6_000 where try bus.look().board.line.isEmpty { usleep(5000) }
        mac.sleep(hours: 5)
        utimes(mac.harness.folder.signal.path, nil)
        usleep(100_000)
        XCTAssertEqual(try bus.look().board.line.count, 1, "asleep it does not count")
        mac.pass(minutes: 60)
        utimes(mac.harness.folder.signal.path, nil)
        wait(for: [ended], timeout: 30)
        XCTAssertEqual(try bus.look().board.line, [])
    }

    func testWithoutTheStoreNothingRuns() throws {
        let mark = with("staging", "/usr/bin/touch", file("ran").path)
        func refused(_ why: String, line: UInt = #line) throws {
            XCTAssertEqual(try fixture.run(mark).status, BusCommand.notRun, why, line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file("ran").path), why, line: line)
        }
        _ = try fixture.store()
        // Somebody keeps it locked.
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fixture.folder.database.path, &other), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(other, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        try refused("locked")
        sqlite3_close(other)
        // A sandbox, or a full disk: it can be read and not written.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.folder.root.path)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.root.path)
        for name in files { chmod(fixture.folder.root.path + "/" + name, 0o400) }
        chflags(fixture.folder.database.path, UInt32(UF_IMMUTABLE))
        try refused("not writable")
        chflags(fixture.folder.database.path, 0)
        chmod(fixture.folder.root.path, 0o700)
        // No database any more.
        for name in files { try FileManager.default.removeItem(atPath: fixture.folder.root.path + "/" + name) }
        try Data(String(repeating: "not a database ", count: 300).utf8).write(to: fixture.folder.database)
        try refused("damaged")
    }

    func testWhatIsUnknownIsNotRun() throws {
        XCTAssertEqual(try fixture.run(["bus", "with", "staging", "--minutes", "5", "--for", "e2e", "--", "/usr/bin/touch", file("ran").path]).status,
                       BusCommand.notRun)
        XCTAssertEqual(try fixture.run(["bus", "with", "staging", "--minutes", "5", "--", "/usr/bin/touch", file("ran").path]).status, 2)
        XCTAssertEqual(try fixture.run(["bus", "with", "staging", "--minutes", "5", "--for", "e2e", "/usr/bin/touch", file("ran").path]).status, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file("ran").path))
        let missing = try fixture.run(with("staging", "no-such-program"))
        XCTAssertEqual(missing.status, 127)
        XCTAssertEqual(try fixture.run(with("staging", fixture.root.path)).status, 126)
        XCTAssertTrue(try board().holds.isEmpty)
    }

    /// Who asks is known by the process: nothing in the command line says it.
    func testTheSessionIsFoundByTheProcessAboveTheCommand() throws {
        let sessions = fixture.root.path + "/.claude/sessions"
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        let brow = try HarnessFixture.tool().path
        // A shell that says of itself what Claude Code would.
        let claude = Process()
        claude.executableURL = URL(fileURLWithPath: "/bin/sh")
        claude.arguments = ["-c", """
            echo '{"pid":'$$',"sessionId":"media-1","cwd":"/work/acme-shop","name":"Media upload","nameSource":"user"}' > "\(sessions)/$$.json"
            /bin/sh -c '"\(brow)" bus with staging --minutes 5 --for e2e --about "one deploy at a time" -- /usr/bin/true; exit $?'
            """]
        claude.environment = ["BROW_STATE_DIR": fixture.folder.root.path, "HOME": fixture.root.path, "CFFIXED_USER_HOME": fixture.root.path,
                              "PATH": "/usr/bin:/bin"]
        try claude.run()
        claude.waitUntilExit()
        XCTAssertEqual(claude.terminationStatus, 0)
        let board = try board()
        XCTAssertEqual(board.last(of: "staging")?.session, "media-1")
        XCTAssertEqual(board.name(of: "media-1"), "media-upload")
    }

    /// A script that takes its turn by itself, started by one that has it.
    func testACommandInsideACommandRuns() throws {
        let brow = try HarnessFixture.tool().path
        let inner = "'\(brow)' bus with staging --minutes 1 --for inner -- /bin/echo inside"
        let result = try fixture.run(with("staging", "/bin/sh", "-c", inner))
        XCTAssertEqual(result.output, "inside\n")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(try Bus.open(folder: fixture.folder).past(of: "staging").count, 1)
    }

    func testTheListForPeopleAndScripts() throws {
        XCTAssertEqual(try fixture.run(["bus"]).output, "Nothing is shared yet.\n")
        let (first, _) = try fixture.launch(with("staging", for: "full e2e", "/bin/sh", "-c", "while [ ! -e '\(file("go").path)' ]; do sleep 0.02; done"))
        try eventually("the first has it") { try board().holds["staging"]?.run?.command != nil }
        let (second, _) = try fixture.launch(with("staging", for: "deploy", "/usr/bin/true"))
        try eventually("the second waits") { try board().line.count == 1 }
        let list = try fixture.run(["bus"]).output
        XCTAssertTrue(list.contains("● staging — a terminal, full e2e, until "), list)
        XCTAssertTrue(list.contains("one deploy at a time\n    1. a terminal, deploy, 5 min"), list)
        let things = try XCTUnwrap(jsonObject(fixture.run(["bus", "--json"]).output)["things"] as? [[String: Any]])
        XCTAssertEqual(things.count, 1)
        XCTAssertEqual(things[0]["state"] as? String, "held")
        XCTAssertEqual(things[0]["running"] as? Bool, true)
        XCTAssertEqual((things[0]["line"] as? [[String: Any]])?.first?["purpose"] as? String, "deploy")
        try Data().write(to: file("go"))
        first.waitUntilExit()
        second.waitUntilExit()
        XCTAssertTrue(try fixture.run(["bus"]).output.hasPrefix("● staging — free\n"))
    }
}

/// `brow` in a terminal of its own, with keys to type.
private final class Terminal {
    let pid: pid_t
    private let keys: Int32
    private var output = ""

    init(_ arguments: [String], _ fixture: HarnessFixture) throws {
        let words = [try HarnessFixture.tool().path] + arguments
        let variables = ["BROW_STATE_DIR=\(fixture.folder.root.path)", "HOME=\(fixture.root.path)",
                         "CFFIXED_USER_HOME=\(fixture.root.path)", "PATH=/usr/bin:/bin"]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = variables.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var keys: Int32 = 0
        let pid = forkpty(&keys, nil, nil, nil)
        if pid == 0 {
            // A shell starts its background jobs with Ctrl-C ignored, and these tests may be one.
            signal(SIGINT, SIG_DFL)
            execve(argv[0], argv, envp)
            _exit(127)
        }
        guard pid > 0 else { throw POSIXError(.EAGAIN) }
        (self.pid, self.keys) = (pid, keys)
    }

    func type(_ text: String) { _ = text.withCString { write(keys, $0, strlen($0)) } }

    func wait(for text: String) {
        let deadline = Date().addingTimeInterval(15)
        while !output.contains(text) {
            var look = pollfd(fd: keys, events: Int16(POLLIN), revents: 0)
            guard Date() < deadline else { break }
            guard poll(&look, 1, 200) > 0 else { continue }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(keys, &buffer, buffer.count)
            guard count > 0 else { break }
            output += String(decoding: buffer.prefix(count), as: UTF8.self)
        }
        XCTAssertTrue(output.contains(text), output)
    }

    func end() -> Int32 {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        close(keys)
        return status
    }
}
