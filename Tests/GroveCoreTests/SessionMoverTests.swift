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
    private var store: HarnessStore!
    private var queues: AccountQueueStore { AccountQueueStore(folders: folders) }
    private var work: String { root.appendingPathComponent("harbor").path }
    private var first: AccountConfig { AccountConfig(name: "Pear", configDir: root.appendingPathComponent("pear").path) }
    private var second: AccountConfig { AccountConfig(name: "Plum", configDir: root.appendingPathComponent("plum").path) }
    private var claude: URL { root.appendingPathComponent("claude") }
    private let session = "aaaaaaaa-0000-4000-8000-000000000001"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: AccountReadiness.realPath(try Fixture.tempDir("mover").path))
        folders = SessionFolders(root: root.appendingPathComponent("state"))
        store = try HarnessStore(folder: HarnessFolder(root: folders.root))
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
    my $cwd = $ENV{PWD}; { require Cwd; $cwd = Cwd::getcwd() } $cwd .= "/.claude/worktrees/" . after("--worktree") if $is{"--worktree"}; (my $name = $cwd) =~ s/[^A-Za-z0-9]/-/g;
    if ($is{"-p"}) {
        my $text = slurp(after("--resume")) // do { print STDERR "No conversation found\n"; exit 1 };
        exit 0 if $is{"--no-session-persistence"};
        if (-e "$dir/no-copy") { print STDERR "Warning: something else\nDisk is full\n"; exit 1 }
        my $id = after("--session-id"); (my $old = after("--resume")) =~ s/.*\/|\.jsonl$//g;
        spill("$dir/projects/$name/$id.jsonl", "{\"type\":\"derived-from\",\"v\":1,\"sessionId\":\"$id\",\"sessions\":[{\"id\":\"$old\",\"via\":\"fork\"}]}\n$text");
        note(after("--resume") =~ /^\Q$dir\E\/projects\/\Q$name\E\// ? "copy" : "copy-from-outside", $id); exit 0;
    }
    my $id = after("--resume"); my $record = "$dir/sessions/$$.json"; my $at = int(time * 1000);
    sub record { spill($record, "{\"pid\":$$,\"sessionId\":\"$id\",\"cwd\":\"$cwd\",\"kind\":\"interactive\",\"startedAt\":$at" . ($_[0] ? ",\"status\":\"$_[0]\"" : "") . "}") }
    $SIG{TERM} = sub { unlink $record; sleep 0.05; note("end", $id); exit 143 };
    note("start", $id); note("list", $ENV{CLAUDE_CODE_TASK_LIST_ID}) if $ENV{CLAUDE_CODE_TASK_LIST_ID};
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
        var setup = SessionMover.Setup(folders: folders, store: store, claude: claude.path, tool: try browTool(), home: root.path,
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
        // Copied as a session of its own account's, or it would lose its scheduled jobs; and the
        // second name it had there for that is gone.
        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript(session, second)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcript(session, first)), "never taken away")
        XCTAssertEqual(try store.conversations().root(of: journal.newSession), session)
        XCTAssertEqual(try store.currentSession(of: session), journal.newSession)
        // The move is over: the old session, opened again by hand, is another conversation.
        try store.sessionStarted(Asker(id: session))
        XCTAssertEqual(try store.currentSession(of: session), session)
        XCTAssertTrue(try store.conversations().isCopy(journal.newSession), "and the copy still the user's")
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

    /// The turn is over, and the session silent: it goes on by itself when its agent is done.
    /// Moved without a word, it would have stayed silent.
    func testASessionThatWaitsForAnAgentIsToldToResumeIt() async throws {
        let terminal = try start()
        let agents = "\(project(first))/\(session)/subagents"
        try FileManager.default.createDirectory(atPath: agents, withIntermediateDirectories: true)
        try write(["description": "Paint the hull"], to: agents + "/agent-a1.meta.json")
        try Data(#"{"type":"user","isSidechain":true,"message":{"role":"user","content":"Paint the hull"}}"#.utf8)
            .write(to: URL(fileURLWithPath: agents + "/agent-a1.jsonl"))
        let journal = try await move(mover(terminal))
        XCTAssertTrue(journal.wasWorking)
        terminal.wait(for: #""Paint the hull" (a1)"#)
    }

    /// The copy may have some of it already, and only what is missing is added.
    func testWhatLiesBesideTheConversationGoesAlong() async throws {
        let side = "\(project(first))/\(session)"
        for name in ["subagents", "workflows", "tool-results"] {
            try FileManager.default.createDirectory(atPath: "\(side)/\(name)", withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: "\(side)/\(name)/one"))
        }
        try Data("{}".utf8).write(to: URL(fileURLWithPath: "\(side)/custom-title.json"))
        let terminal = try start()
        let journal = try await move(mover(terminal))
        let there = try FileManager.default.contentsOfDirectory(atPath: "\(project(second))/\(journal.newSession)").sorted()
        XCTAssertEqual(there, ["subagents", "tool-results", "workflows"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(side)/subagents/one"), "copied, not taken")
        XCTAssertNil(journal.notes)
    }

    // MARK: - What the session works with

    private func add(_ lines: String...) throws {
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: transcript(session, first)))
        try file.seekToEnd()
        try file.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try file.close()
    }
    private func arguments(_ account: AccountConfig) throws -> [String] {
        let pid = try XCTUnwrap(running(account).first).pid
        return try XCTUnwrap(ProcessTable.arguments(of: pid, keeping: { _ in false })).argv
    }

    /// The conversation knows its notes by their path: both accounts use the one folder.
    func testTheNotesStayWhereTheyAre() async throws {
        for (account, text) in [(first, "The hull is blue."), (second, "The hull is red.")] {
            try FileManager.default.createDirectory(atPath: "\(project(account))/memory", withIntermediateDirectories: true)
            try Data(text.utf8).write(to: URL(fileURLWithPath: "\(project(account))/memory/MEMORY.md"))
        }
        let terminal = try start(["--settings", #"{"hooks":{}}"#])
        let journal = try await move(mover(terminal))
        XCTAssertNil(journal.notes)
        XCTAssertEqual(try String(contentsOfFile: "\(project(second))/memory/MEMORY.md", encoding: .utf8), "The hull is red.")
        XCTAssertTrue(try arguments(second).contains(#"{"autoMemoryDirectory":"\#(project(first))/memory","hooks":{}}"#))
    }

    func testTheTaskListGoesUnderTheNewId() async throws {
        let list = "\(first.configDir)/tasks/\(session)"
        try FileManager.default.createDirectory(atPath: list, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: list + "/1.json"))
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: "\(second.configDir)/tasks/\(journal.newSession)"), ["1.json"])
        XCTAssertFalse(log.contains { $0.hasPrefix("list") }, "a start by hand has no variable either")
        XCTAssertTrue(FileManager.default.fileExists(atPath: list + "/1.json"), "the old one stays as it was")
    }

    func testAFolderAddedOnTheWayGoesAlongWhereItIsTrusted() async throws {
        let (notes, gulls) = (root.appendingPathComponent("field-notes").path, root.appendingPathComponent("gulls").path)
        for folder in [notes, gulls] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try write(["hasCompletedOnboarding": true, "projects": [work: ["hasTrustDialogAccepted": true], notes: ["hasTrustDialogAccepted": true]]],
                  to: second.configDir + "/.claude.json")
        try add(#"{"type":"attachment","attachment":{"type":"environment","snapshot":{"additionalWorkingDirectories":["\#(notes)","\#(gulls)"]}}}"#)
        let terminal = try start()
        let mover = try mover(terminal)
        let plan = try await mover.plan(current(), to: second, accounts: [first, second])
        let left = ["gulls is not open in the new session. Add it with /add-dir."]
        XCTAssertEqual(plan.losses, left)
        let journal = try await mover.move(plan)
        XCTAssertEqual(journal.notes, left)
        XCTAssertTrue(try arguments(second).contains(#"{"permissions":{"additionalDirectories":["\#(notes)"]}}"#))
    }

    /// The copy is another conversation to Claude Code, and would not know that it is in one.
    func testASessionInAWorktreeIsStartedInItAsOne() async throws {
        let tree = work + "/.claude/worktrees/lamp"
        try FileManager.default.createDirectory(atPath: tree, withIntermediateDirectories: true)
        for account in [first, second] {
            let folder = "\(account.configDir)/projects/\(ClaudeService.mangle(tree))"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        try add(#"{"type":"worktree-state","worktreeSession":{"originalCwd":"\#(work)","worktreePath":"\#(tree)","worktreeName":"lamp"}}"#)
        try FileManager.default.moveItem(atPath: transcript(session, first), toPath: "\(first.configDir)/projects/\(ClaudeService.mangle(tree))/\(session).jsonl")
        let terminal = try PtySession(browTool().path, ["run", "--", claude.path, "--resume", session], environment: environment, cwd: tree)
        terminal.wait(for: "open pear")
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .moved)
        XCTAssertEqual(try arguments(second).suffix(2), ["--worktree", "lamp"])
        XCTAssertEqual(ProcessTable.workingDirectory(of: try XCTUnwrap(running(second).first).pid), work)
        XCTAssertEqual(journal.cwd, tree)
    }

    func testAFailedMoveLeavesNoTaskListBehind() async throws {
        let list = "\(first.configDir)/tasks/\(session)"
        try FileManager.default.createDirectory(atPath: list, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: list + "/1.json"))
        try mark("broken", second)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: second.configDir + "/tasks"), [])
    }

    func testAFolderIsToppedUpAndNothingInItReplaced() throws {
        let (mine, theirs) = (root.appendingPathComponent("mine"), root.appendingPathComponent("theirs"))
        for (folder, names) in [(mine, ["a", "b", "left"]), (theirs, ["b"])] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("deep"), withIntermediateDirectories: true)
            for name in names {
                for file in [name, "deep/" + name] { try Data(folder.lastPathComponent.utf8).write(to: folder.appendingPathComponent(file)) }
            }
        }
        XCTAssertEqual(SessionMover.fill(theirs.path, from: mine.path, but: ["left"]), 0)
        func text(_ name: String) -> String? { try? String(contentsOf: theirs.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertEqual(["a", "b", "left", "deep/a", "deep/b", "deep/left"].map(text), ["mine", "theirs", nil, "mine", "theirs", "mine"])
        XCTAssertEqual(SessionMover.fill(theirs.path, from: "/nowhere"), 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: theirs.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: theirs.path) }
        try Data("new".utf8).write(to: mine.appendingPathComponent("c"))
        XCTAssertEqual(SessionMover.fill(theirs.path, from: mine.path, but: ["left"]), 1, "counted, and said")
    }

    // MARK: - The queue

    /// It is the conversation's, wherever the conversation has gone. And a session that has one
    /// must not wait for its user the whole night because of one question.
    func testTheQueueGoesWhereTheConversationGoes() async throws {
        let queue = AccountQueue([first.configDir, second.configDir])
        try queues.set(queue, for: session)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(queues.queue(for: journal.newSession), queue)
        XCTAssertNil(queues.queue(for: session))
        terminal.wait(for: #"--settings|{"askUserQuestionTimeout":"10m"}"#)

        let moved = try XCTUnwrap(running(second).first)
        let back = try await mover(terminal).plan(moved, to: first, accounts: [first, second])
        XCTAssertEqual(back.root, session, "one conversation through every move, and one lock")
    }

    func testAMoveThatFailsLeavesTheQueueWhereItWas() async throws {
        try queues.set(AccountQueue([second.configDir]), for: session)
        try mark("broken", second)
        let terminal = try start()
        let journal = try await move(mover(terminal))
        XCTAssertEqual(journal.step, .returned)
        XCTAssertEqual(queues.queue(for: session)?.accounts, [second.configDir])
        XCTAssertNil(queues.queue(for: journal.newSession))
        XCTAssertEqual(try store.currentSession(of: session), session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript(session, second)))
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

    /// Closing it would lose what is only in the terminal.
    func testASessionWithoutATranscriptIsLeftAlone() async throws {
        let terminal = try start()
        let (mover, session) = (try mover(terminal), try current())
        try FileManager.default.removeItem(atPath: transcript(session.sessionId, first))
        let problem = await problem { _ = try await mover.plan(session, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .nothingSaved)
        XCTAssertEqual(running(first).map(\.pid), [session.pid])
    }

    func testASessionThatIsPartlyInTheBackgroundIsLeftAlone() async throws {
        let terminal = try start()
        let session = try current()
        let twin = RegisteredSession(pid: session.pid, sessionId: session.sessionId, cwd: session.cwd, status: session.status,
                                     kind: session.kind, startedAt: session.startedAt, configDir: session.configDir, hasBackgroundTwin: true)
        let mover = try mover(terminal)
        let problem = await problem { _ = try await mover.plan(twin, to: second, accounts: [first, second]) }
        XCTAssertEqual(problem, .halfInBackground)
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
        // It had got as far as writing the move down, and left the original's second name.
        try store.recordMove(from: session, to: copyID)
        try queues.set(AccountQueue([second.configDir]), for: copyID)
        var lent = journal
        lent.lent = transcript(session, second)
        try MoveJournals(folders: folders).write(lent)
        XCTAssertEqual(link(transcript(session, first), transcript(session, second)), 0)
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.returned])
        XCTAssertNil(settled.first?.gap, "the time Brow was gone is not the session's")
        XCTAssertEqual(try store.currentSession(of: session), session)
        XCTAssertEqual(queues.queue(for: session)?.accounts, [second.configDir])
        XCTAssertFalse(FileManager.default.fileExists(atPath: transcript(session, second)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcript(session, first)))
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
        try store.recordMove(from: session, to: copyID)
        kill(old.pid, SIGTERM)
        terminal.wait(for: "open plum")
        let settled = await (try mover(terminal)).recover()
        XCTAssertEqual(settled.map(\.step), [.moved])
        XCTAssertEqual(try store.currentSession(of: session), copyID)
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
            XCTAssertEqual(try store.currentSession(of: session), step == .copied ? copyID : session)
            try store.cancelMove(from: session)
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
        for name in ["CLAUDE_CODE_MAX_OUTPUT_TOKENS", "CLAUDE_CODE_DISABLE_TERMINAL_TITLE", "MAX_THINKING_TOKENS", "DISABLE_AUTOUPDATER",
                     "BASH_MAX_TIMEOUT_MS", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "CLAUDE_CODE_TMPDIR"] { XCTAssertTrue(SessionMover.goesAlong(name), name) }
        for name in ["CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_CLIENT_KEY_PASSPHRASE", "CLAUDE_CODE_SESSION_ID", "ANTHROPIC_API_KEY", "ANTHROPIC_PROFILE",
                     "ANTHROPIC_IDENTITY_TOKEN", "BROW_LAUNCH", "HOME"] {
            XCTAssertFalse(SessionMover.goesAlong(name), name)
        }
    }

    /// The variable is inherited by all that the session starts, another `claude` too.
    func testWhatTheUserStartedASessionWithIsThatSessionsAlone() throws {
        let launch = SessionMover.Launch(session: "B", flags: ClaudeLaunchFlags(arguments: ["--model", "opus", "--verbose"]))
        let text = try XCTUnwrap(launch.text)
        XCTAssertEqual(SessionMover.Launch(text, of: ["--resume", "B", "--settings", "{}"]), launch)
        for arguments in [["--resume", "C"], ["--resume"], []] { XCTAssertNil(SessionMover.Launch(text, of: arguments)) }
        XCTAssertNil(SessionMover.Launch("oops", of: ["--resume", "B"]))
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
