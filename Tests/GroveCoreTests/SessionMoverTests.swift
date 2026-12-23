// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import XCTest
@testable import GroveCore

/// A move from beginning to end, on a real terminal under the real `brow run`, with a stand-in
/// for `claude` that keeps its files the way Claude Code does.
final class SessionMoverTests: XCTestCase {
    private var root: URL!
    private var folders: SessionFolders!
    private var work: String { root.appendingPathComponent("harbor").path }
    private var first: AccountConfig { AccountConfig(name: "Pear", configDir: root.appendingPathComponent("pear").path) }
    private var second: AccountConfig { AccountConfig(name: "Plum", configDir: root.appendingPathComponent("plum").path) }
    private var claude: URL { root.appendingPathComponent("claude") }
    private let session = "aaaaaaaa-0000-4000-8000-000000000001"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: AccountReadiness.realPath(try Fixture.tempDir("mover").path))
        folders = SessionFolders(root: root.appendingPathComponent("state"))
        let fm = FileManager.default
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        for account in [first, second] {
            try fm.createDirectory(atPath: account.configDir + "/sessions", withIntermediateDirectories: true)
            try fm.createDirectory(atPath: project(account), withIntermediateDirectories: true)
            try write(["hasCompletedOnboarding": true, "projects": [work: ["hasTrustDialogAccepted": true]]],
                      to: account.configDir + "/.claude.json")
        }
        try Data(Self.standIn.utf8).write(to: claude)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        try Data(([#"{"type":"user","message":{"role":"user","content":"Paint the boat"},"timestamp":"2026-10-15T00:00:00.000Z"}"#,
                   #"{"type":"assistant","effort":"high","timestamp":"2026-10-15T00:00:01.000Z","message":{"role":"assistant","#
                    + #""model":"claude-haiku-5-5","content":[{"type":"text","text":"Aye."}]}}"#,
                   #"{"type":"custom-title","customTitle":"Harbor lights","sessionId":"\#(session)"}"#]
            .joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: transcript(session, first)))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    /// `claude`, as far as a move sees it: the login's status, a copy that says where it came
    /// from, and a session that writes its record before it has looked for its conversation.
    private static let standIn = ##"""
    #!/usr/bin/perl
    use strict; use Time::HiRes qw(sleep time); $| = 1;
    my $dir = $ENV{CLAUDE_CONFIG_DIR}; my %is = map { $_ => 1 } @ARGV;
    sub after { my ($flag) = @_; for my $i (0..$#ARGV) { return $ARGV[$i + 1] if $ARGV[$i] eq $flag } }
    sub slurp { open(my $f, "<", shift) or return; local $/; <$f> }
    sub spill { my ($path, $text) = @_; open(my $f, ">", "$path.tmp"); print $f $text; close $f; rename "$path.tmp", $path }
    sub note { open(my $f, ">>", "$dir/../log"); print $f join(" ", @_), "\n"; close $f }
    if ($is{auth}) { print -e "$dir/signed-out" ? "{\"loggedIn\": false}" : "{\"loggedIn\": true}"; exit }
    my $cwd = $ENV{PWD}; { require Cwd; $cwd = Cwd::getcwd() } (my $name = $cwd) =~ s/[^A-Za-z0-9]/-/g;
    if ($is{"-p"}) {
        my $text = slurp(after("--resume")) // do { print STDERR "No conversation found\n"; exit 1 };
        exit 0 if $is{"--no-session-persistence"};
        if (-e "$dir/no-copy") { print STDERR "Warning: something else\nDisk is full\n"; exit 1 }
        my $id = after("--session-id"); (my $old = after("--resume")) =~ s/.*\/|\.jsonl$//g;
        spill("$dir/projects/$name/$id.jsonl", "{\"type\":\"derived-from\",\"v\":1,\"sessionId\":\"$id\",\"sessions\":[{\"id\":\"$old\",\"via\":\"fork\"}]}\n$text");
        note("copy", $id); exit 0;
    }
    my $id = after("--resume"); my $record = "$dir/sessions/$$.json"; my $at = int(time * 1000);
    sub record { spill($record, "{\"pid\":$$,\"sessionId\":\"$id\",\"cwd\":\"$cwd\",\"kind\":\"interactive\",\"startedAt\":$at" . ($_[0] ? ",\"status\":\"$_[0]\"" : "") . "}") }
    $SIG{TERM} = sub { unlink $record; sleep 0.05; note("end", $id); exit 143 };
    note("start", $id);
    record(); sleep 0.15;
    if (-e "$dir/broken" or !-e "$dir/projects/$name/$id.jsonl") { unlink $record; print "No conversation found\n"; note("end", $id); exit 1 }
    my ($account) = $dir =~ /([^\/]+)$/;
    print "open $account ", join("|", @ARGV), "\n"; record(slurp("$dir/status") // "idle");
    while (my $line = <STDIN>) { chomp $line; last if $line eq "/exit"; print "heard $line\n" }
    unlink $record; note("end", $id); exit 5;
    """##

    private func write(_ object: [String: Any], to path: String) throws {
        try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]).write(to: URL(fileURLWithPath: path))
    }

    private func project(_ account: AccountConfig) -> String { "\(account.configDir)/projects/\(ClaudeService.mangle(work))" }
    private func transcript(_ id: String, _ account: AccountConfig) -> String { "\(project(account))/\(id).jsonl" }
    private func mark(_ name: String, _ account: AccountConfig, _ text: String = "") throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: "\(account.configDir)/\(name)"))
    }
    private var log: [String] {
        ((try? String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Types into the test's own terminal, as cmux and the others do into theirs.
    private struct Typing: TerminalTyping {
        let terminal: PtySession
        func canReach(_ place: TerminalPlace) async -> Bool { place.tty == terminal.tty }
        func type(_ line: String, in place: TerminalPlace) async throws { terminal.send("\u{15}\(line)\r") }
        func openTab(running line: String, title: String, cwd: String, app: TerminalPlace.App?) async throws {
            throw GroveError.io("no tabs here")
        }
    }

    private func mover(_ terminal: PtySession, shell: Bool = false) throws -> SessionMover {
        let shellIdentity = shell ? try XCTUnwrap(ProcessIdentity(pid: terminal.pid)) : nil
        let tty = terminal.tty
        var setup = SessionMover.Setup(folders: folders, claude: claude.path, tool: try browTool(), home: root.path,
                                       terminals: Typing(terminal: terminal))
        setup.place = { _, _ in
            guard let shellIdentity else { throw TerminalPlace.Obstacle.unknownTerminal(name: "Lantern") }
            return TerminalPlace(tty: tty, app: .cmux, shell: shellIdentity)
        }
        var mover = SessionMover(setup)
        mover.patience = SessionMover.Patience(end: 5, hangup: 1, prompt: 5, seat: 5, start: 8)
        return mover
    }

    private var environment: [String: String] {
        ["PATH": "/usr/bin:/bin", "TERM": "xterm", "BROW_STATE_DIR": folders.root.path, "CLAUDE_CONFIG_DIR": first.configDir]
    }

    private func start(_ flags: [String] = []) throws -> PtySession {
        let terminal = try PtySession(browTool().path, ["run", "--", claude.path, "--resume", session] + flags,
                                      environment: environment, cwd: work)
        terminal.wait(for: "open pear")
        return terminal
    }

    /// The session in a shell, with nothing of Brow's around it.
    private func startInShell() throws -> PtySession {
        let terminal = try PtySession("/bin/zsh", ["-f", "-i"], environment: environment, cwd: work)
        terminal.wait(for: "% ")
        terminal.send("\(claude.path) --resume \(session)\r")
        terminal.wait(for: "open pear")
        return terminal
    }

    private func running(_ account: AccountConfig) -> [RegisteredSession] { SessionRegistry.sessions(configDir: account.configDir) }
    private func current(file: StaticString = #filePath, line: UInt = #line) throws -> RegisteredSession {
        eventually(file: file, line: line) { running(first).first?.status != nil }
        return try XCTUnwrap(running(first).first, file: file, line: line)
    }

    private func move(_ mover: SessionMover, continuing: SessionMover.Continuing = .ifWorking) async throws -> MoveJournal {
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        return try await mover.move(plan, continuing: continuing)
    }

    private func problem(_ body: () async throws -> Void) async -> MoveProblem? {
        do { try await body(); return nil } catch { return error as? MoveProblem }
    }

    private func journalFile(_ journal: MoveJournal) -> URL { folders.moves.appendingPathComponent(journal.id + ".json") }

    // MARK: - A move

    func testASessionGoesOnInItsPlaceUnderTheOtherAccount() async throws {
        let terminal = try start(["--append-system-prompt", "Speak like a sailor."])
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .moved)
        terminal.wait(for: "open plum --resume|\(journal.newSession)|--effort|high|--append-system-prompt|Speak like a sailor.")
        XCTAssertEqual(running(second).map(\.sessionId), [journal.newSession])
        XCTAssertEqual(running(first), [])
        // Never two of one conversation: the old one had ended before the copy was even made.
        XCTAssertEqual(log, ["start \(session)", "end \(session)", "copy \(journal.newSession)", "start \(journal.newSession)"])
        XCTAssertEqual(SessionLineage.read(transcript: transcript(journal.newSession, second))?.root, session)
        XCTAssertLessThan(try XCTUnwrap(journal.gap), 5)

        // The keyboard is the new session's, and its end the end of it all.
        terminal.send("ahoy\n")
        terminal.wait(for: "heard ahoy")
        terminal.send("/exit\n")
        XCTAssertEqual(try XCTUnwrap(terminal.waitForEnd()) >> 8, 5)
    }

    func testTheJournalIsTheUsersOwnAndHoldsNoWordsOfTheConversation() async throws {
        let terminal = try start(["--append-system-prompt", "Speak like a sailor."])
        let seen = Seen()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let folder = folders.moves
        let journal = try await mover.move(plan) { step in
            // Each step is on disk before it is taken.
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { $0.hasSuffix(".json") } ?? []
            for name in names {
                let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path) ?? Data()
                seen.add(step, String(decoding: data, as: UTF8.self))
            }
        }
        XCTAssertEqual(seen.steps, [.planned, .ending, .ended, .copied, .starting, .moved])
        for (step, text) in seen.all {
            XCTAssertTrue(text.contains(#""step":"\#(step.rawValue)""#), step.rawValue)
            for word in ["Paint the boat", "Aye.", "Harbor lights"] { XCTAssertFalse(text.contains(word), "\(step): \(word)") }
        }
        XCTAssertFalse(try String(contentsOf: journalFile(journal), encoding: .utf8).contains("sailor"), "nor its flags, once it is over")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: journalFile(journal).path)[.posixPermissions] as? Int, 0o600)
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var all: [(MoveJournal.Step, String)] = []
        var steps: [MoveJournal.Step] { lock.withLock { all.map(\.0) } }
        func add(_ step: MoveJournal.Step, _ text: String) { lock.withLock { all.append((step, text)) } }
    }

    func testOnlyASessionThatWasWorkingIsToldToGoOn() async throws {
        let terminal = try start()
        let idle = try await move(mover(terminal))
        XCTAssertFalse(idle.wasWorking)
        XCTAssertFalse(terminal.output.contains("moved to another account"))
        terminal.send("/exit\n")
        _ = terminal.waitForEnd()

        try mark("status", first, "busy")
        let busy = try start()
        let journal = try await move(mover(busy))
        XCTAssertTrue(journal.wasWorking)
        // Behind the session's id, where no flag can take it for a value.
        busy.wait(for: "open plum --resume|\(journal.newSession)|The session was moved to another account by Brow.")
    }

    func testAgentsAndWorkflowsGoAlong() async throws {
        let side = "\(project(first))/\(session)"
        for name in ["subagents", "workflows", "tool-results"] {
            try FileManager.default.createDirectory(atPath: "\(side)/\(name)", withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: "\(side)/\(name)/one"))
        }
        let terminal = try start()
        let journal = try await move(mover(terminal))
        let there = try FileManager.default.contentsOfDirectory(atPath: "\(project(second))/\(journal.newSession)").sorted()
        XCTAssertEqual(there, ["subagents", "workflows"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(side)/subagents/one"), "copied, not taken")
    }

    /// A session Brow did not start: ended, and started again by a line typed into its shell.
    func testASessionInAShellIsStartedAgainThere() async throws {
        let terminal = try startInShell()
        let journal = try await move(mover(terminal, shell: true))
        XCTAssertEqual(journal.step, .moved)
        terminal.wait(for: "open plum")
        terminal.send("/exit\n")
        eventually { log.last == "end \(journal.newSession)" }
        terminal.send("echo code:$?\r")
        terminal.wait(for: "code:5")
    }

    // MARK: - Back again

    /// The copy's record stands there for a moment before Claude Code finds that there is
    /// nothing to open. Believed, it would have been called a move, with no session running.
    func testWhenTheCopyDoesNotOpenTheSessionComesBack() async throws {
        try mark("broken", second)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(journal.problem, "Claude Code ended at once (1).")
        XCTAssertEqual(running(first).map(\.sessionId), [session])
        XCTAssertEqual(running(second), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript(journal.newSession, second)), "no second one in the lists")
        terminal.send("ahoy\n")
        terminal.wait(for: "heard ahoy")
    }

    func testWhenThereIsNoCopyTheSessionComesBack() async throws {
        try mark("no-copy", second)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(journal.problem, "Claude Code did not copy the conversation: Disk is full")
        XCTAssertEqual(running(first).map(\.sessionId), [session])
    }

    func testASessionThatOpensNowhereIsLostAndSaysHowToOpenIt() async throws {
        try mark("broken", second)
        let terminal = try start()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        try mark("broken", first)
        let problem = await problem { _ = try await mover.move(plan) }
        guard case .lost(_, let resume)? = problem else { return XCTFail("\(String(describing: problem))") }
        XCTAssertEqual(resume, "cd '\(work)' && CLAUDE_CONFIG_DIR='\(first.configDir)' claude --resume \(session)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcript(session, first)))
    }

    // MARK: - Refused while the session still runs

    func testWhatWouldFailIsSaidBeforeAnythingIsTouched() async throws {
        let terminal = try start()
        let (mover, session) = (try mover(terminal), try current())
        let accounts = [first, second]
        func refusal(to target: AccountConfig) async -> MoveProblem? {
            await problem { _ = try await mover.plan(session, to: target, accounts: accounts) }
        }
        let same = await refusal(to: first)
        XCTAssertEqual(same, .alreadyThere("Pear"))

        try mark("signed-out", second)
        let out = await refusal(to: second)
        XCTAssertEqual(out, .signedOut("Plum"))
        try FileManager.default.removeItem(atPath: second.configDir + "/signed-out")

        try write(["hasCompletedOnboarding": true], to: second.configDir + "/.claude.json")
        let untrusted = await refusal(to: second)
        XCTAssertEqual(untrusted, .notReady("Plum", .untrusted(folder: work)))
        XCTAssertEqual(untrusted?.description, "Open \(work) once as Plum: Claude Code has to be told there that you trust the folder.")
        XCTAssertEqual(try String(contentsOfFile: second.configDir + "/.claude.json", encoding: .utf8), #"{"hasCompletedOnboarding":true}"#,
                       "said, never answered for the user")
        XCTAssertEqual(running(first).map(\.pid), [session.pid])
        XCTAssertEqual(log, ["start \(self.session)"])
    }

    func testASessionBrowCannotStartAgainInPlaceIsLeftAlone() async throws {
        let terminal = try startInShell()
        let mover = try mover(terminal)
        let session = try current()
        let problem = await problem { _ = try await mover.plan(session, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .cannotStay(.unknownTerminal(name: "Lantern")))
        XCTAssertEqual(problem?.description,
                       "This session cannot be started again in place. Brow cannot type into Lantern. It can open in a new tab.")
        let plan = try await mover.plan(session, to: second, accounts: [first, second], newTab: true)
        XCTAssertFalse(plan.staysInPlace)
    }

    func testASuspendedSessionIsLeftAlone() async throws {
        let terminal = try startInShell()
        let session = try current()
        terminal.send("\u{1A}")
        terminal.wait(for: "suspended")
        let mover = try mover(terminal, shell: true)
        let problem = await problem { _ = try await mover.plan(session, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .suspended)
    }

    func testOneMoveOfAConversationAtATime() async throws {
        let terminal = try start()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let lock = try XCTUnwrap(MoveJournals(folders: folders).lock(session))
        let problem = await problem { _ = try await mover.move(plan) }
        XCTAssertEqual(problem, .alreadyMoving)
        withExtendedLifetime(lock) {}
        XCTAssertEqual(running(first).map(\.sessionId), [session])
    }

    // MARK: - Brow gone in the middle

    private let nobody = ProcessIdentity(pid: 99_999, startedAt: 1)

    /// The journal a mover left behind that got as far as `step`.
    private func leave(_ step: MoveJournal.Step, old: ProcessIdentity, run: String, place: TerminalPlace? = nil, copy: String,
                       at: Date = Date()) throws -> MoveJournal {
        func command(_ id: String, _ account: AccountConfig) -> SupervisedCommand {
            SupervisedCommand(executable: claude.path, arguments: ["--resume", id], set: ["CLAUDE_CONFIG_DIR": account.configDir], cwd: work)
        }
        let journal = MoveJournal(id: UUID().uuidString.lowercased(), step: step, at: at.timeIntervalSince1970, times: [:], mover: nobody,
                                  root: session, oldSession: session, newSession: copy, old: old, from: first.configDir,
                                  to: second.configDir, cwd: work, transcript: transcript(session, first), place: place, run: run,
                                  wasWorking: false, original: command(session, first), copy: command(copy, second))
        try MoveJournals(folders: folders).write(journal)
        return journal
    }

    private let copyID = "bbbbbbbb-0000-4000-8000-000000000002"

    func testAMoveThatHadNotEndedTheSessionIsOver() async throws {
        let terminal = try start()
        let session = try current()
        _ = try leave(.planned, old: XCTUnwrap(ProcessIdentity(pid: session.pid)), run: "ab12", copy: copyID)
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.kept])
        XCTAssertEqual(running(first).map(\.pid), [session.pid])
        let again = await (try mover(terminal)).recover()
        XCTAssertEqual(again.map(\.step), [], "once")
    }

    func testTheSupervisorBringsTheSessionBackAndTheJournalSaysSo() async throws {
        let terminal = try start()
        let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
        let runs = SupervisorRuns(folders: folders)
        let run = try XCTUnwrap(runs.supervising(old.pid))
        let journal = try leave(.ended, old: old, run: run.id, copy: copyID)
        try FileManager.default.copyItem(atPath: transcript(session, first), toPath: transcript(copyID, second))
        try runs.setHold(.init(mover: nobody, message: "Moving…", fallback: XCTUnwrap(journal.original)), for: run.id)
        kill(old.pid, SIGTERM)
        eventually { !old.isRunning }
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.returned])
        XCTAssertNil(settled.first?.gap, "the time Brow was gone is not the session's")
        XCTAssertEqual(running(first).map(\.sessionId), [session])
        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript(copyID, second)))
    }

    func testAMoveThatWasThroughIsSettledAsOne() async throws {
        let terminal = try start()
        let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
        let runs = SupervisorRuns(folders: folders)
        let run = try XCTUnwrap(runs.supervising(old.pid))
        let journal = try leave(.starting, old: old, run: run.id, copy: copyID)
        try FileManager.default.copyItem(atPath: transcript(session, first), toPath: transcript(copyID, second))
        try runs.setHold(.init(mover: nobody, message: "Moving…", fallback: XCTUnwrap(journal.original)), for: run.id)
        try runs.setNext(XCTUnwrap(journal.copy), for: run.id)
        kill(old.pid, SIGTERM)
        terminal.wait(for: "open plum")
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.moved])
        XCTAssertNil(runs.hold(run.id), "a hold left behind would catch the session's own end")
        XCTAssertEqual(running(second).map(\.sessionId), [copyID])
    }

    /// Without a supervisor nothing brings it back but Brow itself, in the shell it has left.
    func testInAShellTheMoveGoesOnWhereItWasLeft() async throws {
        for (step, account) in [(MoveJournal.Step.copied, "plum"), (.ended, "pear")] {
            let terminal = try startInShell()
            let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
            let place = TerminalPlace(tty: terminal.tty, app: .cmux, shell: try XCTUnwrap(ProcessIdentity(pid: terminal.pid)))
            _ = try leave(step, old: old, run: "ab12", place: place, copy: copyID)
            if step == .copied {
                try FileManager.default.copyItem(atPath: transcript(session, first), toPath: transcript(copyID, second))
            }
            kill(old.pid, SIGTERM)
            eventually { !old.isRunning && place.isAtPrompt }
            terminal.forget()
            let settled = await (try mover(terminal, shell: true)).recover()
            XCTAssertEqual(settled.map(\.step), [step == .copied ? .moved : .returned])
            terminal.wait(for: "open \(account)")
            terminal.send("/exit\n")
            eventually { running(first).isEmpty && running(second).isEmpty }
        }
    }

    func testAMoveFromLongAgoIsNotTakenUpAgain() async throws {
        let terminal = try startInShell()
        let old = try XCTUnwrap(ProcessIdentity(pid: current().pid))
        let place = TerminalPlace(tty: terminal.tty, app: .cmux, shell: try XCTUnwrap(ProcessIdentity(pid: terminal.pid)))
        let journal = try leave(.ended, old: old, run: "ab12", place: place, copy: copyID, at: Date(timeIntervalSinceNow: -3600))
        kill(old.pid, SIGTERM)
        eventually { !old.isRunning && place.isAtPrompt }
        terminal.forget()
        let mover = try mover(terminal, shell: true)
        let settled = await mover.recover()
        XCTAssertEqual(settled.map(\.step), [.lost])
        XCTAssertFalse(terminal.output.contains("run ab12"), "nothing is typed into a shell the user has gone on with")
        XCTAssertTrue(mover.resume(journal).hasSuffix("claude --resume \(session)"))
    }

    // MARK: - What goes along

    func testSwitchesOfTheSessionGoAlongAndSecretsDoNot() {
        for name in ["CLAUDE_CODE_MAX_OUTPUT_TOKENS", "CLAUDE_CODE_DISABLE_TERMINAL_TITLE"] { XCTAssertTrue(SessionMover.goesAlong(name), name) }
        for name in ["CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_CLIENT_KEY_PASSPHRASE", "CLAUDE_CODE_SESSION_ID", "ANTHROPIC_API_KEY", "HOME"] {
            XCTAssertFalse(SessionMover.goesAlong(name), name)
        }
    }

    /// cmux follows a session by its process, which only the session itself knows.
    func testTheHooksOfCmuxFollowTheNewSession() {
        let command = SessionMover.withCmuxHooks(SupervisedCommand(
            executable: "/opt/claude", arguments: ["--resume", "B", "--settings", "{\"hooks\":{}}", "--verbose"], cwd: "/x"))
        XCTAssertEqual(command.executable, "/bin/sh")
        XCTAssertEqual(Array(command.arguments.dropFirst(2)), ["/opt/claude", "--resume", "B", "--settings", "{\"hooks\":{}}", "--verbose"])
        XCTAssertTrue(command.arguments[1].hasPrefix("export CMUX_CLAUDE_PID=$$; exec "))
        let words = Data(base64Encoded: command.set["CMUX_AGENT_LAUNCH_ARGV_B64"] ?? "").map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(words, "/opt/claude\0--resume\0B\0--verbose\0")
        XCTAssertEqual(SessionMover.prompted(command, "Go on.").arguments.dropFirst(2).prefix(4), ["/opt/claude", "--resume", "B", "Go on."])
    }
}
